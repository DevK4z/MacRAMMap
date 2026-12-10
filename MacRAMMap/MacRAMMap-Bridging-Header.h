//
//  MacRAMMap-Bridging-Header.h
//  MacRAMMap
//
//  Bridging header exposing Mach kernel, libproc, and sysctl interfaces to Swift.
//  Configure in Xcode: Build Settings → Swift Compiler → Objective-C Bridging Header
//  → MacRAMMap/MacRAMMap-Bridging-Header.h
//

#ifndef MacRAMMap_Bridging_Header_h
#define MacRAMMap_Bridging_Header_h

// ─── System Headers ───────────────────────────────────────────────────────────

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/mach_host.h>
#include <mach/host_info.h>
#include <mach/vm_statistics.h>
#include <mach/vm_map.h>
#include <mach/vm_region.h>
#include <mach/task.h>
#include <mach/task_info.h>
#include <mach/mach_traps.h>
#include <mach/shared_region.h>

#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <pwd.h>
#include <string.h>

// ─── C Helper Function Declarations ──────────────────────────────────────────
// These wrappers handle the pointer-type punning / casting that is awkward
// or impossible to express directly in Swift.

/// Fetch vm_statistics64 from the host port.
/// @param vmstat Pointer to a vm_statistics64_data_t to fill.
/// @return KERN_SUCCESS on success.
kern_return_t mrm_get_host_vm_info64(vm_statistics64_data_t *vmstat);
/// Cumulative CPU ticks of all cores (user, system, idle, nice).
kern_return_t mrm_get_host_cpu_load(host_cpu_load_info_data_t *info);

/// Get process resource usage via rusage_info_v4.
/// @param pid Target process ID.
/// @param info Pointer to a rusage_info_v4 struct to fill.
/// @return 0 on success, -1 on error (check errno).
int mrm_get_proc_rusage_v4(int pid, struct rusage_info_v4 *info);

/// Get detailed task VM info (requires a valid task port).
/// @param task A Mach task port obtained via task_for_pid.
/// @param info Pointer to a task_vm_info_data_t to fill.
/// @return KERN_SUCCESS on success.
kern_return_t mrm_get_task_vm_info(task_t task, task_vm_info_data_t *info);

/// Acquire a Mach task port for the given PID.
/// Requires the calling process to be unsandboxed. If SIP is enabled,
/// this will fail for most system processes and third-party signed apps.
/// @param pid Target process ID.
/// @param task Pointer to receive the task port.
/// @return KERN_SUCCESS on success, KERN_FAILURE on SIP block.
kern_return_t mrm_get_task_for_pid(int pid, task_t *task);

/// Walk the virtual memory region tree of a task (submaps + leaf regions).
/// Wraps mach_vm_region_recurse with the correct type casts.
/// @param task Target task port.
/// @param address In/out: starting address (advanced by kernel on return).
/// @param size Out: size of the found region.
/// @param depth In/out: submap nesting depth.
/// @param info Out: region info struct.
/// @return KERN_SUCCESS for each region found; KERN_INVALID_ADDRESS at end.
kern_return_t mrm_vm_region_recurse(task_t task,
                                     mach_vm_address_t *address,
                                     mach_vm_size_t *size,
                                     uint32_t *depth,
                                     vm_region_submap_info_data_64_t *info);

/// Get region-with-path info for a process via proc_pidinfo.
/// @param pid Target process ID.
/// @param address Virtual address within the target region.
/// @param info Out: region info including vnode path.
/// @return Bytes written on success, 0 on error.
int mrm_get_proc_regionpathinfo(int pid,
                                 uint64_t address,
                                 struct proc_regionwithpathinfo *info);

/// Get file descriptor info for a process via proc_pidfdinfo.
/// @return Bytes written on success, 0 on error.
int mrm_get_proc_pidfdinfo(int pid,
                            int fd,
                            int flavor,
                            void *buffer,
                            int buffersize);

#endif /* MacRAMMap_Bridging_Header_h */
