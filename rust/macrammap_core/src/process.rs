//! High-speed, ultra-low-memory process collector with:
//! - Single-allocation `CachedProcMeta` (`Box<str>` + `u16` slice offsets)
//!   validated by `(pid, start_time, uid, name, comm)` so `proc_pidpath` and
//!   all path/bundle parsing are skipped on cache hits.
//! - Zero-clone borrowed reads across scoped parallel workers under a shared
//!   read lock.
//! - Stack-allocated PID list for up to 1,024 processes (zero heap churn).
//! - Persistent `uid -> username` cache backed by `getpwuid_r`.
//! - Compact flat-vector `MrmCpuTracker` (~7 KB instead of 4 hash maps).
//! - Intra-batch string deduplication into a single flat UTF-8 arena.

use std::collections::HashMap;
use std::ffi::c_void;
use std::hash::{BuildHasher, Hasher};
use std::sync::{Arc, OnceLock, RwLock};

use crate::shim::{
    mrm_shim_geteuid, mrm_shim_getpid, mrm_shim_list_all_pids, mrm_shim_lookup_pwuid,
    mrm_shim_proc_bsdinfo, mrm_shim_proc_pidpath, mrm_shim_proc_rusage_v4,
    mrm_shim_task_vm_info_for_pid, mrm_shim_uptime_nanos, MrmShimBsdInfo, MrmShimRusage,
    MrmShimTaskVm,
};
use crate::system::mach_ticks_to_nanos;

/// Fast non-cryptographic hasher (FxHash-style) for internal PID/UID/interning maps.
#[derive(Default, Clone, Copy)]
pub struct FastBuildHasher;

pub struct FastHasher {
    hash: u64,
}

impl BuildHasher for FastBuildHasher {
    type Hasher = FastHasher;

    #[inline]
    fn build_hasher(&self) -> Self::Hasher {
        FastHasher { hash: 0 }
    }
}

impl FastHasher {
    const K: u64 = 0x517cc1b727220a95;

    #[inline]
    fn add(&mut self, word: u64) {
        self.hash = (self.hash.rotate_left(5) ^ word).wrapping_mul(Self::K);
    }
}

impl Hasher for FastHasher {
    #[inline]
    fn finish(&self) -> u64 {
        self.hash
    }

    #[inline]
    fn write(&mut self, mut bytes: &[u8]) {
        while bytes.len() >= 8 {
            let w = u64::from_ne_bytes(bytes[..8].try_into().unwrap());
            self.add(w);
            bytes = &bytes[8..];
        }
        if bytes.len() >= 4 {
            let w = u32::from_ne_bytes(bytes[..4].try_into().unwrap()) as u64;
            self.add(w);
            bytes = &bytes[4..];
        }
        for &b in bytes {
            self.add(b as u64);
        }
    }

    #[inline]
    fn write_u32(&mut self, i: u32) {
        self.add(i as u64);
    }

    #[inline]
    fn write_i32(&mut self, i: i32) {
        self.add(i as u32 as u64);
    }

    #[inline]
    fn write_u64(&mut self, i: u64) {
        self.add(i);
    }
}

pub type FastMap<K, V> = HashMap<K, V, FastBuildHasher>;

pub const NO_STRING_OFFSET: u32 = u32::MAX;

#[repr(C)]
#[derive(Copy, Clone, Debug)]
pub struct MrmProcessRecord {
    pub pid: i32,
    pub name_off: u32,
    pub name_len: u32,
    pub user_off: u32,
    pub user_len: u32,
    pub bundle_path_off: u32,
    pub bundle_path_len: u32,
    pub app_name_off: u32,
    pub app_name_len: u32,
    pub exe_path_off: u32,
    pub exe_path_len: u32,
    pub ppid: i32,

    pub physical_footprint: u64,
    pub resident_size: u64,
    pub compressed_size: u64,
    pub wired_size: u64,
    pub private_size: u64,
    pub shared_size: u64,
    pub purgeable_size: u64,
    pub cpu_time_nanos: u64,
    pub cpu_percent: f64,

    pub is_restricted: u8,
    pub _pad: [u8; 7],
}

#[repr(C)]
pub struct MrmProcessBatch {
    pub records: *const MrmProcessRecord,
    pub count: usize,
    pub strings: *const u8,
    pub strings_len: usize,
    pub unreadable_count: usize,
    pub _opaque: *mut c_void,
}

