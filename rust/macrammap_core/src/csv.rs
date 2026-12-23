//! High-speed single-buffer RFC 4180 CSV exporter with UTF-8 BOM and
//! spreadsheet formula-injection defusing (`=`, `+`, `-`, `@`).

use std::ffi::c_void;
use std::io::Write;

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmCsvProcessInput {
    pub pid: i32,
    pub name: *const u8,
    pub name_len: usize,
    pub app_name: *const u8,
    pub app_name_len: usize,
    pub user: *const u8,
    pub user_len: usize,
    pub exe_path: *const u8,
    pub exe_path_len: usize,
    pub physical_footprint: u64,
    pub resident_size: u64,
    pub compressed_size: u64,
    pub cpu_percent: f64,
    pub cpu_time_nanos: u64,
}

#[repr(C)]
pub struct MrmByteBuffer {
    pub data: *const u8,
    pub len: usize,
    pub _opaque: *mut c_void,
}

#[inline]
unsafe fn slice_or_empty<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    }
}

#[inline]
fn needs_quoting(bytes: &[u8]) -> bool {
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        match b {
            b',' | b'"' | b'\r' | b'\n' | 0x0B | 0x0C => return true,
            // UTF-8 NEL (U+0085): C2 85
            0xC2 if i + 1 < bytes.len() && bytes[i + 1] == 0x85 => return true,
            // UTF-8 LS (U+2028) / PS (U+2029): E2 80 A8 / E2 80 A9
            0xE2 if i + 2 < bytes.len()
                && bytes[i + 1] == 0x80
                && (bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9) =>
            {
                return true;
            }
            _ => {}
        }
        i += 1;
    }
    false
}

#[inline]
fn write_csv_text(out: &mut Vec<u8>, field: &[u8]) {
    let defuse = matches!(field.first(), Some(b'=' | b'+' | b'-' | b'@'));
    let quote = needs_quoting(field);
    if !quote {
        if defuse {
            out.push(b'\'');
        }
        out.extend_from_slice(field);
        return;
    }

    out.push(b'"');
    if defuse {
        out.push(b'\'');
    }
    for &b in field {
        if b == b'"' {
            out.push(b'"');
            out.push(b'"');
        } else {
            out.push(b);
        }
    }
    out.push(b'"');
}

pub fn export_csv(
    rows: &[MrmCsvProcessInput],
    header_line: &[u8],
    include_bom: bool,
) -> MrmByteBuffer {
    let mut indices: Vec<usize> = (0..rows.len()).collect();
    indices.sort_by(|&a, &b| rows[b].physical_footprint.cmp(&rows[a].physical_footprint));

    // Pre-size buffer: ~140 bytes per process avoids reallocations completely.
    let mut buf = Vec::with_capacity(header_line.len() + rows.len() * 144 + 16);
    if include_bom {
        buf.extend_from_slice(&[0xEF, 0xBB, 0xBF]);
    }
    buf.extend_from_slice(header_line);
    buf.extend_from_slice(b"\r\n");

    const MIB: f64 = 1_048_576.0;
    const NS_PER_SEC: f64 = 1_000_000_000.0;

    for idx in indices {
        let r = &rows[idx];
        let name = unsafe { slice_or_empty(r.name, r.name_len) };
        let app_name = unsafe { slice_or_empty(r.app_name, r.app_name_len) };
        let user = unsafe { slice_or_empty(r.user, r.user_len) };
        let exe_path = unsafe { slice_or_empty(r.exe_path, r.exe_path_len) };

        write_csv_text(&mut buf, name);
        buf.push(b',');
        write_csv_text(&mut buf, app_name);
        buf.push(b',');
        let _ = write!(
            buf,
            "{},",
            r.pid
        );
        write_csv_text(&mut buf, user);
        let _ = write!(
            buf,
            ",{},{:.1},{:.1},{:.1},{:.1},{:.2},",
            r.physical_footprint,
            r.physical_footprint as f64 / MIB,
            r.resident_size as f64 / MIB,
            r.compressed_size as f64 / MIB,
            r.cpu_percent,
            r.cpu_time_nanos as f64 / NS_PER_SEC,
        );
        write_csv_text(&mut buf, exe_path);
        buf.extend_from_slice(b"\r\n");
    }

    into_ffi_bytes(buf)
}

pub fn into_ffi_bytes(buf: Vec<u8>) -> MrmByteBuffer {
    let boxed = Box::new(buf);
    let data = boxed.as_ptr();
    let len = boxed.len();
    let opaque = Box::into_raw(boxed) as *mut c_void;
    MrmByteBuffer {
        data,
        len,
        _opaque: opaque,
    }
}

pub unsafe fn free_bytes(buf: MrmByteBuffer) {
    if !buf._opaque.is_null() {
        drop(Box::from_raw(buf._opaque as *mut Vec<u8>));
    }
}
