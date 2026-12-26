// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The system calls under sockets.rs on Windows (Winsock 2).
//!
//! Winsock has no per-call nonblocking flag like MSG_DONTWAIT, and a
//! socket's mode is shared by every thread using it, so every socket stays
//! nonblocking. A blocking operation tries the call and waits for
//! readiness with WSAPoll between attempts (sockets::wait), in short
//! slices so a close or an interrupt ends the wait: shutting a socket down
//! does not reliably wake WSAPoll.
use super::failure;
use std::net::SocketAddr;
use std::os::windows::io::{AsRawSocket, FromRawSocket};
use std::sync::Once;

/// A SOCKET.
pub(in super::super) type Handle = usize;

/// Sockets never block; see the module comment.
pub(super) const NONBLOCKING: bool = true;

const INVALID_SOCKET: usize = !0;
const WSA_FLAG_OVERLAPPED: u32 = 0x01;
const WSA_FLAG_NO_HANDLE_INHERIT: u32 = 0x80;
const FIONBIO: i32 = 0x8004_667E_u32 as i32;
const SD_BOTH: i32 = 2;
const POLLRDNORM: i16 = 0x0100;
const POLLWRNORM: i16 = 0x0010;
const NI_NAMEREQD: i32 = 0x04;

pub(super) const AF_INET: u16 = 2;
pub(super) const AF_INET6: u16 = 23;
pub(super) const SOCK_STREAM: i32 = 1;
pub(super) const SOCK_DGRAM: i32 = 2;

const SOL_SOCKET: i32 = 0xffff;
const IPPROTO_TCP: i32 = 6;
const IPPROTO_IPV6: i32 = 41;

pub(super) const EBADF: i32 = 10009; // WSAEBADF
pub(super) const EAFNOSUPPORT: i32 = 10047; // WSAEAFNOSUPPORT
pub(super) const EDOM: i32 = 10022; // WSAEINVAL: no EDOM in Winsock
#[cfg(test)]
pub(super) const EADDRINUSE: i32 = 10048;
const WSAEWOULDBLOCK: i32 = 10035;
const WSAEINPROGRESS: i32 = 10036;
const WSATRY_AGAIN: i32 = 11002;
const WSANO_RECOVERY: i32 = 11003;
const WSA_NOT_ENOUGH_MEMORY: i32 = 8;

/// The level and name of each operation 18 option code.
pub(super) const OPTIONS: [(i32, i32); 9] = [
    (IPPROTO_TCP, 0x0001), // TCP_NODELAY
    (SOL_SOCKET, 0x0008),  // SO_KEEPALIVE
    (SOL_SOCKET, 0x0004),  // SO_REUSEADDR
    (SOL_SOCKET, 0x0020),  // SO_BROADCAST
    (SOL_SOCKET, 0x1006),  // SO_RCVTIMEO
    (SOL_SOCKET, 0x1005),  // SO_SNDTIMEO
    (SOL_SOCKET, 0x1002),  // SO_RCVBUF
    (SOL_SOCKET, 0x1001),  // SO_SNDBUF
    (IPPROTO_IPV6, 27),    // IPV6_V6ONLY
];
pub(super) const IPV6_ONLY: (i32, i32) = OPTIONS[8];

#[repr(C)]
struct PollFd {
    fd: usize,
    events: i16,
    revents: i16,
}

#[repr(C)]
struct AddrInfo {
    ai_flags: i32,
    ai_family: i32,
    ai_socktype: i32,
    ai_protocol: i32,
    ai_addrlen: usize,
    ai_canonname: *mut i8,
    ai_addr: *const u8,
    ai_next: *mut AddrInfo,
}

#[link(name = "ws2_32")]
unsafe extern "system" {
    fn WSAStartup(version: u16, data: *mut u8) -> i32;
    fn WSASocketW(
        af: i32,
        kind: i32,
        protocol: i32,
        info: *mut u8,
        group: u32,
        flags: u32,
    ) -> usize;
    fn ioctlsocket(s: usize, cmd: i32, arg: *mut u32) -> i32;
    fn bind(s: usize, address: *const u8, len: i32) -> i32;
    fn listen(s: usize, backlog: i32) -> i32;
    fn connect(s: usize, address: *const u8, len: i32) -> i32;
    fn shutdown(s: usize, how: i32) -> i32;
    fn setsockopt(s: usize, level: i32, name: i32, value: *const u8, len: i32) -> i32;
    fn getsockopt(s: usize, level: i32, name: i32, value: *mut u8, len: *mut i32) -> i32;
    fn recv(s: usize, buffer: *mut u8, len: i32, flags: i32) -> i32;
    fn recvfrom(
        s: usize,
        buffer: *mut u8,
        len: i32,
        flags: i32,
        from: *mut u8,
        from_len: *mut i32,
    ) -> i32;
    fn send(s: usize, buffer: *const u8, len: i32, flags: i32) -> i32;
    fn WSAPoll(fds: *mut PollFd, count: u32, timeout: i32) -> i32;
    fn WSAGetLastError() -> i32;
    fn getaddrinfo(
        node: *const i8,
        service: *const i8,
        hints: *const AddrInfo,
        out: *mut *mut AddrInfo,
    ) -> i32;
    fn freeaddrinfo(list: *mut AddrInfo);
    fn getnameinfo(
        address: *const u8,
        len: i32,
        host: *mut u8,
        host_len: u32,
        service: *mut u8,
        service_len: u32,
        flags: i32,
    ) -> i32;
}

