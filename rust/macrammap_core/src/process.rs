//! High-speed process collector with:
//! - Generation-validated `(pid, start_time, uid, comm, name)` metadata cache
//!   (skips `proc_pidpath` and all string/path parsing on cache hits).
//! - Persistent `uid -> username` cache backed by `getpwuid_r`.
//! - Scoped multi-threaded kernel collection with read-locked cache fast path.
//! - Intra-batch string deduplication into a single flat UTF-8 arena.
//! - Stateful per-process CPU% delta tracker using `CLOCK_UPTIME_RAW`.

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

type FastMap<K, V> = HashMap<K, V, FastBuildHasher>;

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

struct OwnedBatch {
    records: Vec<MrmProcessRecord>,
    strings: Vec<u8>,
}

/// Stateful per-process CPU% tracker matching `TelemetryCollectorActor.withCPUPercent`.
pub struct MrmCpuTracker {
    last_cpu_by_pid: FastMap<i32, u64>,
    last_percent_by_pid: FastMap<i32, f64>,
    next_cpu_by_pid: FastMap<i32, u64>,
    next_percent_by_pid: FastMap<i32, f64>,
    last_sample_ns: u64,
}

impl MrmCpuTracker {
    pub fn new() -> Self {
        Self {
            last_cpu_by_pid: FastMap::with_capacity_and_hasher(512, FastBuildHasher),
            last_percent_by_pid: FastMap::with_capacity_and_hasher(512, FastBuildHasher),
            next_cpu_by_pid: FastMap::with_capacity_and_hasher(512, FastBuildHasher),
            next_percent_by_pid: FastMap::with_capacity_and_hasher(512, FastBuildHasher),
            last_sample_ns: 0,
        }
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
            self.next_cpu_by_pid.clear();
            self.next_percent_by_pid.clear();
            if self.next_cpu_by_pid.capacity() < records.len() {
                self.next_cpu_by_pid.reserve(records.len() - self.next_cpu_by_pid.capacity());
                self.next_percent_by_pid
                    .reserve(records.len() - self.next_percent_by_pid.capacity());
            }
        }

        for rec in records.iter_mut() {
            let pid = rec.pid;
            let cpu = rec.cpu_time_nanos;
            let percent = if measure {
                match self.last_cpu_by_pid.get(&pid) {
                    Some(&before) if cpu >= before => (cpu - before) as f64 / elapsed * 100.0,
                    _ => 0.0,
                }
            } else {
                self.last_percent_by_pid.get(&pid).copied().unwrap_or(0.0)
            };
            rec.cpu_percent = percent;
            if update_state {
                self.next_cpu_by_pid.insert(pid, cpu);
                self.next_percent_by_pid.insert(pid, percent);
            }
        }

