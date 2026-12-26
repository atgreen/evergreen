// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The system calls under sockets.rs on Unix targets. On Linux sockets
//! block, and a nonblocking transfer passes MSG_DONTWAIT; only listeners
//! and connecting sockets are nonblocking. macOS honours MSG_DONTWAIT on
//! recv but not on send to a blocking socket, which then holds a fiber's
//! carrier until the peer reads, so there every socket is nonblocking and
//! a blocking operation waits for readiness first, as on Windows.
use super::failure;
use std::io::ErrorKind;
use std::net::SocketAddr;
use std::os::fd::{AsRawFd, FromRawFd};

/// A descriptor.
pub(in super::super) type Handle = i32;

/// Whether sockets are nonblocking. Where they block, a blocking
/// operation simply makes its call.
pub(super) const NONBLOCKING: bool = cfg!(target_os = "macos");

#[repr(C)]
struct PollFd {
    fd: i32,
    events: i16,
    revents: i16,
}

unsafe extern "C" {
    fn socket(domain: i32, kind: i32, protocol: i32) -> i32;
    fn setsockopt(fd: i32, level: i32, name: i32, value: *const u8, len: u32) -> i32;
    fn bind(fd: i32, address: *const u8, len: u32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn shutdown(fd: i32, how: i32) -> i32;
    fn poll(fds: *mut PollFd, count: std::ffi::c_ulong, timeout: i32) -> i32;
}

pub(super) const AF_INET: u16 = libc::AF_INET as u16;
pub(super) const AF_INET6: u16 = libc::AF_INET6 as u16;
pub(super) const SOCK_STREAM: i32 = libc::SOCK_STREAM;
pub(super) const SOCK_DGRAM: i32 = libc::SOCK_DGRAM;
const SHUT_RDWR: i32 = libc::SHUT_RDWR;
const POLLIN: i16 = libc::POLLIN;

/// Write a sockaddr's family field: BSD systems lead with the length.
pub(super) fn put_family(raw: &mut [u8], family: u16, len: u8) {
    #[cfg(target_os = "macos")]
    {
        raw[0] = len;
        raw[1] = family as u8;
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = len;
        raw[..2].copy_from_slice(&family.to_ne_bytes());
    }
}

/// The family of the sockaddr whose first two bytes are RAW.
pub(super) fn family(raw: [u8; 2]) -> u16 {
    if cfg!(target_os = "macos") { u16::from(raw[1]) } else { u16::from_ne_bytes(raw) }
}

pub(super) const EBADF: i32 = libc::EBADF;
pub(super) const EAFNOSUPPORT: i32 = libc::EAFNOSUPPORT;
pub(super) const EDOM: i32 = libc::EDOM;
#[cfg(test)]
pub(super) const EADDRINUSE: i32 = libc::EADDRINUSE;

/// The level and name of each operation 18 option code.
pub(super) const OPTIONS: [(i32, i32); 9] = [
    (libc::IPPROTO_TCP, libc::TCP_NODELAY),
    (libc::SOL_SOCKET, libc::SO_KEEPALIVE),
    (libc::SOL_SOCKET, libc::SO_REUSEADDR),
    (libc::SOL_SOCKET, libc::SO_BROADCAST),
    (libc::SOL_SOCKET, libc::SO_RCVTIMEO),
    (libc::SOL_SOCKET, libc::SO_SNDTIMEO),
    (libc::SOL_SOCKET, libc::SO_RCVBUF),
    (libc::SOL_SOCKET, libc::SO_SNDBUF),
    (libc::IPPROTO_IPV6, libc::IPV6_V6ONLY),
];
pub(super) const IPV6_ONLY: (i32, i32) = OPTIONS[8];

/// The descriptor of a socket or pipe.
pub(super) trait Raw {
    fn handle(&self) -> Handle;
}

impl<T: AsRawFd> Raw for T {
    fn handle(&self) -> Handle {
        self.as_raw_fd()
    }
}

/// Take ownership of a fresh descriptor.
pub(super) trait Adopt: FromRawFd {}
impl<T: FromRawFd> Adopt for T {}

pub(super) unsafe fn adopt<T: Adopt>(handle: Handle) -> T {
    unsafe { T::from_raw_fd(handle) }
}

fn os_failure() -> usize {
    failure(&std::io::Error::last_os_error())
}

/// A new socket, close-on-exec, nonblocking when asked.
#[cfg(not(target_os = "macos"))]
pub(super) fn new_socket(ipv6: bool, kind: i32, nonblocking: bool) -> Result<Handle, usize> {
    let domain = i32::from(if ipv6 { AF_INET6 } else { AF_INET });
    let flags = libc::SOCK_CLOEXEC | if nonblocking { libc::SOCK_NONBLOCK } else { 0 };
    match unsafe { socket(domain, kind | flags, 0) } {
        fd if fd < 0 => Err(os_failure()),
        fd => Ok(fd),
    }
}

/// Darwin has no socket type flags, and signals a write to a closed peer
/// unless the socket says not to.
#[cfg(target_os = "macos")]
pub(super) fn new_socket(ipv6: bool, kind: i32, nonblocking: bool) -> Result<Handle, usize> {
    let domain = i32::from(if ipv6 { AF_INET6 } else { AF_INET });
    let fd = unsafe { socket(domain, kind, 0) };
    if fd < 0 {
        return Err(os_failure());
    }
    let one = 1i32.to_ne_bytes();
    let ok = unsafe {
        libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) == 0
            && (!nonblocking || libc::fcntl(fd, libc::F_SETFL, libc::fcntl(fd, libc::F_GETFL) | libc::O_NONBLOCK) == 0)
            && setsockopt(fd, libc::SOL_SOCKET, libc::SO_NOSIGPIPE, one.as_ptr(), 4) == 0
    };
    if !ok {
        let error = os_failure();
        unsafe { libc::close(fd) };
        return Err(error);
    }
    Ok(fd)
}

