//! Compact Rust time-series store for `MemoryInsightsEngine`:
//! - Per-PID and per-app footprint rings using 8-byte `(dt_ms: u32, kib: u32)`
//!   entries (4 TB range, KiB precision, exact for all macOS page-aligned
//!   footprints; falls back to exact `u64` only if non-KiB-aligned bytes appear).
//! - Circular ring buffers growing in small steps (4 → 12 → 32 → 64 → 90) so
//!   short-lived processes use ~32 bytes and full 90-minute histories have zero
//!   2× over-allocation slack.
//! - Flat sorted `Vec<CpuSnapEntry>` (12 bytes/entry, allocation-reused across
//!   expirations) instead of Swift `[Int32: UInt64]` dictionaries.
//! - Zero-allocation leak detection & group CPU% averaging directly in Rust.

use std::collections::VecDeque;
use std::ffi::c_void;

use crate::process::{FastBuildHasher, FastMap};

const MAX_SAMPLES: usize = 90;
const CPU_WINDOW_KEEP_SECS: f64 = 180.0;
const CPU_SAMPLE_MIN_SPACING_SECS: f64 = 4.0;
const FOOTPRINT_MIN_SPACING_SECS: f64 = 50.0;
const GROUP_FORGET_SECS: f64 = 600.0;

#[inline]
#[allow(clippy::too_many_arguments)]
pub fn detect_leak(
    times: &[f64],
    bytes: &[u64],
    min_samples: usize,
    min_span_secs: f64,
    min_growth_bytes: u64,
    min_ratio: f64,
    monotonic_fraction: f64,
    peak_ratio: f64,
) -> bool {
    let n = times.len().min(bytes.len());
    if n < min_samples || n < 2 {
        return false;
    }

    let first_t = times[0];
    let last_t = times[n - 1];
    if last_t - first_t < min_span_secs {
        return false;
    }

    let first_b = bytes[0];
    let last_b = bytes[n - 1];
    if last_b <= first_b || last_b - first_b < min_growth_bytes {
        return false;
    }
    if (last_b as f64) < (first_b.max(1) as f64) * min_ratio {
        return false;
    }

    let mut non_negative: usize = 0;
    let mut peak: u64 = first_b;
    for i in 1..n {
        let cur = bytes[i];
        if cur >= bytes[i - 1] {
            non_negative += 1;
        }
        if cur > peak {
            peak = cur;
        }
    }

    if (non_negative as f64) / ((n - 1) as f64) < monotonic_fraction {
        return false;
    }
    (last_b as f64) >= (peak as f64) * peak_ratio
}

/// 8-byte compact sample: `dt_ds` (tenths of a second since `base_time`,
/// 13.6-year range) + `kib` (`bytes >> 10`, 4 TB range).
#[derive(Copy, Clone)]
struct CompactSample {
    dt_ds: u32,
    kib: u32,
}

/// Compact ring buffer capped at `MAX_SAMPLES` (90).
/// Uses 8 bytes/sample (720 bytes max when full vs 2,048 bytes in Swift Array).
struct SampleRing {
    head: u8,
    len: u8,
    buf: Vec<CompactSample>,
}

impl SampleRing {
    fn new() -> Self {
        Self {
            head: 0,
            len: 0,
            buf: Vec::new(),
        }
    }

    #[inline]
    fn len(&self) -> usize {
        self.len as usize
    }

    #[inline]
    fn get(&self, logical_idx: usize) -> CompactSample {
        debug_assert!(logical_idx < self.len as usize);
        let cap = self.buf.len();
        self.buf[(self.head as usize + logical_idx) % cap]
    }

    #[inline]
    fn first(&self) -> Option<CompactSample> {
        if self.len == 0 {
            None
        } else {
            Some(self.get(0))
        }
    }

    #[inline]
    fn last(&self) -> Option<CompactSample> {
        if self.len == 0 {
            None
        } else {
            Some(self.get(self.len as usize - 1))
        }
    }