impl MrmProcessBatch {
    /// # Safety
    /// The batch must not have been freed.
    pub unsafe fn records(&self) -> &[MrmProcessRecord] {
        if self.records.is_null() || self.count == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(self.records, self.count)
        }
    }

    /// A string of one of the records, or None when it is absent.
    ///
    /// # Safety
    /// The batch must not have been freed.
    pub unsafe fn string(&self, off: u32, len: u32) -> Option<&str> {
        if off == NO_STRING_OFFSET || self.strings.is_null() {
            return None;
        }
        let arena = std::slice::from_raw_parts(self.strings, self.strings_len);
        let start = off as usize;
        arena
            .get(start..start.checked_add(len as usize)?)
            .and_then(|bytes| std::str::from_utf8(bytes).ok())
    }
}

struct OwnedBatch {
    records: Vec<MrmProcessRecord>,
    strings: Vec<u8>,
}

/// Compact entry (16 bytes) for sorted-vector CPU% tracking.
#[derive(Copy, Clone)]
struct CpuEntry {
    pid: i32,
    pct: f32,
    cpu_ns: u64,
}

/// Low-memory stateful per-process CPU% tracker matching `TelemetryCollectorActor`.
/// Uses two flat sorted vectors (~7 KB for 430 PIDs) instead of four hash tables.
pub struct MrmCpuTracker {
    last: Vec<CpuEntry>,
    next: Vec<CpuEntry>,
    last_sample_ns: u64,
}

impl MrmCpuTracker {
    pub fn new() -> Self {
        Self {
            last: Vec::new(),
            next: Vec::new(),
            last_sample_ns: 0,
        }
    }

    pub fn shrink(&mut self) {
        self.last.shrink_to_fit();
        self.next.clear();
        self.next.shrink_to_fit();
    }

    pub fn apply(&mut self, records: &mut [MrmProcessRecord]) {
        let now = unsafe { mrm_shim_uptime_nanos() };
        let elapsed = if self.last_sample_ns == 0 {
            0.0
        } else {
            now.wrapping_sub(self.last_sample_ns) as f64
        };
        let measure = elapsed >= 1_000_000_000.0;
        let update_state = measure || self.last_sample_ns == 0;

        if update_state {
            self.next.clear();
            if self.next.capacity() < records.len() {
                self.next.reserve_exact(records.len() - self.next.len());
            }
        }

        for rec in records.iter_mut() {
            let pid = rec.pid;
            let cpu = rec.cpu_time_nanos;
            let found = self.last.binary_search_by_key(&pid, |e| e.pid).ok();
            let percent = if measure {
                match found {
                    Some(idx) if cpu >= self.last[idx].cpu_ns => {
                        (cpu - self.last[idx].cpu_ns) as f64 / elapsed * 100.0
                    }
                    _ => 0.0,
                }
            } else {
                found.map_or(0.0, |idx| self.last[idx].pct as f64)
            };
            rec.cpu_percent = percent;
            if update_state {
                self.next.push(CpuEntry {
                    pid,
                    pct: percent as f32,
                    cpu_ns: cpu,
                });
            }
        }

        if update_state {
            self.next.sort_unstable_by_key(|e| e.pid);
            std::mem::swap(&mut self.last, &mut self.next);
            self.next.clear();
            if self.next.capacity() > self.last.len().saturating_add(128) {
                self.next.shrink_to_fit();
            }
            self.last_sample_ns = now;
        }
    }
}

/// Process identity fingerprint validated against `proc_bsdinfo` on every walk
/// so both PID reuse and `execve()` automatically invalidate the cache.
#[derive(Clone, PartialEq, Eq)]
struct ProcFingerprint {
    start_tvsec: u64,
    start_tvusec: u64,
    uid: u32,
    name_len: u8,
    comm_len: u8,
    name: [u8; 32],
    comm: [u8; 16],
}

impl ProcFingerprint {
    #[inline]
    fn from_bsd(bsd: &MrmShimBsdInfo) -> Self {
        let mut name = [0u8; 32];
        let nlen = (bsd.name_len as usize).min(32);
        name[..nlen].copy_from_slice(&bsd.name[..nlen]);
        let mut comm = [0u8; 16];
        let clen = (bsd.comm_len as usize).min(16);
        comm[..clen].copy_from_slice(&bsd.comm[..clen]);
        Self {
            start_tvsec: bsd.start_tvsec,
            start_tvusec: bsd.start_tvusec,
            uid: bsd.uid,
            name_len: nlen as u8,
            comm_len: clen as u8,
            name,
            comm,
        }
    }
}

