//! Native Rust performance core for MacRAMMap.
//! Exports a clean C ABI declared in `MacRAMMap/MachHelpers/include/MacRAMMapRust.h`.

pub mod csv;
pub mod history;
pub mod insights;
pub mod process;
mod shim;
pub mod system;

use crate::csv::{MrmByteBuffer, MrmCsvProcessInput};
use crate::history::{MrmHistoryBinList, MrmHistorySample, MrmHistorySummary};
use crate::process::{MrmCpuTracker, MrmProcessBatch};
use crate::system::{MrmCpuTicks, MrmSystemSnapshot};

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

// ─── Leak Detection FFI ──────────────────────────────────────────────────────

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

        let own = unsafe { shim::mrm_shim_getpid() };
        let single = process::collect_single_process(own);
        assert_eq!(single.count, 1);
        unsafe {
            let rec = &*single.records;
            assert_eq!(rec.pid, own);
            assert_eq!(rec.is_restricted, 0);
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
    fn leak_detection_matches_thresholds() {
        let mib = 1024 * 1024u64;
        let times: Vec<f64> = (0..12).map(|i| (i as f64) * 60.0).collect();
        let bytes: Vec<u64> = (0..12).map(|i| (400 + i * 50) * mib).collect();
        assert!(insights::detect_leak(
            &times,
            &bytes,
            10,
            600.0,
            300 * mib,
            1.5,
            0.8,
            0.95
        ));
        assert!(!insights::detect_leak(
            &times[..5],
            &bytes[..5],
            10,
            600.0,
            300 * mib,
            1.5,
            0.8,
            0.95
        ));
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
