use std::time::Instant;

use macrammap_core::history::{compute_history_bins, compute_history_summary, MrmHistorySample};
use macrammap_core::process::{
    clear_process_cache, collect_all_processes_with_threads, free_process_batch, MrmCpuTracker,
};
use macrammap_core::system::capture_system_snapshot;

fn main() {
    // 1. System snapshot
    let iters = 1000;
    let t0 = Instant::now();
    for _ in 0..iters {
        let _ = std::hint::black_box(capture_system_snapshot());
    }
    let dt = t0.elapsed();
    println!(
        "system_snapshot: {:.2} µs/call ({iters} calls)",
        dt.as_secs_f64() * 1e6 / iters as f64
    );

    // 2. Process walk: cold vs warm across thread counts
    for threads in [1usize, 2, 4, 6] {
        // Cold (clear cache every iteration)
        let cold_iters = 20;
        let mut cold_total = std::time::Duration::ZERO;
        let mut last_count = 0usize;
        let mut last_arena = 0usize;
        for _ in 0..cold_iters {
            clear_process_cache();
            let s = Instant::now();
            let batch = collect_all_processes_with_threads(threads, None);
            cold_total += s.elapsed();
            last_count = batch.count;
            last_arena = batch.strings_len;
            unsafe { free_process_batch(batch) };
        }

        // Warm (cache populated, steady-state polling)
        let warm_iters = 100;
        let mut tracker = MrmCpuTracker::new();
        let warm_b0 = collect_all_processes_with_threads(threads, Some(&mut tracker));
        unsafe { free_process_batch(warm_b0) };

        let s = Instant::now();
        for _ in 0..warm_iters {
            let batch = collect_all_processes_with_threads(threads, Some(&mut tracker));
            unsafe { free_process_batch(batch) };
        }
        let warm_total = s.elapsed();

        println!(
            "process_walk(threads={threads}): procs={last_count}, arena={last_arena}B | cold={:.3} ms | warm={:.3} ms",
            cold_total.as_secs_f64() * 1e3 / cold_iters as f64,
            warm_total.as_secs_f64() * 1e3 / warm_iters as f64,
        );
    }

    // 3. History summary + bins (24h = 1,440 samples)
    let gib = 1024 * 1024 * 1024u64;
    let samples: Vec<MrmHistorySample> = (0..1440)
        .map(|i| MrmHistorySample {
            time_ref_secs: 600_000_000.0 + (i as f64) * 60.0,
            used_bytes: 8 * gib + ((i as u64 % 30) * 64 * 1024 * 1024),
            swap_bytes: (i as u64 % 10) * 128 * 1024 * 1024,
            pressure: if i % 100 == 0 { 2 } else { 1 },
            cpu_load: (i % 80) as f64 / 100.0,
        })
        .collect();

    let h_iters = 5000;
    let s = Instant::now();
    for _ in 0..h_iters {
        let _ = std::hint::black_box(compute_history_summary(&samples));
        let _ = std::hint::black_box(compute_history_bins(&samples, 600.0));
    }
    let h_dt = s.elapsed();
    println!(
        "history(1440 samples summary+bins): {:.2} µs/call",
        h_dt.as_secs_f64() * 1e6 / h_iters as f64
    );
}