/// Start Winsock once. std starts it for its own sockets, but a raw call
/// may come first.
fn init() {
    static START: Once = Once::new();
    START.call_once(|| {
        let mut data = [0u8; 512]; // WSADATA is 408 bytes on x64.
        unsafe { WSAStartup(0x0202, data.as_mut_ptr()) };
    });
}

fn os_failure() -> usize {
    failure(&std::io::Error::from_raw_os_error(unsafe {
        WSAGetLastError()
    }))
}

/// The SOCKET of a socket.
pub(super) trait Raw {
    fn handle(&self) -> Handle;
}

macro_rules! raw_socket {
    ($($t:ty),*) => {$(
        impl Raw for $t {
            fn handle(&self) -> Handle {
                self.as_raw_socket() as Handle
            }
        }
    )*};
}
raw_socket!(std::net::TcpListener, std::net::TcpStream, std::net::UdpSocket);

/// A pipe to a child process (process.rs): its HANDLE.
impl Raw for std::fs::File {
    fn handle(&self) -> Handle {
        use std::os::windows::io::AsRawHandle;
        self.as_raw_handle() as Handle
    }
}

/// Take ownership of a fresh SOCKET.
pub(super) trait Adopt: FromRawSocket {}
impl<T: FromRawSocket> Adopt for T {}

pub(super) unsafe fn adopt<T: Adopt>(handle: Handle) -> T {
    unsafe { T::from_raw_socket(handle as u64) }
}

/// Write a sockaddr's family field.
pub(super) fn put_family(raw: &mut [u8], family: u16, _len: u8) {
    raw[..2].copy_from_slice(&family.to_ne_bytes());
}

/// The family of the sockaddr whose first two bytes are RAW.
pub(super) fn family(raw: [u8; 2]) -> u16 {
    u16::from_ne_bytes(raw)
}

/// A new socket that no child process inherits. It is always nonblocking
/// (see the module comment), and an IPv6 socket also takes IPv4-mapped
/// addresses, as on Linux.
pub(super) fn new_socket(ipv6: bool, kind: i32, _nonblocking: bool) -> Result<Handle, usize> {
    init();
    let domain = i32::from(if ipv6 { AF_INET6 } else { AF_INET });
    let flags = WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT;
    let s = unsafe { WSASocketW(domain, kind, 0, std::ptr::null_mut(), 0, flags) };
    if s == INVALID_SOCKET {
        return Err(os_failure());
    }
    // Owned from here, so every exit closes it.
    let owned: std::net::UdpSocket = unsafe { adopt(s) };
    let mut on = 1u32;
    if unsafe { ioctlsocket(s, FIONBIO, &mut on) } != 0 {
        return Err(os_failure());
    }
    if ipv6 {
        set_int(s, IPV6_ONLY, 0)?;
    }
    std::mem::forget(owned);
    Ok(s)
}

pub(super) fn bind_to(handle: Handle, raw: &[u8], len: u32) -> Result<(), usize> {
    if unsafe { bind(handle, raw.as_ptr(), len as i32) } == 0 {
        Ok(())
    } else {
        Err(os_failure())
    }
}

pub(super) fn listen_on(handle: Handle, backlog: i32) -> Result<(), usize> {
    if unsafe { listen(handle, backlog) } == 0 {
        Ok(())
    } else {
        Err(os_failure())
    }
}

/// Start connecting a nonblocking socket. True once connected, false
/// while in progress.
pub(super) fn connect_to(handle: Handle, raw: &[u8], len: u32) -> Result<bool, usize> {
    if unsafe { connect(handle, raw.as_ptr(), len as i32) } == 0 {
        return Ok(true);
    }
    match unsafe { WSAGetLastError() } {
        WSAEWOULDBLOCK | WSAEINPROGRESS => Ok(false),
        _ => Err(os_failure()),
    }
}

