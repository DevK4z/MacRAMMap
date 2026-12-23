//! Zero-allocation history summary and single-pass streaming chart binning.

use std::ffi::c_void;

#[repr(C)]
#[derive(Copy, Clone, Debug)]
pub struct MrmHistorySample {
    pub time_ref_secs: f64,
    pub used_bytes: u64,
    pub swap_bytes: u64,
    pub pressure: i32,
    pub cpu_load: f64,
}

#[repr(C)]
#[derive(Default, Copy, Clone, Debug)]
pub struct MrmHistorySummary {
    pub coverage: f64,
    pub peak_used: u64,
    pub average_used: u64,
    pub peak_swap: u64,
    pub warning_time: f64,
    pub critical_time: f64,
    pub average_cpu: f64,
    pub peak_cpu: f64,
    pub has_cpu: u8,
    /// 0 = collecting, 1 = enough, 2 = tight, 3 = short
    pub verdict: u8,
    pub _pad: [u8; 6],
}

#[repr(C)]
#[derive(Copy, Clone, Debug)]
pub struct MrmHistoryBin {
    pub start_ref_secs: f64,
    pub end_ref_secs: f64,
    pub used_bytes: u64,
    pub swap_bytes: u64,
    pub cpu_load: f64,
    pub pressure: i32,
    pub segment: i32,
    pub has_cpu: u8,
    pub _pad: [u8; 7],
}

#[repr(C)]
pub struct MrmHistoryBinList {
    pub bins: *const MrmHistoryBin,
    pub count: usize,
    pub _opaque: *mut c_void,
}

pub fn compute_history_summary(samples: &[MrmHistorySample]) -> MrmHistorySummary {
    summarize(samples.iter().copied())
}

/// Same, reading the samples one by one (the 7-day store decodes them on the
/// fly instead of building an array of 10 080).
pub fn summarize(samples: impl Iterator<Item = MrmHistorySample>) -> MrmHistorySummary {
    let mut samples = samples.peekable();
    let mut coverage = 0.0_f64;
    let mut peak_used = 0_u64;
    let mut peak_swap = 0_u64;
    let mut used_sum = 0.0_f64;
    let mut warning = 0.0_f64;
    let mut critical = 0.0_f64;
    let mut cpu_sum = 0.0_f64;
    let mut cpu_weight = 0.0_f64;
    let mut peak_cpu = 0.0_f64;
    let mut has_cpu = false;

    while let Some(s) = samples.next() {
        let next = samples
            .peek()
            .map_or(60.0, |n| n.time_ref_secs - s.time_ref_secs);
        let weight = next.clamp(0.0, 120.0);
        coverage += weight;
        used_sum += (s.used_bytes as f64) * weight;
        if s.used_bytes > peak_used {
            peak_used = s.used_bytes;
        }
        if s.swap_bytes > peak_swap {
            peak_swap = s.swap_bytes;
        }
        match s.pressure {
            2 => warning += weight,  // MemoryPressureLevel.warning
            4 => critical += weight, // MemoryPressureLevel.critical
            _ => {}
        }
        if s.cpu_load >= 0.0 {
            cpu_sum += s.cpu_load * weight;
            cpu_weight += weight;
            if !has_cpu || s.cpu_load > peak_cpu {
                peak_cpu = s.cpu_load;
            }
            has_cpu = true;
        }
    }

    let average_used = if coverage > 0.0 {
        (used_sum / coverage) as u64
    } else {
        0
    };

    let (has_cpu_flag, average_cpu) = if cpu_weight > 0.0 {
        (1u8, cpu_sum / cpu_weight)
    } else {
        (0u8, 0.0)
    };

    let verdict = if coverage < 30.0 * 60.0 {
        0 // collecting
    } else if critical >= 60.0 || warning >= (15.0 * 60.0_f64).max(coverage * 0.05) {
        3 // short
    } else if warning > 0.0 {
        2 // tight
    } else {
        1 // enough
    };

    MrmHistorySummary {
        coverage,
        peak_used,
        average_used,
        peak_swap,
        warning_time: warning,
        critical_time: critical,
        average_cpu,
        peak_cpu: if has_cpu { peak_cpu } else { 0.0 },
        has_cpu: has_cpu_flag,
        verdict,
        _pad: [0; 6],
    }
}