/// Single-allocation process metadata: `name`, `bundle_path`, and `app_name`
/// are stored as compact `u16` byte ranges inside one `Box<str>` (`exe_path`,
/// or the fallback BSD name when no executable path is available).
struct CachedProcMeta {
    fingerprint: ProcFingerprint,
    storage: Box<str>,
    name_start: u16,
    name_end: u16,
    bundle_end: u16,
    app_start: u16,
    app_end: u16,
    has_exe: bool,
}

impl CachedProcMeta {
    #[inline]
    fn name(&self) -> &str {
        &self.storage[self.name_start as usize..self.name_end as usize]
    }

    #[inline]
    fn bundle_path(&self) -> Option<&str> {
        if self.bundle_end > 0 {
            Some(&self.storage[..self.bundle_end as usize])
        } else {
            None
        }
    }

    #[inline]
    fn app_name(&self) -> Option<&str> {
        if self.app_end > self.app_start {
            Some(&self.storage[self.app_start as usize..self.app_end as usize])
        } else {
            None
        }
    }

    #[inline]
    fn exe_path(&self) -> Option<&str> {
        if self.has_exe {
            Some(&self.storage)
        } else {
            None
        }
    }

    #[inline]
    fn uid(&self) -> u32 {
        self.fingerprint.uid
    }
}

enum MetaRef {
    Cached,
    Fresh(CachedProcMeta),
}

struct CollectedProc {
    pid: i32,
    ppid: i32,
    meta: MetaRef,
    physical_footprint: u64,
    resident_size: u64,
    compressed_size: u64,
    wired_size: u64,
    private_size: u64,
    shared_size: u64,
    purgeable_size: u64,
    cpu_time_nanos: u64,
    is_restricted: bool,
}

static OWN_PID: OnceLock<i32> = OnceLock::new();
static CAN_INSPECT_OTHER_TASKS: OnceLock<bool> = OnceLock::new();
static UID_CACHE: OnceLock<RwLock<FastMap<u32, Arc<str>>>> = OnceLock::new();
static PROC_META_CACHE: OnceLock<RwLock<FastMap<i32, CachedProcMeta>>> = OnceLock::new();

#[inline]
fn own_pid() -> i32 {
    *OWN_PID.get_or_init(|| unsafe { mrm_shim_getpid() })
}

#[inline]
fn can_inspect_other_tasks() -> bool {
    *CAN_INSPECT_OTHER_TASKS.get_or_init(|| unsafe { mrm_shim_geteuid() == 0 })
}

#[inline]
fn uid_cache() -> &'static RwLock<FastMap<u32, Arc<str>>> {
    UID_CACHE.get_or_init(|| RwLock::new(FastMap::with_capacity_and_hasher(8, FastBuildHasher)))
}

#[inline]
fn proc_meta_cache() -> &'static RwLock<FastMap<i32, CachedProcMeta>> {
    PROC_META_CACHE
        .get_or_init(|| RwLock::new(FastMap::with_capacity_and_hasher(256, FastBuildHasher)))
}

pub fn clear_process_cache() {
    if let Ok(mut guard) = proc_meta_cache().write() {
        guard.clear();
        guard.shrink_to_fit();
    }
}

/// Trim slack capacity from Rust process & UID caches (called when window closes
/// or macOS reports memory pressure).
pub fn shrink_caches() {
    if let Ok(mut guard) = proc_meta_cache().write() {
        guard.shrink_to_fit();
    }
    if let Ok(mut guard) = uid_cache().write() {
        guard.shrink_to_fit();
    }
}

pub fn lookup_username_arc(uid: u32) -> Arc<str> {
    if let Ok(guard) = uid_cache().read() {
        if let Some(cached) = guard.get(&uid) {
            return Arc::clone(cached);
        }
    }

    let mut buf = [0u8; 256];
    let len = unsafe { mrm_shim_lookup_pwuid(uid, buf.as_mut_ptr(), buf.len()) };
    let resolved: Arc<str> = if len > 0 {
        Arc::from(String::from_utf8_lossy(&buf[..len as usize]).as_ref())
    } else {
        match uid {
            0 => Arc::from("root"),
            65534 => Arc::from("nobody"),
            other => Arc::from(other.to_string().as_str()),
        }
    };

    if let Ok(mut guard) = uid_cache().write() {
        guard.insert(uid, Arc::clone(&resolved));
    }
    resolved
}

