//! Raw FFI declarations to `c/darwin_shim.c`.

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimHostVm {
    pub wire_count: u32,
    pub active_count: u32,
    pub inactive_count: u32,
    pub free_count: u32,
    pub compressor_page_count: u32,
    pub speculative_count: u32,
    pub purgeable_count: u32,
    pub external_page_count: u32,
    pub internal_page_count: u32,
    pub throttled_count: u32,
    pub total_uncompressed_pages_in_compressor: u64,
    pub pageins: u64,
    pub pageouts: u64,
    pub compressions: u64,
    pub decompressions: u64,
    pub swapins: u64,
    pub swapouts: u64,
    pub zero_fill_count: u64,
    pub faults: u64,
    pub cow_faults: u64,
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimCpuTicks {
    pub user: u32,
    pub system: u32,
    pub idle: u32,
    pub nice: u32,
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimSwapUsage {
    pub total: u64,
    pub used: u64,
    pub avail: u64,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmShimBsdInfo {
    pub uid: u32,
    pub ppid: i32,
    pub start_tvsec: u64,
    pub start_tvusec: u64,
    pub name_len: u8,
    pub comm_len: u8,
    pub name: [u8; 32],
    pub comm: [u8; 16],
}

impl Default for MrmShimBsdInfo {
    fn default() -> Self {
        Self {
            uid: 0,
            ppid: 0,
            start_tvsec: 0,
            start_tvusec: 0,
            name_len: 0,
            comm_len: 0,
            name: [0; 32],
            comm: [0; 16],
        }
    }
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimRusage {
    pub phys_footprint: u64,
    pub resident_size: u64,
    pub wired_size: u64,
    pub user_time: u64,
    pub system_time: u64,
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimTaskVm {
    pub compressed: u64,
    pub internal_size: u64,
    pub external_size: u64,
    pub purgeable_volatile_resident: u64,
    pub phys_footprint: u64,
    pub resident_size: u64,
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimPort {
    pub port: u16,
    pub protocol: u8,
    pub vflag: u8,
    pub addr: [u8; 16],
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimGpu {
    pub in_use: u64,
    pub allocated: u64,
    pub utilization: i32,
    pub found: i32,
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct MrmShimRegion {
    pub address: u64,
    pub size: u64,
    pub pages_resident: u32,
    pub pages_dirtied: u32,
    pub pages_swapped: u32,
    pub user_tag: u32,
    pub protection: i32,
    pub max_protection: i32,
    pub depth: u32,
    pub share_mode: u8,
    pub external_pager: u8,
    pub is_submap: u8,
    pub in_shared_region: u8,
}

extern "C" {
    pub fn mrm_shim_host_vm_info64(out: *mut MrmShimHostVm) -> i32;
    pub fn mrm_shim_host_cpu_load(out: *mut MrmShimCpuTicks) -> i32;
    pub fn mrm_shim_swap_usage(out: *mut MrmShimSwapUsage) -> i32;
    pub fn mrm_shim_memory_pressure_level() -> i32;
    pub fn mrm_shim_total_physical_memory() -> u64;
    pub fn mrm_shim_page_size() -> u64;
    pub fn mrm_shim_timebase(numer: *mut u32, denom: *mut u32);
    pub fn mrm_shim_uptime_nanos() -> u64;
    pub fn mrm_shim_getpid() -> i32;
    pub fn mrm_shim_geteuid() -> u32;
    pub fn mrm_shim_list_all_pids(buf: *mut i32, cap_pids: i32) -> i32;
    pub fn mrm_shim_proc_bsdinfo(pid: i32, out: *mut MrmShimBsdInfo) -> i32;
    pub fn mrm_shim_proc_pidpath(pid: i32, buf: *mut u8, cap: u32) -> i32;
    pub fn mrm_shim_proc_rusage_v4(pid: i32, out: *mut MrmShimRusage) -> i32;
    pub fn mrm_shim_task_vm_info_for_pid(pid: i32, out: *mut MrmShimTaskVm) -> i32;
    pub fn mrm_shim_lookup_pwuid(uid: u32, out_buf: *mut u8, out_cap: usize) -> i32;
    pub fn mrm_shim_proc_short_info(pid: i32, ppid: *mut i32, comm: *mut u8, cap: u32) -> i32;
    pub fn mrm_shim_arg_max() -> usize;
    pub fn mrm_shim_proc_args(pid: i32, buf: *mut u8, cap: usize) -> usize;
    pub fn mrm_shim_listening_ports(pid: i32, out: *mut MrmShimPort, cap: i32) -> i32;
    pub fn mrm_shim_gpu_memory(out: *mut MrmShimGpu);
    pub fn mrm_shim_task_port(pid: i32) -> u32;
    pub fn mrm_shim_release_task(task: u32);
    pub fn mrm_shim_vm_region(task: u32, address: u64, depth: u32, out: *mut MrmShimRegion) -> i32;
}