/// Single-pass streaming aggregation into fixed time slots without intermediate vectors.
pub fn compute_history_bins(samples: &[MrmHistorySample], slot: f64) -> Vec<MrmHistoryBin> {
    bin(samples.iter().copied(), slot)
}

pub fn bin(samples: impl Iterator<Item = MrmHistorySample>, slot: f64) -> Vec<MrmHistoryBin> {
    if !(slot > 0.0) {
        return Vec::new();
    }

    let mut out = Vec::with_capacity(176);
    let mut current_key: Option<i64> = None;
    let mut prev_emitted_key: Option<i64> = None;
    let mut segment: i32 = 0;

    let mut count: u128 = 0;
    let mut used_sum: u128 = 0;
    let mut swap_max: u64 = 0;
    let mut cpu_sum: f64 = 0.0;
    let mut cpu_count: u32 = 0;
    let mut pressure_max: i32 = 0;

    let flush = |key: i64,
                 prev_emitted: &mut Option<i64>,
                 seg: &mut i32,
                 cnt: u128,
                 u_sum: u128,
                 s_max: u64,
                 c_sum: f64,
                 c_cnt: u32,
                 p_max: i32,
                 bins: &mut Vec<MrmHistoryBin>| {
        if let Some(prev) = *prev_emitted {
            if key != prev + 1 {
                *seg += 1;
            }
        }
        *prev_emitted = Some(key);
        let start = (key as f64) * slot;
        bins.push(MrmHistoryBin {
            start_ref_secs: start,
            end_ref_secs: start + slot,
            used_bytes: (u_sum / cnt) as u64,
            swap_bytes: s_max,
            cpu_load: if c_cnt > 0 { c_sum / (c_cnt as f64) } else { 0.0 },
            pressure: p_max,
            segment: *seg,
            has_cpu: u8::from(c_cnt > 0),
            _pad: [0; 7],
        });
    };

    for s in samples {
        let key = (s.time_ref_secs / slot).floor() as i64;
        if let Some(cur) = current_key {
            if key != cur {
                flush(
                    cur,
                    &mut prev_emitted_key,
                    &mut segment,
                    count,
                    used_sum,
                    swap_max,
                    cpu_sum,
                    cpu_count,
                    pressure_max,
                    &mut out,
                );
                current_key = Some(key);
                count = 0;
                used_sum = 0;
                swap_max = 0;
                cpu_sum = 0.0;
                cpu_count = 0;
                pressure_max = 0;
            }
        } else {
            current_key = Some(key);
        }

        count += 1;
        used_sum += s.used_bytes as u128;
        if s.swap_bytes > swap_max {
            swap_max = s.swap_bytes;
        }
        if s.cpu_load >= 0.0 {
            cpu_sum += s.cpu_load;
            cpu_count += 1;
        }
        // Pressure enum raw values: 0 (unknown), 1 (normal), 2 (warning), 4 (critical)
        let normalized_p = match s.pressure {
            0 | 1 | 2 | 4 => s.pressure,
            _ => 0,
        };
        if normalized_p > pressure_max {
            pressure_max = normalized_p;
        }
    }

    if let Some(cur) = current_key {
        if count > 0 {
            flush(
                cur,
                &mut prev_emitted_key,
                &mut segment,
                count,
                used_sum,
                swap_max,
                cpu_sum,
                cpu_count,
                pressure_max,
                &mut out,
            );
        }
    }

    out
}

pub fn into_ffi_bins(bins: Vec<MrmHistoryBin>) -> MrmHistoryBinList {
    let boxed = Box::new(bins);
    let ptr = boxed.as_ptr();
    let count = boxed.len();
    let opaque = Box::into_raw(boxed) as *mut c_void;
    MrmHistoryBinList {
        bins: ptr,
        count,
        _opaque: opaque,
    }
}

pub unsafe fn free_history_bins(list: MrmHistoryBinList) {
    if !list._opaque.is_null() {
        drop(Box::from_raw(list._opaque as *mut Vec<MrmHistoryBin>));
    }
}