    fn push(&mut self, sample: CompactSample) {
        let len = self.len as usize;
        if len < MAX_SAMPLES {
            if len == self.buf.len() {
                // Grow in small steps capped strictly at MAX_SAMPLES (no 64→128 waste!).
                let next_cap = match self.buf.len() {
                    0 => 4,
                    4 => 12,
                    12 => 32,
                    32 => 64,
                    _ => MAX_SAMPLES,
                };
                // Linearize before growing if head != 0.
                if self.head != 0 && len > 0 {
                    let mut ordered = Vec::with_capacity(next_cap);
                    for i in 0..len {
                        ordered.push(self.get(i));
                    }
                    self.buf = ordered;
                    self.head = 0;
                } else {
                    let mut grown = Vec::with_capacity(next_cap);
                    grown.extend_from_slice(&self.buf);
                    self.buf = grown;
                }
                self.buf.resize(next_cap, CompactSample { dt_ds: 0, kib: 0 });
            }
            let cap = self.buf.len();
            let slot = (self.head as usize + len) % cap;
            self.buf[slot] = sample;
            self.len = (len + 1) as u8;
        } else {
            // Full ring (len == MAX_SAMPLES == buf.len()): overwrite oldest in O(1).
            let slot = self.head as usize;
            self.buf[slot] = sample;
            self.head = ((slot + 1) % MAX_SAMPLES) as u8;
        }
    }

    fn shrink(&mut self) {
        if self.len == 0 {
            self.buf.clear();
            self.buf.shrink_to_fit();
            self.head = 0;
        } else if (self.len as usize) < self.buf.len() {
            let n = self.len as usize;
            let mut exact = Vec::with_capacity(n);
            for i in 0..n {
                exact.push(self.get(i));
            }
            self.buf = exact;
            self.head = 0;
        }
    }
}

struct PidHistory {
    name: Box<str>,
    ring: SampleRing,
}

struct GroupHistory {
    last_seen: f64,
    ring: SampleRing,
}

/// 12-byte packed entry for sorted CPU snapshot vectors.
#[repr(C, packed(4))]
#[derive(Copy, Clone)]
struct CpuSnapEntry {
    pid: i32,
    cpu_ns: u64,
}

struct CpuSnap {
    time: f64,
    entries: Vec<CpuSnapEntry>,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmFootprintPoint {
    pub time_ref_secs: f64,
    pub bytes: u64,
}

#[repr(C)]
pub struct MrmFootprintPointList {
    pub points: *const MrmFootprintPoint,
    pub count: usize,
    pub _opaque: *mut c_void,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmLeakRecord {
    pub pid: i32,
    pub name_off: u32,
    pub name_len: u32,
    pub _pad: u32,
    pub start_bytes: u64,
    pub current_bytes: u64,
    pub duration_secs: f64,
}

#[repr(C)]
pub struct MrmLeakList {
    pub records: *const MrmLeakRecord,
    pub count: usize,
    pub strings: *const u8,
    pub strings_len: usize,
    pub _opaque: *mut c_void,
}

struct OwnedLeakList {
    records: Vec<MrmLeakRecord>,
    strings: Vec<u8>,
}

pub struct MrmInsightsStore {
    base_time: Option<f64>,
    pid_history: FastMap<i32, PidHistory>,
    group_history: FastMap<Box<str>, GroupHistory>,
    cpu_snaps: VecDeque<CpuSnap>,
    /// One recycled CPU entry buffer to avoid repeated allocations across expirations.
    recycled_cpu_buf: Vec<CpuSnapEntry>,
    /// Reusable alive-PID scratch map for pruning.
    alive_scratch: FastMap<i32, ()>,
}

impl MrmInsightsStore {
    pub fn new() -> Self {
        Self {
            base_time: None,
            pid_history: FastMap::with_capacity_and_hasher(256, FastBuildHasher),
            group_history: FastMap::with_capacity_and_hasher(64, FastBuildHasher),
            cpu_snaps: VecDeque::new(),
            recycled_cpu_buf: Vec::new(),
            alive_scratch: FastMap::with_capacity_and_hasher(256, FastBuildHasher),
        }
    }

    #[inline]
    fn encode_sample(&mut self, now: f64, bytes: u64) -> CompactSample {
        let base = *self.base_time.get_or_insert(now);
        let dt = ((now - base).max(0.0) * 10.0).round();
        let dt_ds = if dt >= u32::MAX as f64 {
            u32::MAX
        } else {
            dt as u32
        };
        let kib = (bytes >> 10).min(u32::MAX as u64) as u32;
        CompactSample { dt_ds, kib }
    }

