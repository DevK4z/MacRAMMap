//! Native Rust performance & low-memory core for MacRAMMap.
//! Exports a clean C ABI declared in `MacRAMMap/MachHelpers/include/MacRAMMapRust.h`.

pub mod csv;
pub mod details;
pub mod history;
pub mod history_store;
pub mod insights;
pub mod process;
mod shim;
pub mod system;
pub mod vmmap;

use crate::csv::{MrmByteBuffer, MrmCsvProcessInput};
use crate::details::MrmProcessDetails;
use crate::history::{MrmHistoryBinList, MrmHistorySample, MrmHistorySummary};
use crate::history_store::{MrmHistoryRecord, MrmHistoryStore};
use crate::insights::{MrmFootprintPointList, MrmInsightsStore, MrmLeakList};
use crate::process::{MrmCpuTracker, MrmProcessBatch};
use crate::system::{MrmCpuTicks, MrmGpuMemory, MrmSystemSnapshot};
use crate::vmmap::MrmVmMap;

// ─── System Telemetry FFI ────────────────────────────────────────────────────

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_capture_system_snapshot(out: *mut MrmSystemSnapshot) -> i32 {
    if out.is_null() {
        return -1;
    }
    match system::capture_system_snapshot() {
        Ok(snap) => {
            *out = snap;
            0
        }
        Err(kr) => kr,
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_get_cpu_ticks(out: *mut MrmCpuTicks) -> i32 {
    if out.is_null() {
        return -1;
    }
    match system::get_cpu_ticks() {
        Ok(ticks) => {
            *out = ticks;
            0
        }
        Err(kr) => kr,
    }
}

#[no_mangle]
pub extern "C" fn mrm_rs_mach_ticks_to_nanos(ticks: u64) -> u64 {
    system::mach_ticks_to_nanos(ticks)
}

#[no_mangle]
pub extern "C" fn mrm_rs_gpu_memory() -> MrmGpuMemory {
    system::gpu_memory()
}

// ─── Process Telemetry FFI ───────────────────────────────────────────────────

#[no_mangle]
pub extern "C" fn mrm_rs_cpu_tracker_new() -> *mut MrmCpuTracker {
    Box::into_raw(Box::new(MrmCpuTracker::new()))
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_cpu_tracker_free(tracker: *mut MrmCpuTracker) {
    if !tracker.is_null() {
        drop(Box::from_raw(tracker));
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_cpu_tracker_shrink(tracker: *mut MrmCpuTracker) {
    if !tracker.is_null() {
        (*tracker).shrink();
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_collect_all_processes(
    tracker: *mut MrmCpuTracker,
) -> MrmProcessBatch {
    let tr = if tracker.is_null() {
        None
    } else {
        Some(&mut *tracker)
    };
    process::collect_all_processes(tr)
}

#[no_mangle]
pub extern "C" fn mrm_rs_collect_single_process(pid: i32) -> MrmProcessBatch {
    process::collect_single_process(pid)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_process_batch(batch: MrmProcessBatch) {
    process::free_process_batch(batch);
}

#[no_mangle]
pub extern "C" fn mrm_rs_clear_process_cache() {
    process::clear_process_cache();
}

#[no_mangle]
pub extern "C" fn mrm_rs_shrink_caches() {
    process::shrink_caches();
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_lookup_username(
    uid: u32,
    out_buf: *mut u8,
    out_cap: usize,
) -> usize {
    let name = process::lookup_username_arc(uid);
    let bytes = name.as_bytes();
    if out_buf.is_null() || out_cap == 0 {
        return bytes.len();
    }
    let to_copy = bytes.len().min(out_cap);
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf, to_copy);
    to_copy
}

// ─── On-demand Process Details & VM Map FFI ──────────────────────────────────

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_process_details(
    pid: i32,
    members: *const i32,
    member_count: usize,
) -> MrmProcessDetails {
    let members = if members.is_null() || member_count == 0 {
        std::slice::from_ref(&pid)
    } else {
        std::slice::from_raw_parts(members, member_count)
    };
    details::collect_details(pid, members)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_process_details(d: MrmProcessDetails) {
    details::free_details(d);
}

#[no_mangle]
pub extern "C" fn mrm_rs_vm_map(pid: i32, max_regions: usize) -> MrmVmMap {
    vmmap::collect_map(pid, max_regions)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_vm_map(map: MrmVmMap) {
    vmmap::free_map(map);
}

// ─── History Analytics FFI ───────────────────────────────────────────────────

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_summary(
    samples: *const MrmHistorySample,
    count: usize,
    out_summary: *mut MrmHistorySummary,
) {
    if out_summary.is_null() {
        return;
    }
    let slice = if samples.is_null() || count == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(samples, count)
    };
    *out_summary = history::compute_history_summary(slice);
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_bins(
    samples: *const MrmHistorySample,
    count: usize,
    slot_secs: f64,
) -> MrmHistoryBinList {
    let slice = if samples.is_null() || count == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(samples, count)
    };
    history::into_ffi_bins(history::compute_history_bins(slice, slot_secs))
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_history_bins(list: MrmHistoryBinList) {
    history::free_history_bins(list);
}

// ─── 7-Day History Store FFI ─────────────────────────────────────────────────

#[no_mangle]
pub extern "C" fn mrm_rs_history_store_new() -> *mut MrmHistoryStore {
    Box::into_raw(Box::new(MrmHistoryStore::new()))
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_free(store: *mut MrmHistoryStore) {
    if !store.is_null() {
        drop(Box::from_raw(store));
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_count(store: *const MrmHistoryStore) -> usize {
    store.as_ref().map_or(0, MrmHistoryStore::len)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_get(
    store: *const MrmHistoryStore,
    index: usize,
    out: *mut MrmHistoryRecord,
) -> bool {
    match store.as_ref().and_then(|s| s.get(index)) {
        Some(record) if !out.is_null() => {
            *out = record;
            true
        }
        _ => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_push(
    store: *mut MrmHistoryStore,
    record: *const MrmHistoryRecord,
) {
    if let (Some(store), Some(record)) = (store.as_mut(), record.as_ref()) {
        store.push(record);
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_expire(store: *mut MrmHistoryStore, now: f64) {
    if let Some(store) = store.as_mut() {
        store.expire(now);
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_clear(store: *mut MrmHistoryStore) {
    if let Some(store) = store.as_mut() {
        store.clear();
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_shrink(store: *mut MrmHistoryStore) {
    if let Some(store) = store.as_mut() {
        store.shrink();
    }
}

/// Replaces the contents with a decoded file. 0 = done; 1 = corrupt, 2 =
/// written by a newer version (the store is then left as it was).
#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_decode(
    store: *mut MrmHistoryStore,
    bytes: *const u8,
    len: usize,
) -> i32 {
    let (Some(store), false) = (store.as_mut(), bytes.is_null()) else {
        return history_store::DECODE_CORRUPT;
    };
    match MrmHistoryStore::decode(std::slice::from_raw_parts(bytes, len)) {
        Ok(decoded) => {
            *store = decoded;
            history_store::DECODED
        }
        Err(history_store::DecodeError::NewerVersion(_)) => history_store::DECODE_NEWER_VERSION,
        Err(history_store::DecodeError::Corrupt) => history_store::DECODE_CORRUPT,
    }
}

/// The file's bytes. Free with `mrm_rs_free_bytes`.
#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_encode(store: *const MrmHistoryStore) -> MrmByteBuffer {
    csv::into_ffi_bytes(store.as_ref().map(MrmHistoryStore::encode).unwrap_or_default())
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_summary(
    store: *const MrmHistoryStore,
    since: f64,
    out: *mut MrmHistorySummary,
) {
    if let (Some(store), Some(out)) = (store.as_ref(), out.as_mut()) {
        *out = store.summary(since);
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_bins(
    store: *const MrmHistoryStore,
    since: f64,
    slot_secs: f64,
) -> MrmHistoryBinList {
    history::into_ffi_bins(store.as_ref().map_or_else(Vec::new, |s| s.bins(since, slot_secs)))
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_history_store_swap_since(
    store: *const MrmHistoryStore,
    since: f64,
    out: *mut u64,
) -> bool {
    match store.as_ref().and_then(|s| s.swap_since(since)) {
        Some(bytes) if !out.is_null() => {
            *out = bytes;
            true
        }
        _ => false,
    }
}

// ─── Compact Insights Time-Series Store FFI ──────────────────────────────────

#[no_mangle]
pub extern "C" fn mrm_rs_insights_new() -> *mut MrmInsightsStore {
    Box::into_raw(Box::new(MrmInsightsStore::new()))
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_free(store: *mut MrmInsightsStore) {
    if !store.is_null() {
        drop(Box::from_raw(store));
    }
}

/// Everything the store holds, for the copy of the app that takes over. Free
/// with `mrm_rs_free_bytes`.
#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_encode(store: *const MrmInsightsStore) -> MrmByteBuffer {
    csv::into_ffi_bytes(store.as_ref().map(MrmInsightsStore::encode_state).unwrap_or_default())
}

/// Replaces the store's contents with what `mrm_rs_insights_encode` wrote.
/// `false`, leaving the store as it was, for anything else.
#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_restore(
    store: *mut MrmInsightsStore,
    bytes: *const u8,
    len: usize,
) -> bool {
    let Some(store) = store.as_mut() else { return false };
    if bytes.is_null() {
        return false;
    }
    match MrmInsightsStore::decode_state(std::slice::from_raw_parts(bytes, len)) {
        Some(saved) => {
            *store = saved;
            true
        }
        None => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_shrink(store: *mut MrmInsightsStore) {
    if !store.is_null() {
        (*store).shrink();
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_forget(
    store: *mut MrmInsightsStore,
    pids: *const i32,
    count: usize,
) {
    if store.is_null() || pids.is_null() || count == 0 {
        return;
    }
    (*store).forget(std::slice::from_raw_parts(pids, count));
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_record_cpu(
    store: *mut MrmInsightsStore,
    now_ref_secs: f64,
    pids: *const i32,
    cpu_nanos: *const u64,
    count: usize,
) {
    if store.is_null() || pids.is_null() || cpu_nanos.is_null() || count == 0 {
        return;
    }
    (*store).record_cpu(
        now_ref_secs,
        std::slice::from_raw_parts(pids, count),
        std::slice::from_raw_parts(cpu_nanos, count),
    );
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_record_footprints(
    store: *mut MrmInsightsStore,
    now_ref_secs: f64,
    pids: *const i32,
    footprints: *const u64,
    name_arena: *const u8,
    name_arena_len: usize,
    name_offs: *const u32,
    name_lens: *const u32,
    count: usize,
) {
    if store.is_null() || pids.is_null() || footprints.is_null() || count == 0 {
        return;
    }
    let pid_slice = std::slice::from_raw_parts(pids, count);
    let fp_slice = std::slice::from_raw_parts(footprints, count);
    let arena = if name_arena.is_null() || name_arena_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(name_arena, name_arena_len)
    };
    let offs = std::slice::from_raw_parts(name_offs, count);
    let lens = std::slice::from_raw_parts(name_lens, count);

    let mut names: Vec<&str> = Vec::with_capacity(count);
    for i in 0..count {
        let start = offs[i] as usize;
        let end = start.saturating_add(lens[i] as usize).min(arena.len());
        let s = if start <= end {
            std::str::from_utf8(&arena[start..end]).unwrap_or("")
        } else {
            ""
        };
        names.push(s);
    }
    (*store).record_footprints(now_ref_secs, pid_slice, fp_slice, &names);
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_record_group_footprints(
    store: *mut MrmInsightsStore,
    now_ref_secs: f64,
    key_arena: *const u8,
    key_arena_len: usize,
    key_offs: *const u32,
    key_lens: *const u32,
    footprints: *const u64,
    count: usize,
) {
    if store.is_null() || footprints.is_null() || count == 0 {
        return;
    }
    let fp_slice = std::slice::from_raw_parts(footprints, count);
    let arena = if key_arena.is_null() || key_arena_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(key_arena, key_arena_len)
    };
    let offs = std::slice::from_raw_parts(key_offs, count);
    let lens = std::slice::from_raw_parts(key_lens, count);

    let mut keys: Vec<&str> = Vec::with_capacity(count);
    for i in 0..count {
        let start = offs[i] as usize;
        let end = start.saturating_add(lens[i] as usize).min(arena.len());
        let s = if start <= end {
            std::str::from_utf8(&arena[start..end]).unwrap_or("")
        } else {
            ""
        };
        keys.push(s);
    }
    (*store).record_group_footprints(now_ref_secs, &keys, fp_slice);
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_cpu_window(
    store: *const MrmInsightsStore,
    min_window_secs: f64,
    out_window_secs: *mut f64,
) -> bool {
    if store.is_null() {
        return false;
    }
    match (*store).cpu_window(min_window_secs) {
        Some(w) => {
            if !out_window_secs.is_null() {
                *out_window_secs = w;
            }
            true
        }
        None => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_avg_cpu_for_pids(
    store: *const MrmInsightsStore,
    pids: *const i32,
    count: usize,
    min_window_secs: f64,
    out_avg_pct: *mut f64,
) -> bool {
    if store.is_null() || pids.is_null() || count == 0 {
        return false;
    }
    match (*store).avg_cpu_for_pids(std::slice::from_raw_parts(pids, count), min_window_secs) {
        Some(avg) => {
            if !out_avg_pct.is_null() {
                *out_avg_pct = avg;
            }
            true
        }
        None => false,
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn mrm_rs_insights_detect_leaks(
    store: *const MrmInsightsStore,
    min_samples: usize,
    min_span_secs: f64,
    min_growth_bytes: u64,
    min_ratio: f64,
    monotonic_fraction: f64,
    peak_ratio: f64,
) -> MrmLeakList {
    if store.is_null() {
        return MrmLeakList {
            records: std::ptr::null(),
            count: 0,
            strings: std::ptr::null(),
            strings_len: 0,
            _opaque: std::ptr::null_mut(),
        };
    }
    (*store).detect_all_leaks(
        min_samples,
        min_span_secs,
        min_growth_bytes,
        min_ratio,
        monotonic_fraction,
        peak_ratio,
    )
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_leak_list(list: MrmLeakList) {
    insights::free_leak_list(list);
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_get_pid_history(
    store: *const MrmInsightsStore,
    pid: i32,
) -> MrmFootprintPointList {
    if store.is_null() {
        return MrmFootprintPointList {
            points: std::ptr::null(),
            count: 0,
            _opaque: std::ptr::null_mut(),
        };
    }
    (*store).pid_history_points(pid)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_insights_get_group_history(
    store: *const MrmInsightsStore,
    key: *const u8,
    key_len: usize,
) -> MrmFootprintPointList {
    if store.is_null() || key.is_null() || key_len == 0 {
        return MrmFootprintPointList {
            points: std::ptr::null(),
            count: 0,
            _opaque: std::ptr::null_mut(),
        };
    }
    let slice = std::slice::from_raw_parts(key, key_len);
    let key_str = std::str::from_utf8(slice).unwrap_or("");
    (*store).group_history_points(key_str)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_footprint_points(list: MrmFootprintPointList) {
    insights::free_footprint_points(list);
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn mrm_rs_detect_leak(
    times: *const f64,
    bytes: *const u64,
    count: usize,
    min_samples: usize,
    min_span_secs: f64,
    min_growth_bytes: u64,
    min_ratio: f64,
    monotonic_fraction: f64,
    peak_ratio: f64,
) -> bool {
    if times.is_null() || bytes.is_null() || count == 0 {
        return false;
    }
    let t_slice = std::slice::from_raw_parts(times, count);
    let b_slice = std::slice::from_raw_parts(bytes, count);
    insights::detect_leak(
        t_slice,
        b_slice,
        min_samples,
        min_span_secs,
        min_growth_bytes,
        min_ratio,
        monotonic_fraction,
        peak_ratio,
    )
}

// ─── CSV Exporter FFI ────────────────────────────────────────────────────────

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_export_csv(
    rows: *const MrmCsvProcessInput,
    count: usize,
    header_line: *const u8,
    header_line_len: usize,
    include_bom: bool,
) -> MrmByteBuffer {
    let row_slice = if rows.is_null() || count == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(rows, count)
    };
    let header_slice = if header_line.is_null() || header_line_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(header_line, header_line_len)
    };
    csv::export_csv(row_slice, header_slice, include_bom)
}

#[no_mangle]
pub unsafe extern "C" fn mrm_rs_free_bytes(buf: MrmByteBuffer) {
    csv::free_bytes(buf);
}

// ─── Unit Tests ──────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn system_snapshot_reads_live_kernel_metrics() {
        let snap = system::capture_system_snapshot().expect("host_statistics64 should succeed");
        assert!(snap.total_physical_memory > 0);
        assert!(snap.page_size >= 4096);
        assert!(snap.wired_bytes > 0);
    }

    #[test]
    fn gpu_memory_is_consistent_or_absent() {
        let gpu = system::gpu_memory();
        if gpu.available == 0 {
            assert_eq!((gpu.in_use_bytes, gpu.allocated_bytes), (0, 0));
        } else {
            assert!(gpu.in_use_bytes <= system::cached_total_memory());
        }
        assert!((-1..=100).contains(&gpu.utilization));
    }

    #[test]
    fn mach_ticks_overflow_and_zero() {
        assert_eq!(system::mach_ticks_to_nanos(0), 0);
        let (numer, denom) = system::cached_timebase();
        assert_eq!(
            system::mach_ticks_to_nanos(3_000_000),
            3_000_000 * numer as u64 / denom as u64
        );
        let large = 1u64 << 58;
        let expected = (large as f64) * (numer as f64) / (denom as f64);
        let got = system::mach_ticks_to_nanos(large) as f64;
        assert!((got - expected).abs() / expected < 1e-9);
        if numer > denom {
            assert_eq!(system::mach_ticks_to_nanos(u64::MAX), u64::MAX);
        }
    }

    #[test]
    fn path_and_bundle_parsing() {
        assert_eq!(
            process::last_path_component("/Applications/Safari.app/Contents/MacOS/Safari"),
            "Safari"
        );
        assert_eq!(
            process::extract_app_bundle(
                "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
            ),
            Some(("/Applications/Google Chrome.app", "Google Chrome"))
        );
        assert_eq!(process::extract_app_bundle("/usr/bin/zsh"), None);
    }

    #[test]
    fn process_walk_and_cache_work_end_to_end() {
        process::clear_process_cache();
        let mut tracker = MrmCpuTracker::new();
        let batch1 = process::collect_all_processes(Some(&mut tracker));
        assert!(batch1.count > 0);
        unsafe { process::free_process_batch(batch1) };

        let batch2 = process::collect_all_processes(Some(&mut tracker));
        assert!(batch2.count > 0);
        unsafe { process::free_process_batch(batch2) };

        tracker.shrink();
        process::shrink_caches();

        let own = unsafe { shim::mrm_shim_getpid() };
        let single = process::collect_single_process(own);
        assert_eq!(single.count, 1);
        unsafe {
            let rec = &*single.records;
            assert_eq!(rec.pid, own);
            assert_eq!(rec.is_restricted, 0);
            assert_eq!(rec.ppid, std::os::unix::process::parent_id() as i32);
            process::free_process_batch(single);
        }
    }

    #[test]
    fn username_lookup_matches_root_and_unknown() {
        assert_eq!(process::lookup_username_arc(0).as_ref(), "root");
        assert_eq!(
            process::lookup_username_arc(3_999_999_999).as_ref(),
            "3999999999"
        );
    }

    #[test]
    fn history_summary_and_bins() {
        let gib = 1024 * 1024 * 1024u64;
        let samples = vec![
            MrmHistorySample {
                time_ref_secs: 600_000_000.0,
                used_bytes: 4 * gib,
                swap_bytes: 1 * gib,
                pressure: 1,
                cpu_load: 0.5,
            },
            MrmHistorySample {
                time_ref_secs: 600_000_060.0,
                used_bytes: 6 * gib,
                swap_bytes: 3 * gib,
                pressure: 2,
                cpu_load: -1.0,
            },
            MrmHistorySample {
                time_ref_secs: 600_000_600.0,
                used_bytes: 8 * gib,
                swap_bytes: 0,
                pressure: 1,
                cpu_load: 0.1,
            },
        ];
        let sum = history::compute_history_summary(&samples);
        assert_eq!(sum.verdict, 0); // < 30 min
        assert_eq!(sum.peak_used, 8 * gib);
        assert_eq!(sum.peak_swap, 3 * gib);
        assert_eq!(sum.has_cpu, 1);

        let bins = history::compute_history_bins(&samples, 600.0);
        assert_eq!(bins.len(), 2);
        assert_eq!(bins[0].used_bytes, 5 * gib);
        assert_eq!(bins[0].swap_bytes, 3 * gib);
        assert_eq!(bins[0].pressure, 2);
        assert_eq!(bins[1].used_bytes, 8 * gib);
    }

    #[test]
    fn insights_state_survives_a_handover() {
        let mib = 1024 * 1024u64;
        let mut store = MrmInsightsStore::new();
        // More samples than a ring keeps, so it has wrapped around.
        for minute in 0..100u64 {
            let now = 1_000.0 + minute as f64 * 60.0;
            let (grown, app) = ((500 + minute * 10) * mib, (700 + minute) * mib);
            store.record_footprints(now, &[7, 8], &[grown, 90 * mib], &["Leaky", "Ứng dụng"]);
            store.record_group_footprints(now, &["/Applications/A.app"], &[app]);
        }
        store.record_cpu(7_000.0, &[8, 7], &[0, 0]);
        store.record_cpu(7_100.0, &[7, 8], &[50_000_000_000, 1_000_000_000]);

        let bytes = store.encode_state();
        let mut copy = MrmInsightsStore::decode_state(&bytes).expect("reads its own state");
        let points = |s: &MrmInsightsStore| unsafe {
            let list = s.pid_history_points(7);
            let all: Vec<(f64, u64)> = std::slice::from_raw_parts(list.points, list.count)
                .iter()
                .map(|p| (p.time_ref_secs, p.bytes))
                .collect();
            insights::free_footprint_points(list);
            all
        };
        assert_eq!(points(&store).len(), 90);
        assert_eq!(points(&store), points(&copy));
        assert_eq!(copy.avg_cpu_for_pids(&[7], 90.0), Some(50.0));
        let leaks = copy.detect_all_leaks(10, 600.0, 300 * mib, 1.5, 0.8, 0.95);
        assert_eq!(leaks.count, 1);
        unsafe { insights::free_leak_list(leaks) };

        // It goes on recording where the old one stopped.
        copy.record_footprints(7_060.0, &[7, 8], &[1_600 * mib, 90 * mib], &["Leaky", "Ứng dụng"]);
        assert_eq!(points(&copy).len(), 90);
        assert_eq!(points(&copy).last(), Some(&(7_060.0, 1_600 * mib)));

        // Cut short anywhere, or with something after it: refused, no crash.
        for cut in 0..bytes.len() {
            assert!(MrmInsightsStore::decode_state(&bytes[..cut]).is_none());
        }
        let mut longer = bytes.clone();
        longer.push(0);
        assert!(MrmInsightsStore::decode_state(&longer).is_none());
        // Damaged counts must not ask for huge buffers either.
        for at in 0..bytes.len().min(400) {
            let mut bad = bytes.clone();
            bad[at] = 0xFF;
            let _ = MrmInsightsStore::decode_state(&bad);
        }
        assert!(MrmInsightsStore::decode_state(&MrmInsightsStore::new().encode_state()).is_some());
    }

    #[test]
    fn short_insight_rings_keep_growing_after_a_handover() {
        let mut store = MrmInsightsStore::new();
        for round in 0..100u64 {
            let now = round as f64 * 60.0;
            store.record_footprints(now, &[1], &[(round + 1) << 20], &["a"]);
            // Handed over after every sample: each ring length is restored.
            store = MrmInsightsStore::decode_state(&store.encode_state()).unwrap();
            let list = store.pid_history_points(1);
            assert_eq!(list.count, (round as usize + 1).min(90));
            unsafe {
                assert_eq!((*list.points.add(list.count - 1)).bytes, (round + 1) << 20);
                insights::free_footprint_points(list);
            }
        }
    }

    #[test]
    fn insights_store_tracks_ring_leaks_and_cpu() {
        let mib = 1024 * 1024u64;
        let mut store = MrmInsightsStore::new();
        for k in 0..12 {
            let t = 1_800_000_000.0 + (k as f64) * 60.0;
            store.record_cpu(t, &[90_001, 90_002], &[0, (k as u64) * 60_000_000_000]);
            store.record_footprints(
                t,
                &[90_001, 90_002],
                &[(400 + k as u64 * 50) * mib, 20 * mib],
                &["Leaky", "spin"],
            );
            store.record_group_footprints(t, &["/Applications/Leaky.app"], &[(400 + k as u64 * 50) * mib]);
        }

        let avg = store.avg_cpu_for_pids(&[90_002], 90.0).expect("window should be ready");
        assert!((avg - 100.0).abs() < 0.1);

        let leaks = store.detect_all_leaks(10, 600.0, 300 * mib, 1.5, 0.8, 0.95);
        assert_eq!(leaks.count, 1);
        unsafe {
            let rec = &*leaks.records;
            assert_eq!(rec.pid, 90_001);
            assert_eq!(rec.current_bytes - rec.start_bytes, 550 * mib);
            insights::free_leak_list(leaks);
        }

        let pts = store.group_history_points("/Applications/Leaky.app");
        assert_eq!(pts.count, 12);
        unsafe { insights::free_footprint_points(pts) };

        store.forget(&[90_001]);
        let leaks_after = store.detect_all_leaks(10, 600.0, 300 * mib, 1.5, 0.8, 0.95);
        assert_eq!(leaks_after.count, 0);
        unsafe { insights::free_leak_list(leaks_after) };

        store.shrink();
    }

    #[test]
    fn csv_export_sorts_defuses_and_prepends_bom() {
        let mib = 1024 * 1024u64;
        let name1 = b"-zsh";
        let name2 = b"big, \"app\"";
        let user = b"tester";
        let rows = [
            MrmCsvProcessInput {
                pid: 1,
                name: name1.as_ptr(),
                name_len: name1.len(),
                app_name: std::ptr::null(),
                app_name_len: 0,
                user: user.as_ptr(),
                user_len: user.len(),
                exe_path: std::ptr::null(),
                exe_path_len: 0,
                physical_footprint: 1 * mib,
                resident_size: 1 * mib,
                compressed_size: 0,
                cpu_percent: 0.0,
                cpu_time_nanos: 0,
            },
            MrmCsvProcessInput {
                pid: 2,
                name: name2.as_ptr(),
                name_len: name2.len(),
                app_name: std::ptr::null(),
                app_name_len: 0,
                user: user.as_ptr(),
                user_len: user.len(),
                exe_path: std::ptr::null(),
                exe_path_len: 0,
                physical_footprint: 2 * mib,
                resident_size: 2 * mib,
                compressed_size: 0,
                cpu_percent: 12.34,
                cpu_time_nanos: 1_500_000_000,
            },
        ];
        let header = b"Name,App,PID,User,Bytes,MB,Res,Comp,CPU,Time,Path";
        let buf = csv::export_csv(&rows, header, true);
        unsafe {
            let bytes = std::slice::from_raw_parts(buf.data, buf.len);
            assert_eq!(&bytes[..3], &[0xEF, 0xBB, 0xBF]);
            let text = std::str::from_utf8(&bytes[3..]).unwrap();
            let lines: Vec<&str> = text.split("\r\n").filter(|l| !l.is_empty()).collect();
            assert_eq!(lines.len(), 3);
            assert!(lines[1].starts_with("\"big, \"\"app\"\"\",,2,tester,2097152,2.0,2.0,0.0,12.3,1.50,"));
            assert!(lines[2].starts_with("'-zsh,,1,tester,"));
            csv::free_bytes(buf);
        }
    }
}