/// Shut both directions down. A waiting thread notices the close itself.
pub(super) fn shut(handle: Handle) {
    unsafe { shutdown(handle, SD_BOTH) };
}

/// Whether HANDLE becomes readable (or writable) within TIMEOUT
/// milliseconds, negative for none. An error or hangup counts as ready,
/// so the next call reports it.
pub(super) fn ready(handle: Handle, write: bool, timeout: i32) -> Result<bool, usize> {
    let events = if write { POLLWRNORM } else { POLLRDNORM };
    let mut fd = PollFd {
        fd: handle,
        events,
        revents: 0,
    };
    match unsafe { WSAPoll(&mut fd, 1, timeout) } {
        n if n > 0 => Ok(true),
        0 => Ok(false),
        _ => Err(os_failure()),
    }
}

pub(super) fn set_int(handle: Handle, (level, name): (i32, i32), value: i32) -> Result<(), usize> {
    let ptr = std::ptr::from_ref(&value).cast();
    if unsafe { setsockopt(handle, level, name, ptr, 4) } == 0 {
        Ok(())
    } else {
        Err(os_failure())
    }
}

pub(super) fn get_int(handle: Handle, (level, name): (i32, i32)) -> Result<i32, usize> {
    // Some options answer a single byte, which a zeroed i32 reads right.
    let mut value: i32 = 0;
    let mut size = 4;
    let ptr = std::ptr::from_mut(&mut value).cast();
    if unsafe { getsockopt(handle, level, name, ptr, &mut size) } == 0 {
        Ok(value)
    } else {
        Err(os_failure())
    }
}

/// Set a timeout option to US microseconds (0 for none). Winsock keeps
/// milliseconds, so round up: a short timeout must not become none.
pub(super) fn set_timeout(handle: Handle, option: (i32, i32), us: u64) -> Result<(), usize> {
    let ms = i32::try_from(us.div_ceil(1000)).map_err(|_| (-(EDOM as isize) as usize) << 1)?;
    set_int(handle, option, ms)
}

/// A timeout option in microseconds, 0 for none.
pub(super) fn get_timeout(handle: Handle, option: (i32, i32)) -> Result<u64, usize> {
    Ok(u64::from(get_int(handle, option)? as u32) * 1000)
}

/// Read or write without waiting: the socket is nonblocking.
pub(super) fn transfer_now(
    handle: Handle,
    bytes: &mut [u8],
    write: bool,
) -> std::io::Result<usize> {
    let len = i32::try_from(bytes.len()).unwrap_or(i32::MAX);
    let n = unsafe {
        if write {
            send(handle, bytes.as_ptr(), len, 0)
        } else {
            recv(handle, bytes.as_mut_ptr(), len, 0)
        }
    };
    if n >= 0 {
        Ok(n as usize)
    } else {
        Err(std::io::Error::from_raw_os_error(unsafe {
            WSAGetLastError()
        }))
    }
}

/// Receive a datagram on D and answer its length and sender, as Linux
/// does. A datagram longer than BYTES fills it and the rest is lost
/// (WSAEMSGSIZE). A connected socket learns of an ICMP port unreachable
/// as WSAECONNRESET, which Linux reports as ECONNREFUSED.
pub(super) fn receive_from(
    d: &std::net::UdpSocket,
    bytes: &mut [u8],
) -> std::io::Result<(usize, SocketAddr)> {
    let mut from = [0u8; 28];
    let mut from_len = from.len() as i32;
    let len = i32::try_from(bytes.len()).unwrap_or(i32::MAX);
    let n = unsafe {
        recvfrom(
            d.handle(),
            bytes.as_mut_ptr(),
            len,
            0,
            from.as_mut_ptr(),
            &mut from_len,
        )
    };
    let count = match n {
        n if n >= 0 => n as usize,
        _ => match unsafe { WSAGetLastError() } {
            10040 => bytes.len(),
            10054 => return Err(std::io::Error::from_raw_os_error(10061)),
            e => return Err(std::io::Error::from_raw_os_error(e)),
        },
    };
    let sender = unsafe { super::socket_address(from.as_ptr()) };
    sender
        .map(|s| (count, s))
        .ok_or_else(|| std::io::ErrorKind::InvalidData.into())
}

