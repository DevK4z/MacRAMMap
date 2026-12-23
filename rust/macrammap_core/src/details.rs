//! On-demand details of one selected process: its command line
//! (`KERN_PROCARGS2`), the ports it listens on and its parents. Never run for
//! the whole process list, so the background walk stays as light as before.

use std::ffi::c_void;
use std::net::{Ipv4Addr, Ipv6Addr};

use crate::process::last_path_component;
use crate::shim::{
    mrm_shim_arg_max, mrm_shim_listening_ports, mrm_shim_proc_args, mrm_shim_proc_pidpath,
    mrm_shim_proc_short_info, MrmShimPort,
};

const MAX_PORTS: usize = 512;
const MAX_ANCESTORS: usize = 32;
/// A command line longer than this is cut: nobody reads it, and it would be
/// laid out as text.
const MAX_ARGS_BYTES: usize = 32 * 1024;

const TCP: u8 = 6;
const INI_IPV4: u8 = 1;
const INI_IPV6: u8 = 2;

/// Arguments from a `KERN_PROCARGS2` block: `argc`, the executable path, NUL
/// padding, then `argc` NUL-terminated strings. The environment follows them
/// and is never read: it often holds secrets.
pub fn parse_procargs(block: &[u8]) -> Option<Vec<String>> {
    let argc = i32::from_ne_bytes(block.get(..4)?.try_into().ok()?);
    if argc < 0 {
        return None;
    }
    let rest = &block[4..];
    let path_end = rest.iter().position(|&b| b == 0)?;
    let padding = rest[path_end..]
        .iter()
        .position(|&b| b != 0)
        .unwrap_or(rest.len() - path_end);
    let mut rest = &rest[path_end + padding..];

    let mut args = Vec::with_capacity((argc as usize).min(64));
    let mut total = 0usize;
    for _ in 0..argc {
        if rest.is_empty() || total >= MAX_ARGS_BYTES {
            break;
        }
        let end = rest.iter().position(|&b| b == 0).unwrap_or(rest.len());
        let kept = end.min(MAX_ARGS_BYTES - total);
        total += kept + 1;
        args.push(String::from_utf8_lossy(&rest[..kept]).into_owned());
        rest = rest.get(end + 1..).unwrap_or(&[]);
    }
    Some(args)
}

/// The arguments as one line that can be pasted into a shell.
pub fn shell_join(args: &[String]) -> String {
    let mut line = String::new();
    for (i, arg) in args.iter().enumerate() {
        if i > 0 {
            line.push(' ');
        }
        let plain = !arg.is_empty()
            && arg
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b >= 0x80 || b"-_./:=,@%+".contains(&b));
        if plain {
            line.push_str(arg);
        } else {
            line.push('\'');
            line.push_str(&arg.replace('\'', "'\\''"));
            line.push('\'');
        }
    }
    line
}

