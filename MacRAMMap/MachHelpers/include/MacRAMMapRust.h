//
//  MacRAMMapRust.h
//  MacRAMMap
//
//  C ABI surface exported by the Rust core static library (libmacrammap_core.a).
//

#ifndef MacRAMMapRust_h
#define MacRAMMapRust_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ─── System Telemetry ────────────────────────────────────────────────────────

typedef struct {
    uint64_t total_physical_memory;
    uint64_t page_size;

    uint64_t wired_bytes;
    uint64_t active_bytes;
    uint64_t inactive_bytes;
    uint64_t free_bytes;
    uint64_t compressor_bytes;
    uint64_t speculative_bytes;
    uint64_t purgeable_bytes;
    uint64_t external_bytes;
    uint64_t internal_bytes;
    uint64_t throttled_bytes;

    uint64_t total_uncompressed_in_compressor;
    double   compression_ratio;

    uint64_t swap_total;
    uint64_t swap_used;
    uint64_t swap_free;

    uint64_t pageins;
    uint64_t pageouts;
    uint64_t compressions;
    uint64_t decompressions;
    uint64_t swapins;
    uint64_t swapouts;
    uint64_t zero_fills;
    uint64_t faults;
    uint64_t cow_faults;

    int32_t  pressure_level;

    uint32_t cpu_user;
    uint32_t cpu_system;
    uint32_t cpu_idle;
    uint32_t cpu_nice;
} MrmSystemSnapshot;

typedef struct {
    uint32_t user;
    uint32_t system;
    uint32_t idle;
    uint32_t nice;
} MrmCpuTicks;

/// Capture complete system VM stats, swap, pressure, and CPU ticks in one call.
/// Returns 0 (KERN_SUCCESS) on success, or the failing kern_return_t.
int32_t mrm_rs_capture_system_snapshot(MrmSystemSnapshot *out_snapshot);

/// Read cumulative CPU ticks across all cores. Returns 0 on success.
int32_t mrm_rs_get_cpu_ticks(MrmCpuTicks *out_ticks);

/// Convert Mach absolute-time ticks to nanoseconds using 128-bit arithmetic.
uint64_t mrm_rs_mach_ticks_to_nanos(uint64_t ticks);

// ─── Process Telemetry (Arena-Packed, Cached, Parallel) ──────────────────────

/// A single process entry whose strings are stored as (offset, len) slices
/// inside the owning MrmProcessBatch's contiguous UTF-8 string arena.
/// Optional strings have len == 0 and offset == UINT32_MAX when absent.
typedef struct {
    int32_t  pid;
    uint32_t name_off;
    uint32_t name_len;
    uint32_t user_off;
    uint32_t user_len;
    uint32_t bundle_path_off;
    uint32_t bundle_path_len;
    uint32_t app_name_off;
    uint32_t app_name_len;
    uint32_t exe_path_off;
    uint32_t exe_path_len;

    uint64_t physical_footprint;
    uint64_t resident_size;
    uint64_t compressed_size;
    uint64_t wired_size;
    uint64_t private_size;
    uint64_t shared_size;
    uint64_t purgeable_size;
    uint64_t cpu_time_nanos;
    double   cpu_percent;

    uint8_t  is_restricted;
    uint8_t  _pad[7];
} MrmProcessRecord;

typedef struct {
    const MrmProcessRecord *records;
    size_t                  count;
    const uint8_t          *strings;
    size_t                  strings_len;
    size_t                  unreadable_count;
    void                   *_opaque;
} MrmProcessBatch;

typedef struct MrmCpuTracker MrmCpuTracker;

/// Create a stateful per-process CPU% tracker (free with mrm_rs_cpu_tracker_free).
MrmCpuTracker *mrm_rs_cpu_tracker_new(void);
void mrm_rs_cpu_tracker_free(MrmCpuTracker *tracker);
void mrm_rs_cpu_tracker_shrink(MrmCpuTracker *tracker);

