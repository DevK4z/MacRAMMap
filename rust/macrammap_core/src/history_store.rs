//! Seven days of history, one sample a minute, in 24 bytes each: 10 080
//! samples take ~240 KB, in memory and on disk alike.
//!
//! File: a 16-byte header, then the records exactly as they are in memory,
//! little-endian.
//!
//! | offset | size | field                                  |
//! |--------|------|----------------------------------------|
//! | 0      | 4    | magic `MRMH`                           |
//! | 4      | 2    | version (2; version 1 was JSON)        |
//! | 6      | 2    | record size (24)                       |
//! | 8      | 4    | record count                           |
//! | 12     | 4    | FNV-1a checksum of the records         |
//!
//! Record: seconds since 2001-01-01 (u32); used, app, wired, compressed,
//! cached and swap in 64 KB units (u24 each, up to 1 TB); CPU load in 1/10000
//! plus one, 0 = unknown (14 bits) and pressure (2 bits).

use crate::history::{bin, summarize, MrmHistoryBin, MrmHistorySample, MrmHistorySummary};

pub const RECORD_SIZE: usize = 24;
const HEADER_SIZE: usize = 16;
const MAGIC: &[u8; 4] = b"MRMH";
pub const VERSION: u16 = 2;

pub const KEEP_SECS: u32 = 7 * 24 * 3600;
/// Expired samples are dropped this many at a time, not one every minute.
const PRUNE_BATCH: usize = 60;
/// Memory grows by half a day of samples (17 KB) instead of doubling.
const GROW_BY: usize = 720;

const UNIT_SHIFT: u32 = 16;
const U24_MAX: u64 = 0xFF_FFFF;

type Record = [u8; RECORD_SIZE];

#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct MrmHistoryRecord {
    /// Seconds since 2001-01-01 (Foundation's reference date).
    pub time_ref_secs: f64,
    pub used_bytes: u64,
    pub app_bytes: u64,
    pub wired_bytes: u64,
    pub compressed_bytes: u64,
    pub cached_bytes: u64,
    pub swap_bytes: u64,
    /// 0 unknown, 1 normal, 2 warning, 4 critical.
    pub pressure: i32,
    /// 0…1, negative = unknown.
    pub cpu_load: f64,
}

fn put_u24(out: &mut [u8], bytes: u64) {
    let units = (bytes.saturating_add(1 << (UNIT_SHIFT - 1)) >> UNIT_SHIFT).min(U24_MAX) as u32;
    out[..3].copy_from_slice(&units.to_le_bytes()[..3]);
}

fn get_u24(raw: &[u8]) -> u64 {
    (u32::from_le_bytes([raw[0], raw[1], raw[2], 0]) as u64) << UNIT_SHIFT
}

fn pack(r: &MrmHistoryRecord) -> Record {
    let mut out = [0u8; RECORD_SIZE];
    // `as` saturates, and turns NaN into 0.
    out[..4].copy_from_slice(&(r.time_ref_secs.round() as u32).to_le_bytes());
    let fields = [
        r.used_bytes,
        r.app_bytes,
        r.wired_bytes,
        r.compressed_bytes,
        r.cached_bytes,
        r.swap_bytes,
    ];
    for (i, value) in fields.into_iter().enumerate() {
        put_u24(&mut out[4 + i * 3..], value);
    }
    let cpu = if r.cpu_load >= 0.0 {
        (r.cpu_load.min(1.0) * 10_000.0).round() as u16 + 1
    } else {
        0
    };
    let pressure: u16 = match r.pressure {
        1 => 1,
        2 => 2,
        4 => 3,
        _ => 0,
    };
    out[22..].copy_from_slice(&(cpu | pressure << 14).to_le_bytes());
    out
}

fn time_of(raw: &Record) -> u32 {
    u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]])
}

fn unpack(raw: &Record) -> MrmHistoryRecord {
    let tail = u16::from_le_bytes([raw[22], raw[23]]);
    let cpu = tail & 0x3FFF;
    MrmHistoryRecord {
        time_ref_secs: time_of(raw) as f64,
        used_bytes: get_u24(&raw[4..]),
        app_bytes: get_u24(&raw[7..]),
        wired_bytes: get_u24(&raw[10..]),
        compressed_bytes: get_u24(&raw[13..]),
        cached_bytes: get_u24(&raw[16..]),
        swap_bytes: get_u24(&raw[19..]),
        pressure: [0, 1, 2, 4][(tail >> 14) as usize],
        cpu_load: if cpu == 0 {
            -1.0
        } else {
            (cpu - 1) as f64 / 10_000.0
        },
    }
}

fn sample(raw: &Record) -> MrmHistorySample {
    let r = unpack(raw);
    MrmHistorySample {
        time_ref_secs: r.time_ref_secs,
        used_bytes: r.used_bytes,
        swap_bytes: r.swap_bytes,
        pressure: r.pressure,
        cpu_load: r.cpu_load,
    }
}

