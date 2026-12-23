//! System-wide memory, swap, pressure, CPU load, and timebase utilities.

use std::sync::OnceLock;

use crate::shim::{
    mrm_shim_gpu_memory, mrm_shim_host_cpu_load, mrm_shim_host_vm_info64, mrm_shim_memory_pressure_level,
    mrm_shim_page_size, mrm_shim_swap_usage, mrm_shim_timebase, mrm_shim_total_physical_memory,
    MrmShimCpuTicks, MrmShimGpu, MrmShimHostVm, MrmShimSwapUsage,
};

#[repr(C)]
#[derive(Default, Copy, Clone, Debug)]
pub struct MrmSystemSnapshot {
    pub total_physical_memory: u64,
    pub page_size: u64,

    pub wired_bytes: u64,
    pub active_bytes: u64,
    pub inactive_bytes: u64,
    pub free_bytes: u64,
    pub compressor_bytes: u64,
    pub speculative_bytes: u64,
    pub purgeable_bytes: u64,
    pub external_bytes: u64,
    pub internal_bytes: u64,
    pub throttled_bytes: u64,

    pub total_uncompressed_in_compressor: u64,
    pub compression_ratio: f64,

    pub swap_total: u64,
    pub swap_used: u64,
    pub swap_free: u64,

    pub pageins: u64,
    pub pageouts: u64,
    pub compressions: u64,
    pub decompressions: u64,
    pub swapins: u64,
    pub swapouts: u64,
    pub zero_fills: u64,
    pub faults: u64,
    pub cow_faults: u64,

    pub pressure_level: i32,

    pub cpu_user: u32,
    pub cpu_system: u32,
    pub cpu_idle: u32,
    pub cpu_nice: u32,
}

#[repr(C)]
#[derive(Default, Copy, Clone, Debug)]
pub struct MrmCpuTicks {
    pub user: u32,
    pub system: u32,
    pub idle: u32,
    pub nice: u32,
}

static PAGE_SIZE: OnceLock<u64> = OnceLock::new();
static TOTAL_MEMORY: OnceLock<u64> = OnceLock::new();
static TIMEBASE: OnceLock<(u32, u32)> = OnceLock::new();

#[inline]
pub fn cached_page_size() -> u64 {
    *PAGE_SIZE.get_or_init(|| unsafe { mrm_shim_page_size() })
}

#[inline]
pub fn cached_total_memory() -> u64 {
    *TOTAL_MEMORY.get_or_init(|| unsafe { mrm_shim_total_physical_memory() })
}

#[inline]
pub fn cached_timebase() -> (u32, u32) {
    *TIMEBASE.get_or_init(|| {
        let mut numer = 0u32;
        let mut denom = 0u32;
        unsafe { mrm_shim_timebase(&mut numer, &mut denom) };
        (numer, denom)
    })
}

/// Exact 128-bit conversion of Mach absolute time ticks to nanoseconds,
/// saturating at `u64::MAX` on overflow.
#[inline]
pub fn mach_ticks_to_nanos(ticks: u64) -> u64 {
    let (numer, denom) = cached_timebase();
    if denom == 0 || numer == denom {
        return ticks;
    }
    let nanos = (ticks as u128 * numer as u128) / denom as u128;
    if nanos > u64::MAX as u128 {
        u64::MAX
    } else {
        nanos as u64
    }
}

pub fn capture_system_snapshot() -> Result<MrmSystemSnapshot, i32> {
    let page_size = cached_page_size();
    let total_physical = cached_total_memory();

    let mut vm = MrmShimHostVm::default();
    let kr = unsafe { mrm_shim_host_vm_info64(&mut vm) };
    if kr != 0 {
        return Err(kr);
    }

    let mut swap = MrmShimSwapUsage::default();
    if unsafe { mrm_shim_swap_usage(&mut swap) } != 0 {
        swap = MrmShimSwapUsage::default();
    }

    let pressure = unsafe { mrm_shim_memory_pressure_level() };

    let mut cpu = MrmShimCpuTicks::default();
    if unsafe { mrm_shim_host_cpu_load(&mut cpu) } != 0 {
        cpu = MrmShimCpuTicks::default();
    }

    let compressor_bytes = (vm.compressor_page_count as u64).wrapping_mul(page_size);
    let uncompressed_bytes = vm.total_uncompressed_pages_in_compressor.wrapping_mul(page_size);
    let compression_ratio = if compressor_bytes > 0 {
        uncompressed_bytes as f64 / compressor_bytes as f64
    } else {
        0.0
    };

    let pure_free_pages = vm.free_count.saturating_sub(vm.speculative_count);

    Ok(MrmSystemSnapshot {
        total_physical_memory: total_physical,
        page_size,
        wired_bytes: (vm.wire_count as u64).wrapping_mul(page_size),
        active_bytes: (vm.active_count as u64).wrapping_mul(page_size),
        inactive_bytes: (vm.inactive_count as u64).wrapping_mul(page_size),
        free_bytes: (pure_free_pages as u64).wrapping_mul(page_size),
        compressor_bytes,
        speculative_bytes: (vm.speculative_count as u64).wrapping_mul(page_size),
        purgeable_bytes: (vm.purgeable_count as u64).wrapping_mul(page_size),
        external_bytes: (vm.external_page_count as u64).wrapping_mul(page_size),
        internal_bytes: (vm.internal_page_count as u64).wrapping_mul(page_size),
        throttled_bytes: (vm.throttled_count as u64).wrapping_mul(page_size),
        total_uncompressed_in_compressor: uncompressed_bytes,
        compression_ratio,
        swap_total: swap.total,
        swap_used: swap.used,
        swap_free: swap.avail,
        pageins: vm.pageins,
        pageouts: vm.pageouts,
        compressions: vm.compressions,
        decompressions: vm.decompressions,
        swapins: vm.swapins,
        swapouts: vm.swapouts,
        zero_fills: vm.zero_fill_count,
        faults: vm.faults,
        cow_faults: vm.cow_faults,
        pressure_level: pressure,
        cpu_user: cpu.user,
        cpu_system: cpu.system,
        cpu_idle: cpu.idle,
        cpu_nice: cpu.nice,
    })
}

pub fn get_cpu_ticks() -> Result<MrmCpuTicks, i32> {
    let mut cpu = MrmShimCpuTicks::default();
    let kr = unsafe { mrm_shim_host_cpu_load(&mut cpu) };
    if kr != 0 {
        return Err(kr);
    }
    Ok(MrmCpuTicks {
        user: cpu.user,
        system: cpu.system,
        idle: cpu.idle,
        nice: cpu.nice,
    })
}

/// Unified memory the GPU driver holds. Part of the RAM the system snapshot
/// already counts, not on top of it.
#[repr(C)]
#[derive(Default, Copy, Clone, Debug)]
pub struct MrmGpuMemory {
    /// Bytes the GPU is using now.
    pub in_use_bytes: u64,
    /// Bytes allocated for the GPU, used or not.
    pub allocated_bytes: u64,
    /// Percent, or -1 when the driver does not report it.
    pub utilization: i32,
    /// 0 when no GPU reports its memory; the other fields are then 0 / -1.
    pub available: i32,
}

/// Separate from the system snapshot: reading the IORegistry costs several
/// times more, and only the views need it.
pub fn gpu_memory() -> MrmGpuMemory {
    let mut raw = MrmShimGpu::default();
    unsafe { mrm_shim_gpu_memory(&mut raw) };
    MrmGpuMemory {
        in_use_bytes: raw.in_use,
        allocated_bytes: raw.allocated,
        utilization: raw.utilization,
        available: raw.found,
    }
}