/// Collect all readable processes using generation-validated metadata caching
/// and arena-packed interned strings. If `tracker` is non-NULL, populates
/// `cpu_percent` using CLOCK_UPTIME_RAW deltas.
/// Free the returned batch with `mrm_rs_free_process_batch`.
MrmProcessBatch mrm_rs_collect_all_processes(MrmCpuTracker *tracker);

/// Collect a single process by PID. Returns count == 1 on success, 0 if unreadable.
/// Free the returned batch with `mrm_rs_free_process_batch`.
MrmProcessBatch mrm_rs_collect_single_process(int32_t pid);

/// Release memory owned by a batch returned from mrm_rs_collect_*.
void mrm_rs_free_process_batch(MrmProcessBatch batch);

/// Clear cached process metadata (primarily for testing/benchmarking).
void mrm_rs_clear_process_cache(void);

/// Shrink spare capacity in Rust process and UID caches.
void mrm_rs_shrink_caches(void);

/// Look up a username for `uid` using the persistent Rust UID cache.
/// Writes UTF-8 bytes into `out_buf` (no NUL terminator) and returns length.
size_t mrm_rs_lookup_username(uint32_t uid, uint8_t *out_buf, size_t out_cap);

// ─── History Analytics ───────────────────────────────────────────────────────

typedef struct {
    double   time_ref_secs;
    uint64_t used_bytes;
    uint64_t swap_bytes;
    int32_t  pressure;
    double   cpu_load;
} MrmHistorySample;

typedef struct {
    double   coverage;
    uint64_t peak_used;
    uint64_t average_used;
    uint64_t peak_swap;
    double   warning_time;
    double   critical_time;
    double   average_cpu;
    double   peak_cpu;
    uint8_t  has_cpu;
    /// 0 = collecting, 1 = enough, 2 = tight, 3 = short
    uint8_t  verdict;
    uint8_t  _pad[6];
} MrmHistorySummary;

typedef struct {
    double   start_ref_secs;
    double   end_ref_secs;
    uint64_t used_bytes;
    uint64_t swap_bytes;
    double   cpu_load;
    int32_t  pressure;
    int32_t  segment;
    uint8_t  has_cpu;
    uint8_t  _pad[7];
} MrmHistoryBin;

typedef struct {
    const MrmHistoryBin *bins;
    size_t               count;
    void                *_opaque;
} MrmHistoryBinList;

void mrm_rs_history_summary(const MrmHistorySample *samples,
                            size_t count,
                            MrmHistorySummary *out_summary);

MrmHistoryBinList mrm_rs_history_bins(const MrmHistorySample *samples,
                                      size_t count,
                                      double slot_secs);

void mrm_rs_free_history_bins(MrmHistoryBinList list);

// ─── Compact Insights Time-Series Store ──────────────────────────────────────

typedef struct MrmInsightsStore MrmInsightsStore;

typedef struct {
    double   time_ref_secs;
    uint64_t bytes;
} MrmFootprintPoint;

typedef struct {
    const MrmFootprintPoint *points;
    size_t                   count;
    void                    *_opaque;
} MrmFootprintPointList;

typedef struct {
    int32_t  pid;
    uint32_t name_off;
    uint32_t name_len;
    uint32_t _pad;
    uint64_t start_bytes;
    uint64_t current_bytes;
    double   duration_secs;
} MrmLeakRecord;

typedef struct {
    const MrmLeakRecord *records;
    size_t               count;
    const uint8_t       *strings;
    size_t               strings_len;
    void                *_opaque;
} MrmLeakList;

MrmInsightsStore *mrm_rs_insights_new(void);
void mrm_rs_insights_free(MrmInsightsStore *store);
void mrm_rs_insights_shrink(MrmInsightsStore *store);
void mrm_rs_insights_forget(MrmInsightsStore *store, const int32_t *pids, size_t count);