/// None when macOS refuses (another user's process) or it has exited.
pub fn command_line(pid: i32) -> Option<String> {
    let cap = unsafe { mrm_shim_arg_max() };
    // Zeroed pages come straight from the kernel: only the part the kernel
    // fills becomes dirty, not the whole megabyte.
    let mut block = vec![0u8; cap];
    let len = unsafe { mrm_shim_proc_args(pid, block.as_mut_ptr(), block.len()) };
    if len == 0 {
        return None;
    }
    parse_procargs(&block[..len.min(cap)]).map(|args| shell_join(&args))
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct ListeningPort {
    pub port: u16,
    pub is_tcp: bool,
    /// "*" (every interface), "127.0.0.1", "[::1]"…
    pub address: String,
}

fn format_address(raw: &MrmShimPort) -> String {
    if raw.vflag & INI_IPV6 != 0 {
        let addr = Ipv6Addr::from(raw.addr);
        if addr.is_unspecified() {
            "*".into()
        } else {
            format!("[{addr}]")
        }
    } else if raw.vflag & INI_IPV4 != 0 {
        let addr = Ipv4Addr::new(raw.addr[0], raw.addr[1], raw.addr[2], raw.addr[3]);
        if addr.is_unspecified() {
            "*".into()
        } else {
            addr.to_string()
        }
    } else {
        "*".into()
    }
}

/// Sorted by port, one entry per protocol, address and port: a server often
/// holds separate IPv4 and IPv6 sockets, or shares one with its workers.
pub fn collect_ports(raw: &[MrmShimPort]) -> Vec<ListeningPort> {
    let mut ports: Vec<ListeningPort> = raw
        .iter()
        .map(|p| ListeningPort {
            port: p.port,
            is_tcp: p.protocol == TCP,
            address: format_address(p),
        })
        .collect();
    ports.sort();
    ports.dedup();
    ports
}

/// None when macOS does not let us read the process's descriptors.
pub fn listening_ports(pid: i32) -> Option<Vec<ListeningPort>> {
    let mut raw = vec![MrmShimPort::default(); MAX_PORTS];
    let count = unsafe { mrm_shim_listening_ports(pid, raw.as_mut_ptr(), MAX_PORTS as i32) };
    if count < 0 {
        return None;
    }
    Some(collect_ports(&raw[..count as usize]))
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Ancestor {
    pub pid: i32,
    pub name: String,
}

fn process_name(pid: i32, comm: &[u8]) -> String {
    let mut path = [0u8; 4096];
    let len = unsafe { mrm_shim_proc_pidpath(pid, path.as_mut_ptr(), path.len() as u32) };
    if len > 0 {
        let path = String::from_utf8_lossy(&path[..(len as usize).min(path.len())]);
        let name = last_path_component(&path);
        if !name.is_empty() {
            return name.to_string();
        }
    }
    if comm.is_empty() {
        format!("PID {pid}")
    } else {
        String::from_utf8_lossy(comm).into_owned()
    }
}

/// The process's parents, nearest first, up to launchd.
pub fn ancestors(pid: i32) -> Vec<Ancestor> {
    let short = |pid: i32| {
        let mut ppid = 0i32;
        let mut comm = [0u8; 16];
        let len = unsafe { mrm_shim_proc_short_info(pid, &mut ppid, comm.as_mut_ptr(), 16) };
        (len >= 0).then(|| (ppid, comm[..len as usize].to_vec()))
    };
    let mut chain: Vec<Ancestor> = Vec::new();
    let mut next = short(pid).map_or(0, |(ppid, _)| ppid);
    while next > 0 && chain.len() < MAX_ANCESTORS && !chain.iter().any(|a| a.pid == next) {
        let info = short(next);
        let comm = info.as_ref().map_or(&[][..], |(_, comm)| comm);
        chain.push(Ancestor {
            pid: next,
            name: process_name(next, comm),
        });
        next = info.map_or(0, |(ppid, _)| ppid);
    }
    chain
}

// ─── C ABI ───────────────────────────────────────────────────────────────────

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmPortRecord {
    pub pid: i32,
    pub port: u16,
    pub is_tcp: u8,
    pub _pad: u8,
    pub addr_off: u32,
    pub addr_len: u32,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct MrmAncestorRecord {
    pub pid: i32,
    pub name_off: u32,
    pub name_len: u32,
}

#[repr(C)]
pub struct MrmProcessDetails {
    pub strings: *const u8,
    pub strings_len: usize,
    pub command_off: u32,
    pub command_len: u32,
    /// 0 when macOS does not let us read the command line / the descriptors.
    pub has_command: u8,
    pub has_ports: u8,
    pub _pad: [u8; 6],
    pub ports: *const MrmPortRecord,
    pub port_count: usize,
    pub ancestors: *const MrmAncestorRecord,
    pub ancestor_count: usize,
    pub _opaque: *mut c_void,
}

struct OwnedDetails {
    strings: Vec<u8>,
    ports: Vec<MrmPortRecord>,
    ancestors: Vec<MrmAncestorRecord>,
}

/// `pid`'s command line and parents, and the ports of every process in
/// `members` (an app row's processes, or just `pid`).
pub fn collect_details(pid: i32, members: &[i32]) -> MrmProcessDetails {
    let mut strings: Vec<u8> = Vec::new();
    let mut intern = |s: &str| {
        let off = strings.len() as u32;
        strings.extend_from_slice(s.as_bytes());
        (off, s.len() as u32)
    };

    let command = command_line(pid);
    let (command_off, command_len) = command.as_deref().map_or((0, 0), &mut intern);

    let mut has_ports = false;
    let mut ports = Vec::new();
    for &member in members {
        let Some(found) = listening_ports(member) else {
            continue;
        };
        has_ports = true;
        for p in found {
            let (addr_off, addr_len) = intern(&p.address);
            ports.push(MrmPortRecord {
                pid: member,
                port: p.port,
                is_tcp: u8::from(p.is_tcp),
                _pad: 0,
                addr_off,
                addr_len,
            });
        }
    }
    ports.sort_by_key(|p| (p.port, p.pid));

    let ancestors = ancestors(pid)
        .iter()
        .map(|a| {
            let (name_off, name_len) = intern(&a.name);
            MrmAncestorRecord {
                pid: a.pid,
                name_off,
                name_len,
            }
        })
        .collect();

    let owned = Box::new(OwnedDetails {
        strings,
        ports,
        ancestors,
    });
    MrmProcessDetails {
        strings: owned.strings.as_ptr(),
        strings_len: owned.strings.len(),
        command_off,
        command_len,
        has_command: u8::from(command.is_some()),
        has_ports: u8::from(has_ports),
        _pad: [0; 6],
        ports: owned.ports.as_ptr(),
        port_count: owned.ports.len(),
        ancestors: owned.ancestors.as_ptr(),
        ancestor_count: owned.ancestors.len(),
        _opaque: Box::into_raw(owned) as *mut c_void,
    }
}

/// # Safety
/// `details` must come from `collect_details` and be freed once.
pub unsafe fn free_details(details: MrmProcessDetails) {
    if !details._opaque.is_null() {
        drop(Box::from_raw(details._opaque as *mut OwnedDetails));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn block(argc: i32, tail: &[u8]) -> Vec<u8> {
        let mut b = argc.to_ne_bytes().to_vec();
        b.extend_from_slice(tail);
        b
    }

    #[test]
    fn arguments_stop_before_the_environment() {
        let b = block(3, b"/bin/node\0\0\0\0node\0server.js\0--port=80\0SECRET=x\0PATH=/bin\0");
        assert_eq!(
            parse_procargs(&b).unwrap(),
            ["node", "server.js", "--port=80"]
        );
    }

    #[test]
    fn malformed_blocks_do_not_panic() {
        assert_eq!(parse_procargs(&[]), None);
        assert_eq!(parse_procargs(&[1, 0]), None);
        assert_eq!(parse_procargs(&block(-1, b"x\0")), None);
        assert_eq!(parse_procargs(&block(2, b"no terminator")), None);
        assert_eq!(parse_procargs(&block(5, b"/x\0\0a\0b")).unwrap(), ["a", "b"]);
        assert!(parse_procargs(&block(0, b"/x\0")).unwrap().is_empty());
    }

    #[test]
    fn empty_arguments_are_kept() {
        let b = block(3, b"/x\0\0a\0\0c\0ENV=1\0");
        assert_eq!(parse_procargs(&b).unwrap(), ["a", "", "c"]);
    }

    #[test]
    fn huge_command_lines_are_cut() {
        let mut tail = b"/x\0\0".to_vec();
        tail.extend(std::iter::repeat(b'a').take(MAX_ARGS_BYTES * 2));
        tail.extend_from_slice(b"\0b\0");
        let args = parse_procargs(&block(2, &tail)).unwrap();
        assert_eq!(args.len(), 1);
        assert_eq!(args[0].len(), MAX_ARGS_BYTES);
    }

    #[test]
    fn shell_quoting() {
        let args: Vec<String> = ["node", "a b", "it's", "", "--x=1"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        assert_eq!(shell_join(&args), "node 'a b' 'it'\\''s' '' --x=1");
    }

    #[test]
    fn ports_are_sorted_deduplicated_and_formatted() {
        let v4 = |port, a: [u8; 4], protocol| {
            let mut addr = [0u8; 16];
            addr[..4].copy_from_slice(&a);
            MrmShimPort {
                port,
                protocol,
                vflag: INI_IPV4,
                addr,
            }
        };
        let mut loopback6 = [0u8; 16];
        loopback6[15] = 1;
        let raw = [
            v4(8080, [127, 0, 0, 1], TCP),
            v4(53, [0, 0, 0, 0], 17),
            MrmShimPort {
                port: 53,
                protocol: 17,
                vflag: INI_IPV6,
                addr: [0; 16],
            },
            MrmShimPort {
                port: 3000,
                protocol: TCP,
                vflag: INI_IPV6,
                addr: loopback6,
            },
        ];
        let got: Vec<_> = collect_ports(&raw)
            .into_iter()
            .map(|p| format!("{} {} {}", p.port, p.is_tcp, p.address))
            .collect();
        assert_eq!(got, ["53 false *", "3000 true [::1]", "8080 true 127.0.0.1"]);
    }

    #[test]
    fn own_process_details_are_live() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let udp = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
        let pid = std::process::id() as i32;

        let ports = listening_ports(pid).unwrap();
        let tcp = listener.local_addr().unwrap().port();
        assert!(ports.contains(&ListeningPort {
            port: tcp,
            is_tcp: true,
            address: "127.0.0.1".into()
        }));
        let udp = udp.local_addr().unwrap().port();
        assert!(ports.iter().any(|p| p.port == udp && !p.is_tcp));

        let line = command_line(pid).unwrap();
        assert!(line.contains("macrammap_core"), "{line}");

        let chain = ancestors(pid);
        assert_eq!(chain[0].pid, std::os::unix::process::parent_id() as i32);
        assert_eq!(chain.last().unwrap().pid, 1);
        assert_eq!(chain.last().unwrap().name, "launchd");

        let details = collect_details(pid, &[pid]);
        assert_eq!((details.has_command, details.has_ports), (1, 1));
        assert!(details.port_count >= 2);
        assert_eq!(details.ancestor_count, chain.len());
        unsafe { free_details(details) };
    }

    #[test]
    fn other_users_processes_are_reported_as_unreadable() {
        if unsafe { crate::shim::mrm_shim_geteuid() } == 0 {
            return;
        }
        assert_eq!(command_line(1), None);
        assert_eq!(listening_ports(1), None);
    }
}
