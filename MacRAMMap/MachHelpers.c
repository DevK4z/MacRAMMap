//
//  MachHelpers.c
//  MacRAMMap
//
//  C wrapper implementations for Mach kernel / libproc calls.
//  These exist because the pointer-type punning required by Mach APIs
//  (host_info64_t, task_info_t, rusage_info_t, vm_region_recurse_info_t)
//  is cumbersome or unsound to express in Swift.
//

#include "MacRAMMap-Bridging-Header.h"

// ─── Host Port ────────────────────────────────────────────────────────────────

// Every mach_host_self() call adds a reference to the host port that is never
// released; these counters are read every few seconds, so ask once.
static mach_port_t mrm_host_port(void) {
    static mach_port_t port = MACH_PORT_NULL;
    if (port == MACH_PORT_NULL) {
        port = mach_host_self();
    }
    return port;
}

// ─── VM Statistics ────────────────────────────────────────────────────────────

kern_return_t mrm_get_host_vm_info64(vm_statistics64_data_t *vmstat) {
    memset(vmstat, 0, sizeof(vm_statistics64_data_t));
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    return host_statistics64(mrm_host_port(),
                             HOST_VM_INFO64,
                             (host_info64_t)vmstat,
                             &count);
}

// ─── CPU Load ─────────────────────────────────────────────────────────────────

kern_return_t mrm_get_host_cpu_load(host_cpu_load_info_data_t *info) {
    memset(info, 0, sizeof(host_cpu_load_info_data_t));
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    return host_statistics(mrm_host_port(),
                           HOST_CPU_LOAD_INFO,
                           (host_info_t)info,
                           &count);
}

// ─── Process Resource Usage ───────────────────────────────────────────────────

int mrm_get_proc_rusage_v4(int pid, struct rusage_info_v4 *info) {
    memset(info, 0, sizeof(struct rusage_info_v4));
    return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)info);
}

// ─── Task VM Info ─────────────────────────────────────────────────────────────

kern_return_t mrm_get_task_vm_info(task_t task, task_vm_info_data_t *info) {
    memset(info, 0, sizeof(task_vm_info_data_t));
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(task, TASK_VM_INFO, (task_info_t)info, &count);
}

// ─── Task Port Acquisition ────────────────────────────────────────────────────

kern_return_t mrm_get_task_for_pid(int pid, task_t *task) {
    *task = MACH_PORT_NULL;
    return task_for_pid(mach_task_self(), pid, task);
}

// ─── VM Region Recurse ────────────────────────────────────────────────────────

kern_return_t mrm_vm_region_recurse(task_t task,
                                     mach_vm_address_t *address,
                                     mach_vm_size_t *size,
                                     uint32_t *depth,
                                     vm_region_submap_info_data_64_t *info) {
    memset(info, 0, sizeof(vm_region_submap_info_data_64_t));
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    natural_t nesting_depth = (natural_t)*depth;

    kern_return_t kr = mach_vm_region_recurse(task,
                                              address,
                                              size,
                                              &nesting_depth,
                                              (vm_region_recurse_info_t)info,
                                              &count);
    *depth = (uint32_t)nesting_depth;
    return kr;
}

// ─── Proc Region Path Info ────────────────────────────────────────────────────

int mrm_get_proc_regionpathinfo(int pid,
                                 uint64_t address,
                                 struct proc_regionwithpathinfo *info) {
    memset(info, 0, sizeof(struct proc_regionwithpathinfo));
    return proc_pidinfo(pid,
                        PROC_PIDREGIONPATHINFO,
                        address,
                        info,
                        (int)sizeof(struct proc_regionwithpathinfo));
}

// ─── Proc FD Info ─────────────────────────────────────────────────────────────

int mrm_get_proc_pidfdinfo(int pid,
                            int fd,
                            int flavor,
                            void *buffer,
                            int buffersize) {
    return proc_pidfdinfo(pid, fd, flavor, buffer, buffersize);
}
