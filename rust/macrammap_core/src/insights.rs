//! Zero-allocation monotonic memory-leak detection kernel.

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