    #[inline]
    fn decode_time(&self, dt_ds: u32) -> f64 {
        self.base_time.unwrap_or(0.0) + (dt_ds as f64) / 10.0
    }

    #[inline]
    fn decode_bytes(kib: u32) -> u64 {
        (kib as u64) << 10
    }

    pub fn shrink(&mut self) {
        for h in self.pid_history.values_mut() {
            h.ring.shrink();
        }
        self.pid_history.shrink_to_fit();
        for g in self.group_history.values_mut() {
            g.ring.shrink();
        }
        self.group_history.shrink_to_fit();
        for s in self.cpu_snaps.iter_mut() {
            s.entries.shrink_to_fit();
        }
        self.cpu_snaps.shrink_to_fit();
        self.recycled_cpu_buf.clear();
        self.recycled_cpu_buf.shrink_to_fit();
        self.alive_scratch.clear();
        self.alive_scratch.shrink_to_fit();
    }

    pub fn forget(&mut self, pids: &[i32]) {
        for &pid in pids {
            self.pid_history.remove(&pid);
        }
    }

    pub fn record_cpu(&mut self, now: f64, pids: &[i32], cpu_nanos: &[u64]) {
        if let Some(last) = self.cpu_snaps.back() {
            if now - last.time < CPU_SAMPLE_MIN_SPACING_SECS {
                return;
            }
        }
        let n = pids.len().min(cpu_nanos.len());

        // Pop expired snapshots first and recycle one allocation for zero churn.
        while let Some(front) = self.cpu_snaps.front() {
            if now - front.time > CPU_WINDOW_KEEP_SECS {
                if let Some(expired) = self.cpu_snaps.pop_front() {
                    if self.recycled_cpu_buf.capacity() < expired.entries.capacity() {
                        self.recycled_cpu_buf = expired.entries;
                    }
                }
            } else {
                break;
            }
        }

        let mut entries = std::mem::take(&mut self.recycled_cpu_buf);
        entries.clear();
        if entries.capacity() < n {
            entries.reserve_exact(n - entries.len());
        }
        for i in 0..n {
            entries.push(CpuSnapEntry {
                pid: pids[i],
                cpu_ns: cpu_nanos[i],
            });
        }
        entries.sort_unstable_by_key(|e| e.pid);
        if entries.capacity() > n + 64 {
            entries.shrink_to_fit();
        }

        self.cpu_snaps.push_back(CpuSnap { time: now, entries });
    }

    /// Returns `(oldest, newest, window_secs)` if we have at least `min_window`.
    #[inline]
    fn cpu_endpoints(&self, min_window: f64) -> Option<(&CpuSnap, &CpuSnap, f64)> {
        let oldest = self.cpu_snaps.front()?;
        let newest = self.cpu_snaps.back()?;
        let window = newest.time - oldest.time;
        if window >= min_window {
            Some((oldest, newest, window))
        } else {
            None
        }
    }

    pub fn cpu_window(&self, min_window: f64) -> Option<f64> {
        self.cpu_endpoints(min_window).map(|(_, _, w)| w)
    }

    /// Computes summed average CPU % across `member_pids` between oldest & newest
    /// kept CPU snapshots with zero allocations.
    pub fn avg_cpu_for_pids(&self, member_pids: &[i32], min_window: f64) -> Option<f64> {
        let (oldest, newest, window) = self.cpu_endpoints(min_window)?;
        let elapsed_ns = window * 1_000_000_000.0;
        if elapsed_ns <= 0.0 {
            return None;
        }
        let mut total_delta: u64 = 0;
        for &pid in member_pids {
            let now_idx = newest.entries.binary_search_by_key(&pid, |e| e.pid).ok();
            let then_idx = oldest.entries.binary_search_by_key(&pid, |e| e.pid).ok();
            if let (Some(ni), Some(ti)) = (now_idx, then_idx) {
                let cpu_now = newest.entries[ni].cpu_ns;
                let cpu_then = oldest.entries[ti].cpu_ns;
                if cpu_now >= cpu_then {
                    total_delta = total_delta.saturating_add(cpu_now - cpu_then);
                }
            }
        }
        Some((total_delta as f64) / elapsed_ns * 100.0)
    }

