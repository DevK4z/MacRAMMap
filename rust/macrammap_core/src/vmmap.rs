//! On-demand virtual memory map of one process (`mach_vm_region_recurse`),
//! summed by what each region is for (`VM_MEMORY_*` tags).

use std::ffi::c_void;

use crate::shim::{
    mrm_shim_release_task, mrm_shim_task_port, mrm_shim_vm_region, MrmShimRegion,
};
use crate::system::cached_page_size;

/// Not kernel tags: regions the kernel leaves untagged, told apart by what
/// backs them. Named in Swift (`VMUserTag`).
pub const TAG_MAPPED_FILE: u32 = 1000;
pub const TAG_SHARED_CACHE: u32 = 1001;

/// Far above any real process; stops a runaway walk.
const MAX_REGIONS: usize = 200_000;

#[repr(C)]
#[derive(Default, Copy, Clone, Debug, PartialEq)]
pub struct MrmVmRegion {
    pub address: u64,
    pub size: u64,
    pub resident_pages: u32,
    pub dirty_pages: u32,
    pub swapped_pages: u32,
    /// Kernel tag, or one of the TAG_* above.
    pub tag: u32,
    pub protection: i32,
    pub max_protection: i32,
    pub depth: u32,
    pub share_mode: u8,
    pub _pad: [u8; 3],
}

#[repr(C)]
#[derive(Default, Copy, Clone, Debug, PartialEq)]
pub struct MrmVmGroup {
    pub tag: u32,
    pub region_count: u32,
    pub virtual_bytes: u64,
    pub resident_bytes: u64,
    pub dirty_bytes: u64,
    pub swapped_bytes: u64,
}

/// Folds related tags into the one a group is named after: every malloc zone
/// size is "MALLOC", and so on.
pub fn group_tag(tag: u32) -> u32 {
    match tag {
        1..=9 | 11..=13 => 1,     // MALLOC*
        30 | 31 => 30,            // STACK + its guard pages
        42 | 54..=58 => 42,       // COREGRAPHICS*
        60 | 61 => 60,            // DYLD*
        63..=65 => 63,            // JAVASCRIPT_*
        76 | 77 | 103 => 76,      // COREUI*
        82 | 83 => 82,            // SWIFT_*
        92..=96 | 101 | 106 => 92, // CoreMedia
        230..=239 => 230,         // ROSETTA*
        other => other,
    }
}

/// Biggest first: by dirty + swapped memory (what the process costs), then by
/// resident, then by address space.
pub fn group_regions(regions: &[MrmVmRegion], page_size: u64) -> Vec<MrmVmGroup> {
    let mut groups: Vec<MrmVmGroup> = Vec::with_capacity(48);
    for r in regions {
        let tag = group_tag(r.tag);
        let index = groups.iter().position(|g| g.tag == tag).unwrap_or_else(|| {
            groups.push(MrmVmGroup {
                tag,
                ..Default::default()
            });
            groups.len() - 1
        });
        let g = &mut groups[index];
        g.region_count += 1;
        g.virtual_bytes = g.virtual_bytes.saturating_add(r.size);
        g.resident_bytes += r.resident_pages as u64 * page_size;
        g.dirty_bytes += r.dirty_pages as u64 * page_size;
        g.swapped_bytes += r.swapped_pages as u64 * page_size;
    }
    groups.sort_by_key(|g| {
        std::cmp::Reverse((
            g.dirty_bytes + g.swapped_bytes,
            g.resident_bytes,
            g.virtual_bytes,
        ))
    });
    groups
}

fn classify(raw: &MrmShimRegion) -> u32 {
    if raw.in_shared_region != 0 {
        TAG_SHARED_CACHE
    } else if raw.user_tag == 0 && raw.external_pager != 0 {
        TAG_MAPPED_FILE
    } else {
        raw.user_tag
    }
}

/// None when macOS refuses access to the process (SIP / Hardened Runtime).
pub fn walk(pid: i32) -> Option<Vec<MrmVmRegion>> {
    let task = unsafe { mrm_shim_task_port(pid) };
    if task == 0 {
        return None;
    }
    let mut regions = Vec::with_capacity(1024);
    let mut address = 0u64;
    let mut depth = 0u32;
    while regions.len() < MAX_REGIONS {
        let mut raw = MrmShimRegion::default();
        if unsafe { mrm_shim_vm_region(task, address, depth, &mut raw) } == 0 {
            break;
        }
        if raw.is_submap != 0 {
            // Same address again, one level deeper.
            address = raw.address;
            depth = raw.depth + 1;
            continue;
        }
        regions.push(MrmVmRegion {
            address: raw.address,
            size: raw.size,
            resident_pages: raw.pages_resident,
            dirty_pages: raw.pages_dirtied,
            swapped_pages: raw.pages_swapped,
            tag: classify(&raw),
            protection: raw.protection,
            max_protection: raw.max_protection,
            depth: raw.depth,
            share_mode: raw.share_mode,
            _pad: [0; 3],
        });
        depth = raw.depth;
        match raw.address.checked_add(raw.size) {
            Some(next) if next > address => address = next,
            _ => break,
        }
    }
    unsafe { mrm_shim_release_task(task) };
    Some(regions)
}

// ─── C ABI ───────────────────────────────────────────────────────────────────