fn fnv1a(bytes: &[u8]) -> u32 {
    bytes
        .iter()
        .fold(0x811c_9dc5, |h, &b| (h ^ b as u32).wrapping_mul(0x0100_0193))
}

#[derive(Debug, PartialEq, Eq)]
pub enum DecodeError {
    /// Not a history file, cut short, or damaged.
    Corrupt,
    /// Written by a newer MacRAMMap.
    NewerVersion(u16),
}

/// Always in time order.
#[derive(Default)]
pub struct MrmHistoryStore {
    records: Vec<Record>,
}

impl MrmHistoryStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    pub fn get(&self, index: usize) -> Option<MrmHistoryRecord> {
        self.records.get(index).map(unpack)
    }

    pub fn last_time(&self) -> Option<f64> {
        self.records.last().map(|r| time_of(r) as f64)
    }

    pub fn push(&mut self, record: &MrmHistoryRecord) {
        let raw = pack(record);
        let time = time_of(&raw);
        // The clock was set back: samples "from the future" would break the
        // time order.
        while self.records.last().is_some_and(|last| time_of(last) > time) {
            self.records.pop();
        }
        if self.records.len() == self.records.capacity() {
            self.records.reserve_exact(GROW_BY);
        }
        self.records.push(raw);
        self.prune(time);
    }

    fn prune(&mut self, now: u32) {
        let expired = self.index_since(now.saturating_sub(KEEP_SECS) as f64);
        if expired >= PRUNE_BATCH {
            self.records.drain(..expired);
        }
    }

    /// Drops everything older than seven days before `now`.
    pub fn expire(&mut self, now: f64) {
        let expired = self.index_since(now - KEEP_SECS as f64);
        self.records.drain(..expired);
    }

    pub fn clear(&mut self) {
        self.records = Vec::new();
    }

    pub fn shrink(&mut self) {
        self.records.shrink_to_fit();
    }

    /// Index of the first sample at or after `since`.
    fn index_since(&self, since: f64) -> usize {
        self.records.partition_point(|r| (time_of(r) as f64) < since)
    }

    fn samples_since(&self, since: f64) -> impl Iterator<Item = MrmHistorySample> + '_ {
        self.records[self.index_since(since)..].iter().map(sample)
    }

    pub fn summary(&self, since: f64) -> MrmHistorySummary {
        summarize(self.samples_since(since))
    }

    pub fn bins(&self, since: f64, slot: f64) -> Vec<MrmHistoryBin> {
        bin(self.samples_since(since), slot)
    }

    /// Swap in use at the first sample at or after `since`.
    pub fn swap_since(&self, since: f64) -> Option<u64> {
        self.records
            .get(self.index_since(since))
            .map(|r| unpack(r).swap_bytes)
    }

    pub fn encode(&self) -> Vec<u8> {
        let body = self.records.as_flattened();
        let mut out = Vec::with_capacity(HEADER_SIZE + body.len());
        out.extend_from_slice(MAGIC);
        out.extend_from_slice(&VERSION.to_le_bytes());
        out.extend_from_slice(&(RECORD_SIZE as u16).to_le_bytes());
        out.extend_from_slice(&(self.records.len() as u32).to_le_bytes());
        out.extend_from_slice(&fnv1a(body).to_le_bytes());
        out.extend_from_slice(body);
        out
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, DecodeError> {
        let header = bytes.get(..HEADER_SIZE).ok_or(DecodeError::Corrupt)?;
        let u16_at = |i: usize| u16::from_le_bytes([header[i], header[i + 1]]);
        let u32_at =
            |i: usize| u32::from_le_bytes([header[i], header[i + 1], header[i + 2], header[i + 3]]);
        if &header[..4] != MAGIC {
            return Err(DecodeError::Corrupt);
        }
        if u16_at(4) > VERSION {
            return Err(DecodeError::NewerVersion(u16_at(4)));
        }
        let body = &bytes[HEADER_SIZE..];
        if u16_at(4) != VERSION
            || u16_at(6) as usize != RECORD_SIZE
            || (u32_at(8) as usize).checked_mul(RECORD_SIZE) != Some(body.len())
            || u32_at(12) != fnv1a(body)
        {
            return Err(DecodeError::Corrupt);
        }
        let mut records = Vec::with_capacity(body.len() / RECORD_SIZE + GROW_BY);
        records.extend(
            body.chunks_exact(RECORD_SIZE)
                .map(|c| Record::try_from(c).expect("chunk size")),
        );
        records.sort_by_key(time_of);
        Ok(Self { records })
    }
}

/// Status of `mrm_rs_history_store_decode`.
pub const DECODED: i32 = 0;
pub const DECODE_CORRUPT: i32 = 1;
pub const DECODE_NEWER_VERSION: i32 = 2;