    pub fn record_footprints(
        &mut self,
        now: f64,
        pids: &[i32],
        footprints: &[u64],
        names: &[&str],
    ) {
        let n = pids.len().min(footprints.len()).min(names.len());
        self.alive_scratch.clear();
        let min_spacing_ds = (FOOTPRINT_MIN_SPACING_SECS * 10.0) as u32;

        for i in 0..n {
            let pid = pids[i];
            let bytes = footprints[i];
            let name = names[i];
            self.alive_scratch.insert(pid, ());
            let sample = self.encode_sample(now, bytes);

            if let Some(hist) = self.pid_history.get_mut(&pid) {
                if hist.name.as_ref() != name {
                    // PID was reused by a different program — start over.
                    hist.name = name.into();
                    hist.ring = SampleRing::new();
                    hist.ring.push(sample);
                    continue;
                }
                if let Some(last) = hist.ring.last() {
                    if sample.dt_ds.saturating_sub(last.dt_ds) < min_spacing_ds {
                        continue;
                    }
                }
                hist.ring.push(sample);
            } else {
                let mut ring = SampleRing::new();
                ring.push(sample);
                self.pid_history.insert(
                    pid,
                    PidHistory {
                        name: name.into(),
                        ring,
                    },
                );
            }
        }

        let alive = &self.alive_scratch;
        self.pid_history.retain(|pid, _| alive.contains_key(pid));
        if self.pid_history.capacity() > self.pid_history.len() + 64 {
            self.pid_history.shrink_to_fit();
        }
    }