#[repr(C)]
pub struct MrmVmMap {
    pub groups: *const MrmVmGroup,
    pub group_count: usize,
    /// The regions using the most memory, biggest first.
    pub regions: *const MrmVmRegion,
    pub region_count: usize,
    /// 1 when macOS refuses access; everything else is then empty.
    pub denied: i32,
    pub _pad: u32,
    pub _opaque: *mut c_void,
}

struct OwnedMap {
    groups: Vec<MrmVmGroup>,
    regions: Vec<MrmVmRegion>,
}

pub fn collect_map(pid: i32, max_regions: usize) -> MrmVmMap {
    let walked = walk(pid);
    let denied = i32::from(walked.is_none());
    let mut regions = walked.unwrap_or_default();
    let groups = group_regions(&regions, cached_page_size());
    // The shared cache is the same system libraries in every process.
    regions.retain(|r| r.tag != TAG_SHARED_CACHE);
    regions.sort_by_key(|r| {
        std::cmp::Reverse((r.dirty_pages as u64 + r.swapped_pages as u64, r.resident_pages, r.size))
    });
    regions.truncate(max_regions);
    regions.shrink_to_fit();
    let owned = Box::new(OwnedMap { groups, regions });
    MrmVmMap {
        groups: owned.groups.as_ptr(),
        group_count: owned.groups.len(),
        regions: owned.regions.as_ptr(),
        region_count: owned.regions.len(),
        denied,
        _pad: 0,
        _opaque: Box::into_raw(owned) as *mut c_void,
    }
}

/// # Safety
/// `map` must come from `collect_map` and be freed once.
pub unsafe fn free_map(map: MrmVmMap) {
    if !map._opaque.is_null() {
        drop(Box::from_raw(map._opaque as *mut OwnedMap));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn region(tag: u32, pages: u32, dirty: u32) -> MrmVmRegion {
        MrmVmRegion {
            size: pages as u64 * 4096,
            resident_pages: pages,
            dirty_pages: dirty,
            tag,
            ..Default::default()
        }
    }

    #[test]
    fn related_tags_share_a_group() {
        for malloc in [1, 2, 3, 4, 7, 8, 9, 11, 12, 13] {
            assert_eq!(group_tag(malloc), 1);
        }
        assert_eq!(group_tag(10), 10); // ANALYSIS_TOOL is not malloc
        assert_eq!(group_tag(31), 30); // stack guard
        assert_eq!(group_tag(88), 88); // IOSURFACE
        assert_eq!(group_tag(52), 52); // CGIMAGE
        assert_eq!(group_tag(33), 33); // DYLIB
        assert_eq!(group_tag(TAG_MAPPED_FILE), TAG_MAPPED_FILE);
    }

    #[test]
    fn groups_are_summed_and_sorted_by_cost() {
        let groups = group_regions(
            &[
                region(33, 100, 0),
                region(2, 10, 5),
                region(7, 4, 4),
                region(30, 2, 1),
            ],
            4096,
        );
        assert_eq!(
            groups.iter().map(|g| g.tag).collect::<Vec<_>>(),
            [1, 30, 33]
        );
        assert_eq!(groups[0].region_count, 2);
        assert_eq!(groups[0].dirty_bytes, 9 * 4096);
        assert_eq!(groups[0].resident_bytes, 14 * 4096);
        assert_eq!(groups[2].virtual_bytes, 100 * 4096);
        assert!(group_regions(&[], 4096).is_empty());
    }

    #[test]
    fn own_map_has_heap_stack_and_no_overlaps() {
        // Touched heap memory, so MALLOC is certain to be dirty.
        let heap = std::hint::black_box(vec![1u8; 4 << 20]);
        let regions = walk(std::process::id() as i32).expect("own task");
        assert!(regions.len() > 20);
        for pair in regions.windows(2) {
            assert!(pair[0].address + pair[0].size <= pair[1].address);
        }
        let groups = group_regions(&regions, cached_page_size());
        let find = |tag| groups.iter().find(|g| g.tag == tag);
        assert!(find(1).unwrap().dirty_bytes >= 4 << 20);
        assert!(find(30).is_some());
        assert!(find(TAG_SHARED_CACHE).is_some());
        drop(heap);

        let map = collect_map(std::process::id() as i32, 5);
        assert_eq!((map.denied, map.region_count), (0, 5));
        unsafe { free_map(map) };
    }

    /// Its size comes from the running macOS, not from the SDK of the build:
    /// everything the kernel maps through a submap belongs to it.
    #[test]
    fn the_whole_shared_region_is_the_shared_cache() {
        let regions = walk(std::process::id() as i32).expect("own task");
        let mut shared = regions.iter().filter(|r| r.depth > 0).peekable();
        assert!(shared.peek().is_some());
        for r in shared {
            assert_eq!(r.tag, TAG_SHARED_CACHE, "{:#x}, {} bytes", r.address, r.size);
        }
    }

    #[test]
    fn launchd_is_denied() {
        if unsafe { crate::shim::mrm_shim_geteuid() } == 0 {
            return;
        }
        let map = collect_map(1, 5);
        assert_eq!((map.denied, map.group_count, map.region_count), (1, 0, 0));
        unsafe { free_map(map) };
    }
}