        if update_state {
            std::mem::swap(&mut self.last_cpu_by_pid, &mut self.next_cpu_by_pid);
            std::mem::swap(&mut self.last_percent_by_pid, &mut self.next_percent_by_pid);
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

#[derive(Clone)]
struct CachedProcMeta {
    fingerprint: ProcFingerprint,
    name: Arc<str>,
    user: Arc<str>,
    bundle_path: Option<Arc<str>>,
    app_name: Option<Arc<str>>,
    exe_path: Option<Arc<str>>,
}

struct CollectedProc {
    pid: i32,
    meta: Arc<CachedProcMeta>,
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
static PROC_META_CACHE: OnceLock<RwLock<FastMap<i32, Arc<CachedProcMeta>>>> = OnceLock::new();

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
    UID_CACHE.get_or_init(|| RwLock::new(FastMap::with_capacity_and_hasher(16, FastBuildHasher)))
}

#[inline]
fn proc_meta_cache() -> &'static RwLock<FastMap<i32, Arc<CachedProcMeta>>> {
    PROC_META_CACHE
        .get_or_init(|| RwLock::new(FastMap::with_capacity_and_hasher(512, FastBuildHasher)))
}

pub fn clear_process_cache() {
    if let Ok(mut guard) = proc_meta_cache().write() {
        guard.clear();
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

fn build_proc_meta(
    pid: i32,
    bsd: &MrmShimBsdInfo,
    fingerprint: ProcFingerprint,
    path_buf: &mut [u8; 4096],
) -> Arc<CachedProcMeta> {
    let path_len = unsafe { mrm_shim_proc_pidpath(pid, path_buf.as_mut_ptr(), path_buf.len() as u32) };
    let exe_str = if path_len > 0 {
        let slice = &path_buf[..(path_len as usize).min(path_buf.len())];
        Some(String::from_utf8_lossy(slice))
    } else {
        None
    };

    let (name, bundle_path, app_name, exe_path) = if let Some(ref exe) = exe_str {
        let exe_ref = exe.as_ref();
        let last = last_path_component(exe_ref);
        let proc_name: Arc<str> = if !last.is_empty() {
            Arc::from(last)
        } else {
            extract_bsd_name(pid, bsd)
        };
        let (bp, an) = match extract_app_bundle(exe_ref) {
            Some((b, a)) => (Some(Arc::from(b)), Some(Arc::from(a))),
            None => (None, None),
        };
        (proc_name, bp, an, Some(Arc::from(exe_ref)))
    } else {
        (extract_bsd_name(pid, bsd), None, None, None)
    };

    let user = lookup_username_arc(bsd.uid);
    Arc::new(CachedProcMeta {
        fingerprint,
        name,
        user,
        bundle_path,
        app_name,
        exe_path,
    })
}

fn extract_bsd_name(pid: i32, bsd: &MrmShimBsdInfo) -> Arc<str> {
    let nlen = (bsd.name_len as usize).min(bsd.name.len());
    if nlen > 0 {
        return Arc::from(String::from_utf8_lossy(&bsd.name[..nlen]).as_ref());
    }
    let clen = (bsd.comm_len as usize).min(bsd.comm.len());
    if clen > 0 {
        return Arc::from(String::from_utf8_lossy(&bsd.comm[..clen]).as_ref());
    }
    Arc::from(format!("PID {pid}").as_str())
}

#[inline]
fn collect_one_pid(
    pid: i32,
    own: i32,
    can_other: bool,
    cache: &FastMap<i32, Arc<CachedProcMeta>>,
    new_entries: &mut Vec<(i32, Arc<CachedProcMeta>)>,
    path_buf: &mut [u8; 4096],
) -> Option<CollectedProc> {
    let mut bsd = MrmShimBsdInfo::default();
    if unsafe { mrm_shim_proc_bsdinfo(pid, &mut bsd) } == 0 {
        return None;
    }

    let fp = ProcFingerprint::from_bsd(&bsd);
    let meta = match cache.get(&pid) {
        Some(existing) if existing.fingerprint == fp => Arc::clone(existing),
        _ => {
            let built = build_proc_meta(pid, &bsd, fp, path_buf);
            new_entries.push((pid, Arc::clone(&built)));
            built
        }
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

fn list_all_positive_pids() -> Vec<i32> {
    let count = unsafe { mrm_shim_list_all_pids(std::ptr::null_mut(), 0) };
    if count <= 0 {
        return Vec::new();
    }
    let cap = (count as usize).saturating_add(256);
    let mut pids = vec![0i32; cap];
    let written = unsafe { mrm_shim_list_all_pids(pids.as_mut_ptr(), cap as i32) };
    if written <= 0 {
        return Vec::new();
    }
    pids.truncate((written as usize).min(cap));
    pids.retain(|&p| p > 0);
    pids
}

fn pack_batch(collected: Vec<CollectedProc>) -> OwnedBatch {
    let mut records = Vec::with_capacity(collected.len());
    let mut strings = Vec::with_capacity(collected.len() * 48);
    let mut intern: FastMap<&str, (u32, u32)> =
        FastMap::with_capacity_and_hasher(collected.len() * 2 + 16, FastBuildHasher);

    // Intern a string into the flat byte arena, deduplicating identical slices.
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

    for item in &collected {
        let (name_off, name_len) = intern_str!(item.meta.name.as_ref());
        let (user_off, user_len) = intern_str!(item.meta.user.as_ref());
        let (bundle_path_off, bundle_path_len) = match &item.meta.bundle_path {
            Some(s) => intern_str!(s.as_ref()),
            None => (NO_STRING_OFFSET, 0),
        };
        let (app_name_off, app_name_len) = match &item.meta.app_name {
            Some(s) => intern_str!(s.as_ref()),
            None => (NO_STRING_OFFSET, 0),
        };
        let (exe_path_off, exe_path_len) = match &item.meta.exe_path {
            Some(s) => intern_str!(s.as_ref()),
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
    OwnedBatch { records, strings }
}

fn into_ffi_batch(mut owned: OwnedBatch, unreadable_count: usize, tracker: Option<&mut MrmCpuTracker>) -> MrmProcessBatch {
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

/// Default worker count tuned for XNU `proc_pidinfo`/`proc_pid_rusage`.
/// Updated after empirical benchmarking on arm64 macOS.
const DEFAULT_WALK_THREADS: usize = 4;

pub fn collect_all_processes_with_threads(
    threads: usize,
    tracker: Option<&mut MrmCpuTracker>,
) -> MrmProcessBatch {
    let pids = list_all_positive_pids();
    let total_pids = pids.len();
    let own = own_pid();
    let can_other = can_inspect_other_tasks();

    let (collected, new_entries): (Vec<CollectedProc>, Vec<(i32, Arc<CachedProcMeta>)>) = {
        let cache_guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
        let cache_ref = &*cache_guard;

        let max_hw = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4);
        let worker_count = threads.min(max_hw).max(1).min((total_pids / 48).max(1));
        if worker_count <= 1 {
            let mut out = Vec::with_capacity(total_pids / 2 + 16);
            let mut misses = Vec::new();
            let mut path_buf = [0u8; 4096];
            for &pid in &pids {
                if let Some(proc_item) =
                    collect_one_pid(pid, own, can_other, cache_ref, &mut misses, &mut path_buf)
                {
                    out.push(proc_item);
                }
            }
            (out, misses)
        } else {
            let chunk_size = total_pids.div_ceil(worker_count);
            let mut chunks = pids.chunks(chunk_size);
            let first_chunk = chunks.next().unwrap_or(&[]);
            let mut merged_out = Vec::with_capacity(total_pids / 2 + 16);
            let mut merged_misses = Vec::new();

            std::thread::scope(|s| {
                let mut handles = Vec::with_capacity(worker_count - 1);
                for chunk in chunks {
                    handles.push(s.spawn(move || {
                        let mut local_out = Vec::with_capacity(chunk.len() / 2 + 8);
                        let mut local_misses = Vec::new();
                        let mut path_buf = [0u8; 4096];
                        for &pid in chunk {
                            if let Some(proc_item) = collect_one_pid(
                                pid,
                                own,
                                can_other,
                                cache_ref,
                                &mut local_misses,
                                &mut path_buf,
                            ) {
                                local_out.push(proc_item);
                            }
                        }
                        (local_out, local_misses)
                    }));
                }

                // Run the first chunk on the calling thread to avoid an extra OS thread spawn.
                let mut path_buf = [0u8; 4096];
                for &pid in first_chunk {
                    if let Some(proc_item) = collect_one_pid(
                        pid,
                        own,
                        can_other,
                        cache_ref,
                        &mut merged_misses,
                        &mut path_buf,
                    ) {
                        merged_out.push(proc_item);
                    }
                }

                for h in handles {
                    if let Ok((local_out, local_misses)) = h.join() {
                        merged_out.extend(local_out);
                        merged_misses.extend(local_misses);
                    }
                }
            });

            (merged_out, merged_misses)
        }
    };

    // Update metadata cache and prune exited PIDs in a single short write-lock.
    if !new_entries.is_empty() || proc_meta_cache().read().map(|g| g.len()).unwrap_or(0) > collected.len() + 32 {
        if let Ok(mut guard) = proc_meta_cache().write() {
            for (pid, meta) in new_entries {
                guard.insert(pid, meta);
            }
            if guard.len() > collected.len() + 32 {
                // Retain only PIDs still present in the current walk.
                let mut alive: FastMap<i32, ()> =
                    FastMap::with_capacity_and_hasher(collected.len(), FastBuildHasher);
                for item in &collected {
                    alive.insert(item.pid, ());
                }
                guard.retain(|pid, _| alive.contains_key(pid));
            }
        }
    }

    let unreadable = total_pids.saturating_sub(collected.len());
    let owned = pack_batch(collected);
    into_ffi_batch(owned, unreadable, tracker)
}

pub fn collect_all_processes(tracker: Option<&mut MrmCpuTracker>) -> MrmProcessBatch {
    collect_all_processes_with_threads(DEFAULT_WALK_THREADS, tracker)
}

pub fn collect_single_process(pid: i32) -> MrmProcessBatch {
    let own = own_pid();
    let can_other = can_inspect_other_tasks();
    let mut new_entries = Vec::new();
    let mut path_buf = [0u8; 4096];

    let found = {
        let cache_guard = proc_meta_cache().read().unwrap_or_else(|e| e.into_inner());
        collect_one_pid(pid, own, can_other, &cache_guard, &mut new_entries, &mut path_buf)
    };

    if !new_entries.is_empty() {
        if let Ok(mut guard) = proc_meta_cache().write() {
            for (p, meta) in new_entries {
                guard.insert(p, meta);
            }
        }
    }

    let collected = match found {
        Some(item) => vec![item],
        None => Vec::new(),
    };
    let owned = pack_batch(collected);
    into_ffi_batch(owned, 0, None)
}

pub unsafe fn free_process_batch(batch: MrmProcessBatch) {
    if !batch._opaque.is_null() {
        drop(Box::from_raw(batch._opaque as *mut OwnedBatch));
    }
}