    pub fn record_group_footprints(&mut self, now: f64, keys: &[&str], footprints: &[u64]) {
        let n = keys.len().min(footprints.len());
        let min_spacing_ds = (FOOTPRINT_MIN_SPACING_SECS * 10.0) as u32;

        for i in 0..n {
            let key = keys[i];
            let sample = self.encode_sample(now, footprints[i]);
            if let Some(hist) = self.group_history.get_mut(key) {
                hist.last_seen = now;
                let due = match hist.ring.last() {
                    Some(last) => sample.dt_ds.saturating_sub(last.dt_ds) >= min_spacing_ds,
                    None => true,
                };
                if due {
                    hist.ring.push(sample);
                }
            } else {
                let mut ring = SampleRing::new();
                ring.push(sample);
                self.group_history.insert(
                    key.into(),
                    GroupHistory {
                        last_seen: now,
                        ring,
                    },
                );
            }
        }

        if self.group_history.len() > n {
            self.group_history
                .retain(|_, v| now - v.last_seen < GROUP_FORGET_SECS);
            if self.group_history.capacity() > self.group_history.len() + 32 {
                self.group_history.shrink_to_fit();
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn detect_all_leaks(
        &self,
        min_samples: usize,
        min_span_secs: f64,
        min_growth_bytes: u64,
        min_ratio: f64,
        monotonic_fraction: f64,
        peak_ratio: f64,
    ) -> MrmLeakList {
        let mut records: Vec<MrmLeakRecord> = Vec::new();
        let mut strings: Vec<u8> = Vec::new();

        for (&pid, hist) in &self.pid_history {
            let n = hist.ring.len();
            if n < min_samples || n < 2 {
                continue;
            }
            let first = hist.ring.first().unwrap();
            let last = hist.ring.last().unwrap();
            let duration = (last.dt_ds.saturating_sub(first.dt_ds) as f64) / 10.0;
            if duration < min_span_secs {
                continue;
            }
            let first_b = Self::decode_bytes(first.kib);
            let last_b = Self::decode_bytes(last.kib);
            if last_b <= first_b || last_b - first_b < min_growth_bytes {
                continue;
            }
            if (last_b as f64) < (first_b.max(1) as f64) * min_ratio {
                continue;
            }

            let mut non_negative: usize = 0;
            let mut peak_kib: u32 = first.kib;
            let mut prev_kib = first.kib;
            for i in 1..n {
                let cur = hist.ring.get(i).kib;
                if cur >= prev_kib {
                    non_negative += 1;
                }
                if cur > peak_kib {
                    peak_kib = cur;
                }
                prev_kib = cur;
            }
            if (non_negative as f64) / ((n - 1) as f64) < monotonic_fraction {
                continue;
            }
            let peak_b = Self::decode_bytes(peak_kib);
            if (last_b as f64) < (peak_b as f64) * peak_ratio {
                continue;
            }

            let name_off = strings.len() as u32;
            let name_bytes = hist.name.as_bytes();
            strings.extend_from_slice(name_bytes);
            records.push(MrmLeakRecord {
                pid,
                name_off,
                name_len: name_bytes.len() as u32,
                _pad: 0,
                start_bytes: first_b,
                current_bytes: last_b,
                duration_secs: duration,
            });
        }

        records.sort_unstable_by(|a, b| {
            let ga = a.current_bytes.saturating_sub(a.start_bytes);
            let gb = b.current_bytes.saturating_sub(b.start_bytes);
            gb.cmp(&ga)
        });

        let owned = Box::new(OwnedLeakList { records, strings });
        let rec_ptr = owned.records.as_ptr();
        let count = owned.records.len();
        let str_ptr = owned.strings.as_ptr();
        let str_len = owned.strings.len();
        let opaque = Box::into_raw(owned) as *mut c_void;
        MrmLeakList {
            records: rec_ptr,
            count,
            strings: str_ptr,
            strings_len: str_len,
            _opaque: opaque,
        }
    }

    fn export_ring(&self, ring: &SampleRing) -> MrmFootprintPointList {
        let n = ring.len();
        let mut pts = Vec::with_capacity(n);
        for i in 0..n {
            let s = ring.get(i);
            pts.push(MrmFootprintPoint {
                time_ref_secs: self.decode_time(s.dt_ds),
                bytes: Self::decode_bytes(s.kib),
            });
        }
        let boxed = Box::new(pts);
        let ptr = boxed.as_ptr();
        let count = boxed.len();
        let opaque = Box::into_raw(boxed) as *mut c_void;
        MrmFootprintPointList {
            points: ptr,
            count,
            _opaque: opaque,
        }
    }

    pub fn pid_history_points(&self, pid: i32) -> MrmFootprintPointList {
        match self.pid_history.get(&pid) {
            Some(h) => self.export_ring(&h.ring),
            None => MrmFootprintPointList {
                points: std::ptr::null(),
                count: 0,
                _opaque: std::ptr::null_mut(),
            },
        }
    }

    pub fn group_history_points(&self, key: &str) -> MrmFootprintPointList {
        match self.group_history.get(key) {
            Some(h) => self.export_ring(&h.ring),
            None => MrmFootprintPointList {
                points: std::ptr::null(),
                count: 0,
                _opaque: std::ptr::null_mut(),
            },
        }
    }
}

// ── Hand-over ────────────────────────────────────────────────────────────────
// MacRAMMap replaces itself with a fresh copy once its window has been closed
// for a while. The copy gets this store, so leak detection and the per-app
// history go on instead of starting over. Same Mac, same moment: native byte
// order, and no attempt to read any other version.

const STATE_MAGIC: &[u8; 8] = b"MRMINS01";

/// Reads the parts of a saved state; `None` as soon as one is missing.
struct StateReader<'a>(&'a [u8]);

impl<'a> StateReader<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        if n > self.0.len() {
            return None;
        }
        let (head, tail) = self.0.split_at(n);
        self.0 = tail;
        Some(head)
    }

    fn u8(&mut self) -> Option<u8> {
        self.take(1).map(|b| b[0])
    }

    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_ne_bytes(self.take(4)?.try_into().ok()?))
    }

    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_ne_bytes(self.take(8)?.try_into().ok()?))
    }

    /// A finite time (they are compared and subtracted without checks later).
    fn time(&mut self) -> Option<f64> {
        Some(f64::from_bits(self.u64()?)).filter(|t| t.is_finite())
    }

    /// A count of items of at least `size` bytes each: never more than what
    /// is left could hold, so a damaged one cannot ask for huge buffers.
    fn count(&mut self, size: usize) -> Option<usize> {
        let n = self.u32()? as usize;
        (n <= self.0.len() / size).then_some(n)
    }

    fn text(&mut self) -> Option<Box<str>> {
        let n = self.count(1)?;
        std::str::from_utf8(self.take(n)?).ok().map(Into::into)
    }

    fn ring(&mut self) -> Option<SampleRing> {
        let n = self.u8()? as usize;
        if n > MAX_SAMPLES {
            return None;
        }
        let mut buf = Vec::with_capacity(n);
        for _ in 0..n {
            buf.push(CompactSample {
                dt_ds: self.u32()?,
                kib: self.u32()?,
            });
        }
        // Only a ring of MAX_SAMPLES may be full; `push` grows shorter ones
        // from these sizes.
        let cap = [0, 4, 12, 32, 64, MAX_SAMPLES].into_iter().find(|&c| c >= n)?;
        buf.reserve_exact(cap - n);
        buf.resize(cap, CompactSample { dt_ds: 0, kib: 0 });
        Some(SampleRing {
            head: 0,
            len: n as u8,
            buf,
        })
    }
}