/// Extract last non-empty path component without Foundation/NSString bridging.
#[inline]
pub fn last_path_component(path: &str) -> &str {
    let trimmed = path.trim_end_matches('/');
    if trimmed.is_empty() {
        return "";
    }
    match trimmed.rfind('/') {
        Some(idx) => &trimmed[idx + 1..],
        None => trimmed,
    }
}

/// Outermost `.app` bundle path and display name from an executable path.
#[inline]
pub fn extract_app_bundle(exe: &str) -> Option<(&str, &str)> {
    let idx = exe.find(".app/")?;
    let bundle_path = &exe[..idx + 4];
    let component = last_path_component(bundle_path);
    let app_name = component.strip_suffix(".app").unwrap_or(component);
    Some((bundle_path, app_name))
}

fn extract_bsd_name_string(pid: i32, bsd: &MrmShimBsdInfo) -> Box<str> {
    let nlen = (bsd.name_len as usize).min(bsd.name.len());
    if nlen > 0 {
        return String::from_utf8_lossy(&bsd.name[..nlen]).into_owned().into_boxed_str();
    }
    let clen = (bsd.comm_len as usize).min(bsd.comm.len());
    if clen > 0 {
        return String::from_utf8_lossy(&bsd.comm[..clen]).into_owned().into_boxed_str();
    }
    format!("PID {pid}").into_boxed_str()
}

fn build_proc_meta(
    pid: i32,
    bsd: &MrmShimBsdInfo,
    fingerprint: ProcFingerprint,
    path_buf: &mut [u8; 4096],
) -> CachedProcMeta {
    let path_len =
        unsafe { mrm_shim_proc_pidpath(pid, path_buf.as_mut_ptr(), path_buf.len() as u32) };
    if path_len > 0 {
        let slice = &path_buf[..(path_len as usize).min(path_buf.len())];
        let exe_owned = String::from_utf8_lossy(slice).into_owned();
        if exe_owned.len() <= u16::MAX as usize {
            let trimmed = exe_owned.trim_end_matches('/');
            let (name_start, name_end) = if !trimmed.is_empty() {
                let start = trimmed.rfind('/').map_or(0, |i| i + 1);
                (start as u16, trimmed.len() as u16)
            } else {
                (0, 0)
            };

            let (bundle_end, app_start, app_end) = if let Some(dot_app) = exe_owned.find(".app/") {
                let b_end = dot_app + 4;
                let comp_start = exe_owned[..b_end].rfind('/').map_or(0, |i| i + 1);
                let a_end = dot_app;
                (b_end as u16, comp_start as u16, a_end as u16)
            } else {
                (0, 0, 0)
            };

            if name_end > name_start {
                return CachedProcMeta {
                    fingerprint,
                    storage: exe_owned.into_boxed_str(),
                    name_start,
                    name_end,
                    bundle_end,
                    app_start,
                    app_end,
                    has_exe: true,
                };
            }
        }
    }

    let fallback = extract_bsd_name_string(pid, bsd);
    let end = fallback.len().min(u16::MAX as usize) as u16;
    CachedProcMeta {
        fingerprint,
        storage: fallback,
        name_start: 0,
        name_end: end,
        bundle_end: 0,
        app_start: 0,
        app_end: 0,
        has_exe: false,
    }
}