#[cfg(test)]
mod tests {
    use super::*;

    const GIB: u64 = 1 << 30;
    const START: f64 = 800_000_000.0;

    fn record(minute: u32) -> MrmHistoryRecord {
        MrmHistoryRecord {
            time_ref_secs: START + minute as f64 * 60.0,
            used_bytes: 8 * GIB,
            app_bytes: 5 * GIB,
            wired_bytes: 2 * GIB,
            compressed_bytes: GIB,
            cached_bytes: 3 * GIB,
            swap_bytes: minute as u64 * (1 << 20),
            pressure: 1,
            cpu_load: 0.25,
        }
    }

    fn store(minutes: u32) -> MrmHistoryStore {
        let mut store = MrmHistoryStore::new();
        for m in 0..minutes {
            store.push(&record(m));
        }
        store
    }

    #[test]
    fn records_survive_packing() {
        for (pressure, cpu) in [(0, -1.0), (1, 0.0), (2, 0.1234), (4, 1.0)] {
            let r = MrmHistoryRecord {
                pressure,
                cpu_load: cpu,
                ..record(3)
            };
            assert_eq!(unpack(&pack(&r)), r);
        }
        // Off by at most half a unit; out-of-range values are clamped.
        let odd = MrmHistoryRecord {
            used_bytes: 12_345_678_901,
            swap_bytes: u64::MAX,
            cpu_load: 7.0,
            ..record(0)
        };
        let back = unpack(&pack(&odd));
        assert!(back.used_bytes.abs_diff(odd.used_bytes) <= 32 * 1024);
        assert_eq!(back.swap_bytes, U24_MAX << 16);
        assert_eq!(back.cpu_load, 1.0);
    }

    #[test]
    fn a_week_round_trips_in_about_240_kb() {
        let store = store(10_080);
        assert_eq!(store.len(), 10_080);
        let bytes = store.encode();
        assert_eq!(bytes.len(), 16 + 10_080 * 24);
        let back = MrmHistoryStore::decode(&bytes).ok().unwrap();
        assert_eq!(back.records, store.records);
    }

    #[test]
    fn only_seven_days_are_kept() {
        let mut store = store(10_080 + 300);
        assert!(store.len() <= 10_081 + PRUNE_BATCH);
        store.expire(START + (10_080 + 300) as f64 * 60.0);
        assert_eq!(store.len(), 10_080);
        assert_eq!(store.get(0).unwrap().time_ref_secs, START + 300.0 * 60.0);
        store.expire(START * 2.0);
        assert!(store.is_empty());
    }

    #[test]
    fn damaged_files_are_rejected() {
        let good = store(10).encode();
        let corrupt = |bytes: &[u8]| MrmHistoryStore::decode(bytes).err();
        assert_eq!(corrupt(b""), Some(DecodeError::Corrupt));
        assert_eq!(corrupt(b"[{\"t\":1}] not a history"), Some(DecodeError::Corrupt));
        assert_eq!(corrupt(&good[..good.len() - 1]), Some(DecodeError::Corrupt));
        let mut flipped = good.clone();
        flipped[40] ^= 1;
        assert_eq!(corrupt(&flipped), Some(DecodeError::Corrupt));
        let mut newer = good;
        newer[4] = 9;
        assert_eq!(corrupt(&newer), Some(DecodeError::NewerVersion(9)));
        assert!(MrmHistoryStore::decode(&store(0).encode()).ok().unwrap().is_empty());
    }

    #[test]
    fn a_clock_set_back_keeps_the_time_order() {
        let mut store = store(10);
        store.push(&record(4));
        assert_eq!(store.len(), 6);
        assert_eq!(store.last_time(), Some(START + 240.0));
    }

    #[test]
    fn queries_match_the_array_versions() {
        let store = store(300);
        let since = START + 100.0 * 60.0;
        let array: Vec<_> = store.samples_since(since).collect();
        assert_eq!(array.len(), 200);
        let a = store.summary(since);
        let b = crate::history::compute_history_summary(&array);
        assert_eq!(
            (a.coverage, a.peak_used, a.peak_swap, a.verdict),
            (b.coverage, b.peak_used, b.peak_swap, b.verdict)
        );
        let bins = store.bins(since, 600.0);
        assert_eq!(bins.len(), crate::history::compute_history_bins(&array, 600.0).len());
        assert_eq!(store.swap_since(since), Some(100 << 20));
        assert_eq!(store.swap_since(START * 2.0), None);
        assert!(store.bins(START * 2.0, 600.0).is_empty());
    }

    #[test]
    fn a_week_makes_at_most_169_hourly_bins() {
        let bins = store(10_080).bins(0.0, 3600.0);
        assert!((168..=169).contains(&bins.len()));
    }
}