/// Whether the pipe HANDLE has data to read, or has reached end of file,
/// within TIMEOUT milliseconds (negative for none). WSAPoll and AFD take
/// only sockets, so poll the pipe with PeekNamedPipe.
pub(super) fn pipe_ready(handle: Handle, timeout: i32) -> Result<bool, usize> {
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn PeekNamedPipe(
            pipe: *mut std::ffi::c_void,
            buffer: *mut u8,
            size: u32,
            read: *mut u32,
            available: *mut u32,
            left: *mut u32,
        ) -> i32;
    }
    let start = std::time::Instant::now();
    loop {
        let mut available = 0;
        let peeked = unsafe {
            PeekNamedPipe(
                handle as *mut _,
                std::ptr::null_mut(),
                0,
                std::ptr::null_mut(),
                &mut available,
                std::ptr::null_mut(),
            )
        };
        // A closed write end (ERROR_BROKEN_PIPE) reads as end of file.
        if peeked == 0 || available > 0 {
            return Ok(true);
        }
        let spent = start.elapsed().as_millis();
        if timeout >= 0 && spent >= timeout as u128 {
            return Ok(false);
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
}

/// The failure code for a getaddrinfo or getnameinfo result.
fn lookup_failure(code: i32) -> usize {
    let code = match code {
        WSATRY_AGAIN => super::NAME_TRY_AGAIN,
        WSANO_RECOVERY => super::NAME_NO_RECOVERY,
        WSA_NOT_ENOUGH_MEMORY => -(WSA_NOT_ENOUGH_MEMORY as isize),
        _ => super::UNRESOLVED,
    };
    (code as usize) << 1
}

/// The addresses getaddrinfo finds for NAME and sockets of KIND, port 0.
pub(super) fn lookup(name: &std::ffi::CStr, kind: i32) -> Result<Vec<SocketAddr>, usize> {
    init();
    let mut hints: AddrInfo = unsafe { std::mem::zeroed() };
    hints.ai_socktype = kind;
    let mut list: *mut AddrInfo = std::ptr::null_mut();
    let code = unsafe { getaddrinfo(name.as_ptr(), std::ptr::null(), &hints, &mut list) };
    if code != 0 {
        return Err(lookup_failure(code));
    }
    let mut addresses = Vec::new();
    let mut entry = list;
    while !entry.is_null() {
        let info = unsafe { &*entry };
        if let Some(address) = unsafe { super::socket_address(info.ai_addr) } {
            addresses.push(address);
        }
        entry = info.ai_next;
    }
    unsafe { freeaddrinfo(list) };
    Ok(addresses)
}

/// The host name for the sockaddr RAW of length LEN.
pub(super) fn name_of(raw: &[u8], len: u32) -> Result<String, usize> {
    init();
    let mut name = [0u8; 1025];
    let code = unsafe {
        getnameinfo(
            raw.as_ptr(),
            len as i32,
            name.as_mut_ptr(),
            name.len() as u32,
            std::ptr::null_mut(),
            0,
            NI_NAMEREQD,
        )
    };
    if code != 0 {
        return Err(lookup_failure(code));
    }
    let end = name.iter().position(|&b| b == 0).unwrap_or(name.len());
    Ok(String::from_utf8_lossy(&name[..end]).into_owned())
}

/// The index of ERRNO's keyword in +ERROR-KINDS+, when this table knows it.
pub(super) fn error_kind(errno: i32) -> Option<usize> {
    Some(match errno {
        10004 => 1,                 // WSAEINTR
        10009 | 10038 => 2,         // WSAEBADF, WSAENOTSOCK
        10013 | 5 => 3,             // WSAEACCES, ERROR_ACCESS_DENIED
        10022 => 4,                 // WSAEINVAL
        8 | 14 => 5,                // not enough memory
        10055 => 6,                 // WSAENOBUFS
        10041..=10043 => 7,         // WSAEPROTOTYPE, WSAENOPROTOOPT, WSAEPROTONOSUPPORT
        10044 | 10046 | 10047 => 8, // WSAESOCKTNOSUPPORT, WSAEPFNOSUPPORT, WSAEAFNOSUPPORT
        10045 => 9,                 // WSAEOPNOTSUPP
        10048 => 10,                // WSAEADDRINUSE
        10049 => 11,                // WSAEADDRNOTAVAIL
        10050 => 12,                // WSAENETDOWN
        10051 => 13,                // WSAENETUNREACH
        10052 => 14,                // WSAENETRESET
        10053 => 15,                // WSAECONNABORTED
        10054 => 16,                // WSAECONNRESET
        10058 => 17,                // WSAESHUTDOWN
        10060 => 18,                // WSAETIMEDOUT
        10035 => 19,                // WSAEWOULDBLOCK
        10061 => 20,                // WSAECONNREFUSED
        10064 => 21,                // WSAEHOSTDOWN
        10065 => 22,                // WSAEHOSTUNREACH
        10057 => 23,                // WSAENOTCONN
        10036 | 10037 => 24,        // WSAEINPROGRESS, WSAEALREADY
        _ => return None,
    })
}