#[inline]
fn collect_one_pid(
    pid: i32,
    own: i32,
    can_other: bool,
    cache: &FastMap<i32, CachedProcMeta>,
    path_buf: &mut [u8; 4096],
) -> Option<CollectedProc> {
    let mut bsd = MrmShimBsdInfo::default();
    if unsafe { mrm_shim_proc_bsdinfo(pid, &mut bsd) } == 0 {
        return None;
    }

    let fp = ProcFingerprint::from_bsd(&bsd);
    let meta = match cache.get(&pid) {
        Some(existing) if existing.fingerprint == fp => MetaRef::Cached,
        _ => MetaRef::Fresh(build_proc_meta(pid, &bsd, fp, path_buf)),
    };

    let mut ru = MrmShimRusage::default();
    let (mut phys_footprint, mut resident_size, wired_size, cpu_time_nanos) =
        if unsafe { mrm_shim_proc_rusage_v4(pid, &mut ru) } != 0 {
            let total_ticks = ru.user_time.wrapping_add(ru.system_time);
            (
                ru.phys_footprint,
                ru.resident_size,
                ru.wired_size,
                mach_ticks_to_nanos(total_ticks),
            )
        } else {
            (0, 0, 0, 0)
        };

    let mut compressed = 0u64;
    let mut private_size = 0u64;
    let mut shared_size = 0u64;
    let mut purgeable_size = 0u64;
    let mut is_restricted = false;

    if pid == own || can_other {
        let mut vm = MrmShimTaskVm::default();
        let status = unsafe { mrm_shim_task_vm_info_for_pid(pid, &mut vm) };
        if status == 2 {
            compressed = vm.compressed;
            private_size = vm.internal_size;
            shared_size = vm.external_size;
            purgeable_size = vm.purgeable_volatile_resident;
            if vm.phys_footprint > 0 {
                phys_footprint = vm.phys_footprint;
            }
            if vm.resident_size > 0 {
                resident_size = vm.resident_size;
            }
        } else if status == 0 {
            is_restricted = pid != own;
        }
    } else {
        is_restricted = true;
    }

    Some(CollectedProc {
        pid,
        ppid: bsd.ppid,
        meta,
        physical_footprint: phys_footprint,
        resident_size,
        compressed_size: compressed,
        wired_size,
        private_size,
        shared_size,
        purgeable_size,
        cpu_time_nanos,
        is_restricted,
    })
}

/// Calls `f` with a slice of all positive running PIDs using a stack buffer
/// when ≤ 1,024 PIDs (avoiding heap allocation on every walk).
fn with_all_positive_pids<R>(f: impl FnOnce(&[i32]) -> R) -> R {
    let count = unsafe { mrm_shim_list_all_pids(std::ptr::null_mut(), 0) };
    if count <= 0 {
        return f(&[]);
    }
    let cap = (count as usize).saturating_add(256);
    if cap <= 1024 {
        let mut stack = [0i32; 1024];
        let written = unsafe { mrm_shim_list_all_pids(stack.as_mut_ptr(), 1024) };
        if written <= 0 {
            return f(&[]);
        }
        let n = (written as usize).min(1024);
        // Compact positive PIDs in-place on the stack.
        let mut out_len = 0usize;
        for i in 0..n {
            if stack[i] > 0 {
                stack[out_len] = stack[i];
                out_len += 1;
            }
        }
        f(&stack[..out_len])
    } else {
        let mut heap = vec![0i32; cap];
        let written = unsafe { mrm_shim_list_all_pids(heap.as_mut_ptr(), cap as i32) };
        if written <= 0 {
            return f(&[]);
        }
        heap.truncate((written as usize).min(cap));
        heap.retain(|&p| p > 0);
        f(&heap)
    }
}

