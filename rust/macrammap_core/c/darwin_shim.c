// Thin macOS SDK kernel accessor shims compiled with clang against exact
// macOS SDK headers so arm64/x86_64 struct layouts and macro constants are
// always authoritative.

#include <errno.h>
#include <libproc.h>
#include <mach/host_info.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/mach_time.h>
#include <mach/task.h>
#include <mach/task_info.h>
#include <mach/vm_statistics.h>
#include <pwd.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    uint32_t wire_count;
    uint32_t active_count;
    uint32_t inactive_count;
    uint32_t free_count;
    uint32_t compressor_page_count;
    uint32_t speculative_count;
    uint32_t purgeable_count;
    uint32_t external_page_count;
    uint32_t internal_page_count;
    uint32_t throttled_count;
    uint64_t total_uncompressed_pages_in_compressor;
    uint64_t pageins;
    uint64_t pageouts;
    uint64_t compressions;
    uint64_t decompressions;
    uint64_t swapins;
    uint64_t swapouts;
    uint64_t zero_fill_count;
    uint64_t faults;
    uint64_t cow_faults;
} MrmShimHostVm;

typedef struct {
    uint32_t user;
    uint32_t system;
    uint32_t idle;
    uint32_t nice;
} MrmShimCpuTicks;

typedef struct {
    uint64_t total;
    uint64_t used;
    uint64_t avail;
} MrmShimSwapUsage;

typedef struct {
    uint32_t uid;
    uint64_t start_tvsec;
    uint64_t start_tvusec;
    uint8_t name_len;
    uint8_t comm_len;
    uint8_t name[2 * MAXCOMLEN];
    uint8_t comm[MAXCOMLEN];
} MrmShimBsdInfo;

typedef struct {
    uint64_t phys_footprint;
    uint64_t resident_size;
    uint64_t wired_size;
    uint64_t user_time;
    uint64_t system_time;
} MrmShimRusage;

typedef struct {
    uint64_t compressed;
    uint64_t internal_size;
    uint64_t external_size;
    uint64_t purgeable_volatile_resident;
    uint64_t phys_footprint;
    uint64_t resident_size;
} MrmShimTaskVm;

static mach_port_t shim_host_port(void) {
    static mach_port_t port = MACH_PORT_NULL;
    if (__builtin_expect(port == MACH_PORT_NULL, 0)) {
        port = mach_host_self();
    }
    return port;
}

int32_t mrm_shim_host_vm_info64(MrmShimHostVm *out) {
    vm_statistics64_data_t vm;
    memset(&vm, 0, sizeof(vm));
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    kern_return_t kr = host_statistics64(
        shim_host_port(), HOST_VM_INFO64, (host_info64_t)&vm, &count);
    if (kr != KERN_SUCCESS) {
        return (int32_t)kr;
    }
    out->wire_count = vm.wire_count;
    out->active_count = vm.active_count;
    out->inactive_count = vm.inactive_count;
    out->free_count = vm.free_count;
    out->compressor_page_count = vm.compressor_page_count;
    out->speculative_count = vm.speculative_count;
    out->purgeable_count = vm.purgeable_count;
    out->external_page_count = vm.external_page_count;
    out->internal_page_count = vm.internal_page_count;
    out->throttled_count = vm.throttled_count;
    out->total_uncompressed_pages_in_compressor = vm.total_uncompressed_pages_in_compressor;
    out->pageins = vm.pageins;
    out->pageouts = vm.pageouts;
    out->compressions = vm.compressions;
    out->decompressions = vm.decompressions;
    out->swapins = vm.swapins;
    out->swapouts = vm.swapouts;
    out->zero_fill_count = vm.zero_fill_count;
    out->faults = vm.faults;
    out->cow_faults = vm.cow_faults;
    return 0;
}

int32_t mrm_shim_host_cpu_load(MrmShimCpuTicks *out) {
    host_cpu_load_info_data_t info;
    memset(&info, 0, sizeof(info));
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    kern_return_t kr = host_statistics(
        shim_host_port(), HOST_CPU_LOAD_INFO, (host_info_t)&info, &count);
    if (kr != KERN_SUCCESS) {
        return (int32_t)kr;
    }
    out->user = info.cpu_ticks[CPU_STATE_USER];
    out->system = info.cpu_ticks[CPU_STATE_SYSTEM];
    out->idle = info.cpu_ticks[CPU_STATE_IDLE];
    out->nice = info.cpu_ticks[CPU_STATE_NICE];
    return 0;
}

int32_t mrm_shim_swap_usage(MrmShimSwapUsage *out) {
    struct xsw_usage usage;
    memset(&usage, 0, sizeof(usage));
    size_t size = sizeof(usage);
    if (sysctlbyname("vm.swapusage", &usage, &size, NULL, 0) != 0) {
        return -1;
    }
    out->total = usage.xsu_total;
    out->used = usage.xsu_used;
    out->avail = usage.xsu_avail;
    return 0;
}

int32_t mrm_shim_memory_pressure_level(void) {
    int32_t level = 0;
    size_t size = sizeof(level);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, NULL, 0) != 0) {
        return 0;
    }
    return level;
}

