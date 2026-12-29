// Thin macOS SDK kernel accessor shims compiled with clang against exact
// macOS SDK headers so arm64/x86_64 struct layouts and macro constants are
// always authoritative.

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <arpa/inet.h>
#include <errno.h>
#include <libproc.h>
#include <mach/host_info.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/shared_region.h>
#include <mach/task.h>
#include <mach/task_info.h>
#include <mach/vm_statistics.h>
#include <pwd.h>
#include <stdatomic.h>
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
    int32_t ppid;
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
    out->ppid = (int32_t)bsd.pbi_ppid;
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

// ─── On-demand process details (one selected process, never the whole list) ──

/// Parent PID and short name of any process, including those of other users
/// (PROC_PIDT_SHORTBSDINFO is not restricted to the caller's own processes).
int32_t mrm_shim_proc_short_info(int32_t pid, int32_t *ppid, uint8_t *comm, uint32_t cap) {
    struct proc_bsdshortinfo info;
    int ret = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, (int)sizeof(info));
    if (ret < (int)sizeof(info)) {
        return -1;
    }
    *ppid = (int32_t)info.pbsi_ppid;
    size_t len = strnlen(info.pbsi_comm, sizeof(info.pbsi_comm));
    if (len > cap) {
        len = cap;
    }
    memcpy(comm, info.pbsi_comm, len);
    return (int32_t)len;
}

/// Largest KERN_PROCARGS2 result the kernel can return.
size_t mrm_shim_arg_max(void) {
    int mib[2] = {CTL_KERN, KERN_ARGMAX};
    int value = 0;
    size_t size = sizeof(value);
    if (sysctl(mib, 2, &value, &size, NULL, 0) != 0 || value <= 0) {
        return 1u << 20;
    }
    return (size_t)value;
}

/// Raw KERN_PROCARGS2 block of a process. Returns its length, or 0 when macOS
/// refuses (another user's process) or the process is gone.
size_t mrm_shim_proc_args(int32_t pid, uint8_t *buf, size_t cap) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = cap;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) {
        return 0;
    }
    return size;
}

typedef struct {
    uint16_t port;
    uint8_t protocol; // IPPROTO_TCP or IPPROTO_UDP
    uint8_t vflag;    // INI_IPV4 | INI_IPV6
    uint8_t addr[16]; // IPv4 in the first 4 bytes, or IPv6
} MrmShimPort;

/// Listening TCP and bound, unconnected UDP sockets of a process, one entry
/// per descriptor. Returns the count, or -1 when the descriptors are unreadable.
int32_t mrm_shim_listening_ports(int32_t pid, MrmShimPort *out, int32_t cap) {
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0) {
        return -1;
    }
    // Room for descriptors opened between the two calls.
    size += 32 * (int)sizeof(struct proc_fdinfo);
    struct proc_fdinfo *fds = (struct proc_fdinfo *)malloc((size_t)size);
    if (fds == NULL) {
        return -1;
    }
    int got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, size);
    if (got <= 0) {
        free(fds);
        return -1;
    }
    int32_t count = 0;
    int total = got / (int)sizeof(struct proc_fdinfo);
    for (int i = 0; i < total && count < cap; i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) {
            continue;
        }
        struct socket_fdinfo si;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, (int)sizeof(si)) <
            (int)sizeof(si)) {
            continue;
        }
        const struct in_sockinfo *in;
        uint8_t protocol;
        if (si.psi.soi_kind == SOCKINFO_TCP) {
            if (si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) {
                continue;
            }
            in = &si.psi.soi_proto.pri_tcp.tcpsi_ini;
            protocol = IPPROTO_TCP;
        } else if (si.psi.soi_kind == SOCKINFO_IN && si.psi.soi_protocol == IPPROTO_UDP) {
            in = &si.psi.soi_proto.pri_in;
            if (in->insi_fport != 0) {
                continue;
            }
            protocol = IPPROTO_UDP;
        } else {
            continue;
        }
        uint16_t port = ntohs((uint16_t)in->insi_lport);
        if (port == 0) {
            continue;
        }
        MrmShimPort *entry = &out[count++];
        memset(entry, 0, sizeof(*entry));
        entry->port = port;
        entry->protocol = protocol;
        entry->vflag = in->insi_vflag;
        if (in->insi_vflag & INI_IPV6) {
            memcpy(entry->addr, &in->insi_laddr.ina_6, 16);
        } else {
            memcpy(entry->addr, &in->insi_laddr.ina_46.i46a_addr4, 4);
        }
    }
    free(fds);
    return count;
}

// ─── GPU memory (IOAccelerator) ──────────────────────────────────────────────

typedef struct {
    uint64_t in_use;
    uint64_t allocated;
    int32_t utilization; // percent, -1 when not reported
    int32_t found;       // 1 when a GPU reported its memory
} MrmShimGpu;

static int shim_dict_i64(CFDictionaryRef dict, CFStringRef key, int64_t *out) {
    CFTypeRef value = CFDictionaryGetValue(dict, key);
    return value != NULL && CFGetTypeID(value) == CFNumberGetTypeID() &&
           CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, out);
}