fn pack_batch(collected: &[CollectedProc], cache: &FastMap<i32, CachedProcMeta>) -> OwnedBatch {
    let mut records = Vec::with_capacity(collected.len());
    let mut strings = Vec::with_capacity(collected.len() * 44);
    let mut intern: FastMap<&str, (u32, u32)> =
        FastMap::with_capacity_and_hasher(collected.len() + 32, FastBuildHasher);
    // Tiny per-batch UID -> (off, len) cache (typically 1–3 entries).
    let mut uid_intern: FastMap<u32, (u32, u32)> =
        FastMap::with_capacity_and_hasher(8, FastBuildHasher);

    macro_rules! intern_str {
        ($s:expr) => {{
            let s: &str = $s;
            if let Some(&pair) = intern.get(s) {
                pair
            } else {
                let off = strings.len() as u32;
                let len = s.len() as u32;
                strings.extend_from_slice(s.as_bytes());
                intern.insert(s, (off, len));
                (off, len)
            }
        }};
    }

    for item in collected {
        let meta: &CachedProcMeta = match &item.meta {
            MetaRef::Fresh(m) => m,
            MetaRef::Cached => match cache.get(&item.pid) {
                Some(m) => m,
                None => continue,
            },
        };

        let (name_off, name_len) = intern_str!(meta.name());
        let uid = meta.uid();
        let (user_off, user_len) = if let Some(&pair) = uid_intern.get(&uid) {
            pair
        } else {
            let uname = lookup_username_arc(uid);
            let off = strings.len() as u32;
            let len = uname.len() as u32;
            strings.extend_from_slice(uname.as_bytes());
            uid_intern.insert(uid, (off, len));
            (off, len)
        };
        let (bundle_path_off, bundle_path_len) = match meta.bundle_path() {
            Some(s) => intern_str!(s),
            None => (NO_STRING_OFFSET, 0),
        };
        let (app_name_off, app_name_len) = match meta.app_name() {
            Some(s) => intern_str!(s),
            None => (NO_STRING_OFFSET, 0),
        };
        let (exe_path_off, exe_path_len) = match meta.exe_path() {
            Some(s) => intern_str!(s),
            None => (NO_STRING_OFFSET, 0),
        };

        records.push(MrmProcessRecord {
            pid: item.pid,
            name_off,
            name_len,
            user_off,
            user_len,
            bundle_path_off,
            bundle_path_len,
            app_name_off,
            app_name_len,
            exe_path_off,
            exe_path_len,
            ppid: item.ppid,
            physical_footprint: item.physical_footprint,
            resident_size: item.resident_size,
            compressed_size: item.compressed_size,
            wired_size: item.wired_size,
            private_size: item.private_size,
            shared_size: item.shared_size,
            purgeable_size: item.purgeable_size,
            cpu_time_nanos: item.cpu_time_nanos,
            cpu_percent: 0.0,
            is_restricted: u8::from(item.is_restricted),
            _pad: [0; 7],
        });
    }

    let _ = intern;
    strings.shrink_to_fit();
    OwnedBatch { records, strings }
}

fn into_ffi_batch(
    mut owned: OwnedBatch,
    unreadable_count: usize,
    tracker: Option<&mut MrmCpuTracker>,
) -> MrmProcessBatch {
    if let Some(tr) = tracker {
        tr.apply(&mut owned.records);
    }
    let boxed = Box::new(owned);
    let records = boxed.records.as_ptr();
    let count = boxed.records.len();
    let strings = boxed.strings.as_ptr();
    let strings_len = boxed.strings.len();
    let opaque = Box::into_raw(boxed) as *mut c_void;
    MrmProcessBatch {
        records,
        count,
        strings,
        strings_len,
        unreadable_count,
        _opaque: opaque,
    }
}

/// Single-threaded by default to minimize physical memory footprint: a warm
/// single-threaded walk completes in < 1 ms (~20x faster than the legacy Swift
/// path) while avoiding per-thread POSIX stacks and libmalloc magazine pages
/// (~500–800 KB of dirty RAM). Callers that explicitly want multi-threaded
/// sweeps can still invoke `mrm_rs_collect_all_processes_threads`.
const DEFAULT_WALK_THREADS: usize = 1;