pub(super) fn bind_to(handle: Handle, raw: &[u8], len: u32) -> Result<(), usize> {
    if unsafe { bind(handle, raw.as_ptr(), len) } == 0 {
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
    if unsafe { libc::connect(handle, raw.as_ptr().cast(), len) } == 0 {
        return Ok(true);
    }
    match std::io::Error::last_os_error().raw_os_error() {
        Some(libc::EINPROGRESS | libc::EINTR) => Ok(false),
        _ => Err(os_failure()),
    }
}

/// Shut both directions down, which wakes a thread blocked on the socket.
pub(super) fn shut(handle: Handle) {
    unsafe { shutdown(handle, SHUT_RDWR) };
}

/// Whether HANDLE becomes readable (or writable) within TIMEOUT
/// milliseconds, negative for none. An interrupted wait answers false.
pub(super) fn ready(handle: Handle, write: bool, timeout: i32) -> Result<bool, usize> {
    let events = if write { libc::POLLOUT } else { POLLIN };
    let mut fd = PollFd {
        fd: handle,
        events,
        revents: 0,
    };
    match unsafe { poll(&mut fd, 1, timeout) } {
        n if n > 0 => Ok(true),
        0 => Ok(false),
        _ if std::io::Error::last_os_error().kind() == ErrorKind::Interrupted => Ok(false),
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
    let mut value: i32 = 0;
    let mut size = std::mem::size_of::<i32>() as libc::socklen_t;
    let ptr = std::ptr::from_mut(&mut value).cast();
    if unsafe { libc::getsockopt(handle, level, name, ptr, &mut size) } == 0 {
        Ok(value)
    } else {
        Err(os_failure())
    }
}

/// Set a timeout option to US microseconds (0 for none).
pub(super) fn set_timeout(handle: Handle, (level, name): (i32, i32), us: u64) -> Result<(), usize> {
    let tv = libc::timeval {
        tv_sec: libc::time_t::try_from(us / 1_000_000)
            .map_err(|_| (-(EDOM as isize) as usize) << 1)?,
        tv_usec: (us % 1_000_000) as libc::suseconds_t,
    };
    let size = std::mem::size_of::<libc::timeval>() as libc::socklen_t;
    let ptr = std::ptr::from_ref(&tv).cast();
    if unsafe { libc::setsockopt(handle, level, name, ptr, size) } == 0 {
        Ok(())
    } else {
        Err(os_failure())
    }
}

/// A timeout option in microseconds, 0 for none.
pub(super) fn get_timeout(handle: Handle, (level, name): (i32, i32)) -> Result<u64, usize> {
    let mut tv: libc::timeval = unsafe { std::mem::zeroed() };
    let mut size = std::mem::size_of::<libc::timeval>() as libc::socklen_t;
    let ptr = std::ptr::from_mut(&mut tv).cast();
    if unsafe { libc::getsockopt(handle, level, name, ptr, &mut size) } != 0 {
        return Err(os_failure());
    }
    Ok((tv.tv_sec as u64) * 1_000_000 + tv.tv_usec as u64)
}

/// Read or write without waiting, whatever the socket's mode.
pub(super) fn transfer_now(
    handle: Handle,
    bytes: &mut [u8],
    write: bool,
) -> std::io::Result<usize> {
    let n = unsafe {
        if write {
            libc::send(
                handle,
                bytes.as_ptr().cast(),
                bytes.len(),
                libc::MSG_DONTWAIT | libc::MSG_NOSIGNAL,
            )
        } else {
            libc::recv(
                handle,
                bytes.as_mut_ptr().cast(),
                bytes.len(),
                libc::MSG_DONTWAIT,
            )
        }
    };
    if n >= 0 {
        Ok(n as usize)
    } else {
        Err(std::io::Error::last_os_error())
    }
}

/// Whether the pipe HANDLE is readable within TIMEOUT milliseconds.
pub(super) fn pipe_ready(handle: Handle, timeout: i32) -> Result<bool, usize> {
    ready(handle, false, timeout)
}

/// Operation 23 on a pipe, which has no per-call nonblocking flag: test
/// readiness without waiting, then read, or write at most PIPE_BUF octets,
/// which POSIX completes without blocking once the pipe is writable.
pub(super) fn pipe_transfer(fd: Handle, bytes: &mut [u8], write: bool) -> std::io::Result<usize> {
    match ready(fd, write, 0) {
        Ok(true) => {}
        Ok(false) => return Err(ErrorKind::WouldBlock.into()),
        Err(_) => return Err(std::io::Error::last_os_error()),
    }
    let n = unsafe {
        if write {
            libc::write(fd, bytes.as_ptr().cast(), bytes.len().min(libc::PIPE_BUF))
        } else {
            libc::read(fd, bytes.as_mut_ptr().cast(), bytes.len())
        }
    };
    if n >= 0 {
        Ok(n as usize)
    } else {
        Err(std::io::Error::last_os_error())
    }
}

/// Receive a datagram on D: its length and sender.
pub(super) fn receive_from(
    d: &std::net::UdpSocket,
    bytes: &mut [u8],
) -> std::io::Result<(usize, SocketAddr)> {
    d.recv_from(bytes)
}

/// The failure code for a getaddrinfo or getnameinfo result.
fn lookup_failure(code: i32) -> usize {
    let code = match code {
        libc::EAI_AGAIN => super::NAME_TRY_AGAIN,
        libc::EAI_FAIL => super::NAME_NO_RECOVERY,
        libc::EAI_SYSTEM => return os_failure(),
        libc::EAI_MEMORY => -(libc::ENOMEM as isize),
        _ => super::UNRESOLVED,
    };
    (code as usize) << 1
}

/// The addresses getaddrinfo finds for NAME and sockets of KIND, port 0.
pub(super) fn lookup(name: &std::ffi::CStr, kind: i32) -> Result<Vec<SocketAddr>, usize> {
    let mut hints: libc::addrinfo = unsafe { std::mem::zeroed() };
    hints.ai_socktype = kind;
    let mut list: *mut libc::addrinfo = std::ptr::null_mut();
    let code = unsafe { libc::getaddrinfo(name.as_ptr(), std::ptr::null(), &hints, &mut list) };
    if code != 0 {
        return Err(lookup_failure(code));
    }
    let mut addresses = Vec::new();
    let mut entry = list;
    while !entry.is_null() {
        let info = unsafe { &*entry };
        if let Some(address) = unsafe { super::socket_address(info.ai_addr.cast()) } {
            addresses.push(address);
        }
        entry = info.ai_next;
    }
    unsafe { libc::freeaddrinfo(list) };
    Ok(addresses)
}

/// The host name for the sockaddr RAW of length LEN.
pub(super) fn name_of(raw: &[u8], len: u32) -> Result<String, usize> {
    let mut name = [0u8; 1025];
    let code = unsafe {
        libc::getnameinfo(
            raw.as_ptr().cast(),
            len,
            name.as_mut_ptr().cast(),
            name.len() as _,
            std::ptr::null_mut(),
            0,
            libc::NI_NAMEREQD,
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
        libc::EINTR => 1,
        libc::EBADF | libc::ENOTSOCK => 2,
        libc::EPERM | libc::EACCES => 3,
        libc::EINVAL => 4,
        libc::ENOMEM => 5,
        libc::ENOBUFS => 6,
        libc::EPROTONOSUPPORT | libc::EPROTOTYPE | libc::ENOPROTOOPT => 7,
        libc::EAFNOSUPPORT | libc::ESOCKTNOSUPPORT => 8,
        libc::EOPNOTSUPP => 9,
        libc::EADDRINUSE => 10,
        libc::EADDRNOTAVAIL => 11,
        libc::ENETDOWN => 12,
        libc::ENETUNREACH => 13,
        libc::ENETRESET => 14,
        libc::ECONNABORTED | libc::EPIPE => 15,
        libc::ECONNRESET => 16,
        libc::ESHUTDOWN => 17,
        libc::ETIMEDOUT => 18,
        libc::EAGAIN => 19,
        libc::ECONNREFUSED => 20,
        libc::EHOSTDOWN => 21,
        libc::EHOSTUNREACH => 22,
        libc::ENOTCONN => 23,
        libc::EINPROGRESS | libc::EALREADY => 24,
        _ => return None,
    })
}