/// System memory held by every GPU that reports it. All zero (found = 0) on
/// machines whose driver does not publish these statistics.
void mrm_shim_gpu_memory(MrmShimGpu *out) {
    memset(out, 0, sizeof(*out));
    out->utilization = -1;
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"),
                                     &iterator) != KERN_SUCCESS) {
        return;
    }
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        // Only this one property: the whole dictionary is far bigger.
        CFTypeRef stats = IORegistryEntryCreateCFProperty(
            service, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
        if (stats != NULL) {
            if (CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
                CFDictionaryRef dict = (CFDictionaryRef)stats;
                int64_t value = 0;
                if (shim_dict_i64(dict, CFSTR("In use system memory"), &value) && value >= 0) {
                    out->in_use += (uint64_t)value;
                    out->found = 1;
                }
                if (shim_dict_i64(dict, CFSTR("Alloc system memory"), &value) && value >= 0) {
                    out->allocated += (uint64_t)value;
                    out->found = 1;
                }
                if (shim_dict_i64(dict, CFSTR("Device Utilization %"), &value) && value >= 0 &&
                    value > out->utilization) {
                    out->utilization = value > 100 ? 100 : (int32_t)value;
                }
            }
            CFRelease(stats);
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
}

// ─── VM region walk ──────────────────────────────────────────────────────────

typedef struct {
    uint64_t address;
    uint64_t size;
    uint32_t pages_resident;
    uint32_t pages_dirtied;
    uint32_t pages_swapped;
    uint32_t user_tag;
    int32_t protection;
    int32_t max_protection;
    uint32_t depth;
    uint8_t share_mode;
    uint8_t external_pager;
    uint8_t is_submap;
    uint8_t in_shared_region;
} MrmShimRegion;

/// Task port for `pid`, or 0 when macOS refuses. Release with
/// mrm_shim_release_task.
uint32_t mrm_shim_task_port(int32_t pid) {
    if (pid == getpid()) {
        return mach_task_self();
    }
    task_t task = MACH_PORT_NULL;
    return task_for_pid(mach_task_self(), pid, &task) == KERN_SUCCESS ? task : MACH_PORT_NULL;
}

void mrm_shim_release_task(uint32_t task) {
    if (task != MACH_PORT_NULL && task != mach_task_self()) {
        mach_port_deallocate(mach_task_self(), task);
    }
}

#if defined(__arm64__)
#define SHARED_BASE SHARED_REGION_BASE_ARM64
#define SHARED_SIZE SHARED_REGION_SIZE_ARM64
#else
#define SHARED_BASE SHARED_REGION_BASE_X86_64
#define SHARED_SIZE SHARED_REGION_SIZE_X86_64
#endif

/// Where the part of every address space that holds the system libraries
/// ends. Asked of the running system: the SDK's size is the one of its own
/// macOS (6 GiB in 26, 57 GiB in 27), and the app runs on others too.
static uint64_t shared_region_end(void) {
    static _Atomic uint64_t known;
    uint64_t end = atomic_load_explicit(&known, memory_order_relaxed);
    if (end != 0) {
        return end;
    }
    // A run of submaps without gaps, some pages of which this process has
    // replaced with its own.
    mach_vm_address_t next = SHARED_BASE;
    for (;;) {
        mach_vm_address_t addr = next;
        mach_vm_size_t size = 0;
        natural_t level = 0;
        vm_region_submap_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (mach_vm_region_recurse(mach_task_self(), &addr, &size, &level,
                                   (vm_region_recurse_info_t)&info, &count) != KERN_SUCCESS ||
            addr != next) {
            break;
        }
        next = addr + size;
        if (info.is_submap) {
            end = next;
        }
    }
    if (end == 0) {
        end = SHARED_BASE + SHARED_SIZE;
    }
    atomic_store_explicit(&known, end, memory_order_relaxed);
    return end;
}

/// The region at or after `address`, `depth` submaps deep. Returns 1, or 0
/// past the last region.
int32_t mrm_shim_vm_region(uint32_t task, uint64_t address, uint32_t depth, MrmShimRegion *out) {
    mach_vm_address_t addr = address;
    mach_vm_size_t size = 0;
    natural_t level = depth;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    memset(&info, 0, sizeof(info));
    if (mach_vm_region_recurse(task, &addr, &size, &level, (vm_region_recurse_info_t)&info,
                               &count) != KERN_SUCCESS) {
        return 0;
    }
    out->address = addr;
    out->size = size;
    out->pages_resident = info.pages_resident;
    out->pages_dirtied = info.pages_dirtied;
    out->pages_swapped = info.pages_swapped_out;
    out->user_tag = info.user_tag;
    out->protection = info.protection;
    out->max_protection = info.max_protection;
    out->depth = level;
    out->share_mode = info.share_mode;
    out->external_pager = info.external_pager;
    out->is_submap = info.is_submap ? 1 : 0;
    out->in_shared_region = addr >= SHARED_BASE && addr < shared_region_end();
    return 1;
}