pub fn collect_all_processes_with_threads(
    threads: usize,
    tracker: Option<&mut MrmCpuTracker>,
) -> MrmProcessBatch {
    let own = own_pid();
    let can_other = can_inspect_other_tasks();

    with_all_positive_pids(|pids| {
        let total_pids = pids.len();
        let (mut collected, owned_opt, has_fresh, cache_len): (
            Vec<CollectedProc>,
            Option<OwnedBatch>,
            bool,
            usize,
        ) = {
            let cache_guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
            let cache_ref = &*cache_guard;

            let max_hw = std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4);
            let worker_count = threads.min(max_hw).max(1).min((total_pids / 48).max(1));

            let collected = if worker_count <= 1 {
                let mut out = Vec::with_capacity(total_pids / 2 + 16);
                let mut path_buf = [0u8; 4096];
                for &pid in pids {
                    if let Some(item) = collect_one_pid(pid, own, can_other, cache_ref, &mut path_buf)
                    {
                        out.push(item);
                    }
                }
                out
            } else {
                let chunk_size = total_pids.div_ceil(worker_count);
                let mut chunks = pids.chunks(chunk_size);
                let first_chunk = chunks.next().unwrap_or(&[]);
                let mut merged = Vec::with_capacity(total_pids / 2 + 16);

                std::thread::scope(|s| {
                    let mut handles = Vec::with_capacity(worker_count - 1);
                    for chunk in chunks {
                        handles.push(s.spawn(move || {
                            let mut local = Vec::with_capacity(chunk.len() / 2 + 8);
                            let mut path_buf = [0u8; 4096];
                            for &pid in chunk {
                                if let Some(item) =
                                    collect_one_pid(pid, own, can_other, cache_ref, &mut path_buf)
                                {
                                    local.push(item);
                                }
                            }
                            local
                        }));
                    }

                    let mut path_buf = [0u8; 4096];
                    for &pid in first_chunk {
                        if let Some(item) =
                            collect_one_pid(pid, own, can_other, cache_ref, &mut path_buf)
                        {
                            merged.push(item);
                        }
                    }

                    for h in handles {
                        if let Ok(local) = h.join() {
                            merged.extend(local);
                        }
                    }
                });

                merged
            };

            let any_fresh = collected.iter().any(|c| matches!(c.meta, MetaRef::Fresh(_)));
            // Fast path: when there are no cache misses, pack immediately under the
            // existing read lock (zero write-lock acquisition unless pruning is needed).
            let packed = if !any_fresh {
                Some(pack_batch(&collected, cache_ref))
            } else {
                None
            };
            (collected, packed, any_fresh, cache_ref.len())
        };

        let unreadable = total_pids.saturating_sub(collected.len());

        let owned = if let Some(packed) = owned_opt {
            if cache_len > collected.len() + 32 {
                if let Ok(mut guard) = proc_meta_cache().write() {
                    let mut alive: FastMap<i32, ()> =
                        FastMap::with_capacity_and_hasher(collected.len(), FastBuildHasher);
                    for item in &collected {
                        alive.insert(item.pid, ());
                    }
                    guard.retain(|pid, _| alive.contains_key(pid));
                    if guard.capacity() > guard.len() + 64 {
                        guard.shrink_to_fit();
                    }
                }
            }
            packed
        } else {
            // Merge fresh metadata into the cache, prune dead PIDs, and pack while holding the lock.
            if has_fresh {
                let mut guard = proc_meta_cache().write().unwrap_or_else(|e| e.into_inner());
                for item in &mut collected {
                    if let MetaRef::Fresh(meta) = std::mem::replace(&mut item.meta, MetaRef::Cached) {
                        guard.insert(item.pid, meta);
                    }
                }
                if guard.len() > collected.len() + 32 {
                    let mut alive: FastMap<i32, ()> =
                        FastMap::with_capacity_and_hasher(collected.len(), FastBuildHasher);
                    for item in &collected {
                        alive.insert(item.pid, ());
                    }
                    guard.retain(|pid, _| alive.contains_key(pid));
                    if guard.capacity() > guard.len() + 64 {
                        guard.shrink_to_fit();
                    }
                }
                pack_batch(&collected, &guard)
            } else {
                let guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
                pack_batch(&collected, &guard)
            }
        };

        into_ffi_batch(owned, unreadable, tracker)
    })
}

pub fn collect_all_processes(tracker: Option<&mut MrmCpuTracker>) -> MrmProcessBatch {
    collect_all_processes_with_threads(DEFAULT_WALK_THREADS, tracker)
}

pub fn collect_single_process(pid: i32) -> MrmProcessBatch {
    let own = own_pid();
    let can_other = can_inspect_other_tasks();
    let mut path_buf = [0u8; 4096];

    let found = {
        let cache_guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
        collect_one_pid(pid, own, can_other, &cache_guard, &mut path_buf)
    };

    let Some(mut item) = found else {
        return into_ffi_batch(
            OwnedBatch {
                records: Vec::new(),
                strings: Vec::new(),
            },
            0,
            None,
        );
    };

    let owned = if let MetaRef::Fresh(meta) = std::mem::replace(&mut item.meta, MetaRef::Cached) {
        let mut guard = proc_meta_cache().write().unwrap_or_else(|e| e.into_inner());
        guard.insert(pid, meta);
        pack_batch(&[item], &guard)
    } else {
        let guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
        pack_batch(&[item], &guard)
    };

    into_ffi_batch(owned, 0, None)
}

pub unsafe fn free_process_batch(batch: MrmProcessBatch) {
    if !batch._opaque.is_null() {
        drop(Box::from_raw(batch._opaque as *mut OwnedBatch));
    }
}