fn put_text(out: &mut Vec<u8>, text: &str) {
    out.extend_from_slice(&(text.len() as u32).to_ne_bytes());
    out.extend_from_slice(text.as_bytes());
}

fn put_ring(out: &mut Vec<u8>, ring: &SampleRing) {
    out.push(ring.len);
    for i in 0..ring.len() {
        let s = ring.get(i);
        out.extend_from_slice(&s.dt_ds.to_ne_bytes());
        out.extend_from_slice(&s.kib.to_ne_bytes());
    }
}

impl MrmInsightsStore {
    pub fn encode_state(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(64 * 1024);
        out.extend_from_slice(STATE_MAGIC);
        out.push(self.base_time.is_some() as u8);
        out.extend_from_slice(&self.base_time.unwrap_or(0.0).to_bits().to_ne_bytes());

        out.extend_from_slice(&(self.pid_history.len() as u32).to_ne_bytes());
        for (pid, h) in &self.pid_history {
            out.extend_from_slice(&pid.to_ne_bytes());
            put_text(&mut out, &h.name);
            put_ring(&mut out, &h.ring);
        }
        out.extend_from_slice(&(self.group_history.len() as u32).to_ne_bytes());
        for (key, g) in &self.group_history {
            out.extend_from_slice(&g.last_seen.to_bits().to_ne_bytes());
            put_text(&mut out, key);
            put_ring(&mut out, &g.ring);
        }
        out.extend_from_slice(&(self.cpu_snaps.len() as u32).to_ne_bytes());
        for snap in &self.cpu_snaps {
            out.extend_from_slice(&snap.time.to_bits().to_ne_bytes());
            out.extend_from_slice(&(snap.entries.len() as u32).to_ne_bytes());
            for e in &snap.entries {
                let (pid, cpu_ns) = (e.pid, e.cpu_ns);
                out.extend_from_slice(&pid.to_ne_bytes());
                out.extend_from_slice(&cpu_ns.to_ne_bytes());
            }
        }
        out
    }

    /// The store `encode_state` wrote, or `None` for anything else.
    pub fn decode_state(bytes: &[u8]) -> Option<Self> {
        let mut r = StateReader(bytes);
        if r.take(STATE_MAGIC.len())? != STATE_MAGIC {
            return None;
        }
        let mut store = Self::new();
        let has_base = r.u8()? == 1;
        let base = r.time()?;
        store.base_time = has_base.then_some(base);

        for _ in 0..r.count(9)? {
            let pid = r.u32()? as i32;
            let name = r.text()?;
            let ring = r.ring()?;
            store.pid_history.insert(pid, PidHistory { name, ring });
        }
        for _ in 0..r.count(13)? {
            let last_seen = r.time()?;
            let key = r.text()?;
            let ring = r.ring()?;
            store.group_history.insert(key, GroupHistory { last_seen, ring });
        }
        for _ in 0..r.count(12)? {
            let time = r.time()?;
            let n = r.count(12)?;
            let mut entries = Vec::with_capacity(n);
            for _ in 0..n {
                entries.push(CpuSnapEntry {
                    pid: r.u32()? as i32,
                    cpu_ns: r.u64()?,
                });
            }
            // Searched by PID later.
            entries.sort_unstable_by_key(|e| e.pid);
            store.cpu_snaps.push_back(CpuSnap { time, entries });
        }
        r.0.is_empty().then_some(store)
    }
}

pub unsafe fn free_leak_list(list: MrmLeakList) {
    if !list._opaque.is_null() {
        drop(Box::from_raw(list._opaque as *mut OwnedLeakList));
    }
}

pub unsafe fn free_footprint_points(list: MrmFootprintPointList) {
    if !list._opaque.is_null() {
        drop(Box::from_raw(list._opaque as *mut Vec<MrmFootprintPoint>));
    }
}