void mrm_rs_insights_record_cpu(MrmInsightsStore *store,
                                double            now_ref_secs,
                                const int32_t    *pids,
                                const uint64_t   *cpu_nanos,
                                size_t            count);

void mrm_rs_insights_record_footprints(MrmInsightsStore *store,
                                       double            now_ref_secs,
                                       const int32_t    *pids,
                                       const uint64_t   *footprints,
                                       const uint8_t    *name_arena,
                                       size_t            name_arena_len,
                                       const uint32_t   *name_offs,
                                       const uint32_t   *name_lens,
                                       size_t            count);

void mrm_rs_insights_record_group_footprints(MrmInsightsStore *store,
                                             double            now_ref_secs,
                                             const uint8_t    *key_arena,
                                             size_t            key_arena_len,
                                             const uint32_t   *key_offs,
                                             const uint32_t   *key_lens,
                                             const uint64_t   *footprints,
                                             size_t            count);

bool mrm_rs_insights_cpu_window(const MrmInsightsStore *store,
                                double                  min_window_secs,
                                double                 *out_window_secs);

bool mrm_rs_insights_avg_cpu_for_pids(const MrmInsightsStore *store,
                                      const int32_t          *pids,
                                      size_t                  count,
                                      double                  min_window_secs,
                                      double                 *out_avg_pct);

MrmLeakList mrm_rs_insights_detect_leaks(const MrmInsightsStore *store,
                                         size_t                  min_samples,
                                         double                  min_span_secs,
                                         uint64_t                min_growth_bytes,
                                         double                  min_ratio,
                                         double                  monotonic_fraction,
                                         double                  peak_ratio);

void mrm_rs_free_leak_list(MrmLeakList list);

MrmFootprintPointList mrm_rs_insights_get_pid_history(const MrmInsightsStore *store,
                                                      int32_t                 pid);

MrmFootprintPointList mrm_rs_insights_get_group_history(const MrmInsightsStore *store,
                                                        const uint8_t          *key,
                                                        size_t                  key_len);

void mrm_rs_free_footprint_points(MrmFootprintPointList list);

// ─── Leak Detection Kernel ───────────────────────────────────────────────────

/// Returns true if the time/bytes series satisfies leak criteria
/// (min samples, min span, min absolute growth, min ratio, monotonic fraction,
/// and current value near peak).
bool mrm_rs_detect_leak(const double   *times,
                        const uint64_t *bytes,
                        size_t          count,
                        size_t          min_samples,
                        double          min_span_secs,
                        uint64_t        min_growth_bytes,
                        double          min_ratio,
                        double          monotonic_fraction,
                        double          peak_ratio);

// ─── Fast RFC 4180 CSV Exporter ──────────────────────────────────────────────

typedef struct {
    int32_t     pid;
    const char *name;
    size_t      name_len;
    const char *app_name;
    size_t      app_name_len;
    const char *user;
    size_t      user_len;
    const char *exe_path;
    size_t      exe_path_len;
    uint64_t    physical_footprint;
    uint64_t    resident_size;
    uint64_t    compressed_size;
    double      cpu_percent;
    uint64_t    cpu_time_nanos;
} MrmCsvProcessInput;

typedef struct {
    const uint8_t *data;
    size_t         len;
    void          *_opaque;
} MrmByteBuffer;

/// Format processes sorted descending by physical_footprint into an RFC 4180
/// UTF-8 CSV buffer (optionally prefixed with UTF-8 BOM).
/// Free with `mrm_rs_free_bytes`.
MrmByteBuffer mrm_rs_export_csv(const MrmCsvProcessInput *rows,
                                size_t                    count,
                                const uint8_t            *header_line,
                                size_t                    header_line_len,
                                bool                      include_bom);

void mrm_rs_free_bytes(MrmByteBuffer buf);

#ifdef __cplusplus
}
#endif

#endif /* MacRAMMapRust_h */