uint64_t mrm_shim_total_physical_memory(void) {
    uint64_t memsize = 0;
    size_t len = sizeof(memsize);
    if (sysctlbyname("hw.memsize", &memsize, &len, NULL, 0) != 0) {
        return 0;
    }
    return memsize;
}

uint64_t mrm_shim_page_size(void) {
    int ps = getpagesize();
    return (uint64_t)(ps > 4096 ? ps : 4096);
}

void mrm_shim_timebase(uint32_t *numer, uint32_t *denom) {
    mach_timebase_info_data_t tb;
    memset(&tb, 0, sizeof(tb));
    mach_timebase_info(&tb);
    *numer = tb.numer;
    *denom = tb.denom;
}

uint64_t mrm_shim_uptime_nanos(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

int32_t mrm_shim_getpid(void) {
    return (int32_t)getpid();
}

uint32_t mrm_shim_geteuid(void) {
    return (uint32_t)geteuid();
}

int32_t mrm_shim_list_all_pids(int32_t *buf, int32_t cap_pids) {
    if (buf == NULL || cap_pids <= 0) {
        return proc_listallpids(NULL, 0);
    }
    return proc_listallpids(buf, (int)(cap_pids * (int)sizeof(int32_t)));
}

int32_t mrm_shim_proc_bsdinfo(int32_t pid, MrmShimBsdInfo *out) {
    struct proc_bsdinfo bsd;
    int ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd));
    if (ret <= 0) {
        return 0;
    }
    out->uid = (uint32_t)bsd.pbi_uid;
    out->start_tvsec = bsd.pbi_start_tvsec;
    out->start_tvusec = bsd.pbi_start_tvusec;

    size_t nlen = strnlen(bsd.pbi_name, sizeof(bsd.pbi_name));
    out->name_len = (uint8_t)nlen;
    if (nlen > 0) {
        memcpy(out->name, bsd.pbi_name, nlen);
    }

    size_t clen = strnlen(bsd.pbi_comm, sizeof(bsd.pbi_comm));
    out->comm_len = (uint8_t)clen;
    if (clen > 0) {
        memcpy(out->comm, bsd.pbi_comm, clen);
    }
    return 1;
}

int32_t mrm_shim_proc_pidpath(int32_t pid, uint8_t *buf, uint32_t cap) {
    return proc_pidpath(pid, buf, cap);
}

int32_t mrm_shim_proc_rusage_v4(int32_t pid, MrmShimRusage *out) {
    struct rusage_info_v4 ru;
    memset(&ru, 0, sizeof(ru));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) {
        return 0;
    }
    out->phys_footprint = ru.ri_phys_footprint;
    out->resident_size = ru.ri_resident_size;
    out->wired_size = ru.ri_wired_size;
    out->user_time = ru.ri_user_time;
    out->system_time = ru.ri_system_time;
    return 1;
}

int32_t mrm_shim_task_vm_info_for_pid(int32_t pid, MrmShimTaskVm *out) {
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) {
        return 0;
    }
    task_vm_info_data_t vm;
    memset(&vm, 0, sizeof(vm));
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t vkr = task_info(task, TASK_VM_INFO, (task_info_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), task);
    if (vkr != KERN_SUCCESS) {
        return 1; // task_for_pid succeeded (not restricted), task_info failed
    }
    out->compressed = (uint64_t)vm.compressed;
    out->internal_size = (uint64_t)vm.internal;
    out->external_size = (uint64_t)vm.external;
    out->purgeable_volatile_resident = (uint64_t)vm.purgeable_volatile_resident;
    out->phys_footprint = (uint64_t)vm.phys_footprint;
    out->resident_size = (uint64_t)vm.resident_size;
    return 2; // task_for_pid + task_info both succeeded
}

int32_t mrm_shim_lookup_pwuid(uint32_t uid, uint8_t *out_buf, size_t out_cap) {
    long suggested = sysconf(_SC_GETPW_R_SIZE_MAX);
    size_t bufsize = (suggested > 0 && suggested <= 65536) ? (size_t)suggested : 1024;
    char stack_buf[4096];
    char *work = stack_buf;
    size_t work_cap = sizeof(stack_buf);

    while (work_cap <= (1u << 20)) {
        struct passwd entry;
        struct passwd *result = NULL;
        int status = getpwuid_r((uid_t)uid, &entry, work, work_cap, &result);
        if (status == ERANGE) {
            if (work != stack_buf) {
                free(work);
            }
            work_cap = (work_cap < bufsize) ? bufsize : work_cap * 2;
            work = (char *)malloc(work_cap);
            if (!work) {
                return -1;
            }
            continue;
        }
        int32_t written = -1;
        if (status == 0 && result != NULL && entry.pw_name != NULL) {
            size_t len = strlen(entry.pw_name);
            if (len <= out_cap) {
                memcpy(out_buf, entry.pw_name, len);
                written = (int32_t)len;
            }
        }
        if (work != stack_buf) {
            free(work);
        }
        return written;
    }
    return -1;
}
