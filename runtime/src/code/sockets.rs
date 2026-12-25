// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! TCP sockets for EGCL-PRIM:SOCKET-OPERATION (runtime mode 36), the
//! primitive under lisp/sockets.lisp. Lisp builds octet streams and
//! conditions; this module only moves bytes between Lisp octet vectors
//! and descriptors, so it neither allocates Lisp objects nor calls Lisp
//! (except operation 10, which allocates one string).
//!
//! Listeners and connections share one process-wide table of handles.
//! Handles are fixnums that are never reused, so a closed or saved handle
//! misses instead of reaching a recycled descriptor. A blocking call works
//! on its own reference to the socket and does not hold the table lock.
//!
//! The first argument selects the operation:
//!
//! | op | arguments                          | result                         |
//! |----|------------------------------------|--------------------------------|
//! | 0  | host port timeout-ms               | connection                     |
//! | 1  | host port backlog reuse-address    | listener                       |
//! | 2  | listener                           | connection (blocks)            |
//! | 3  | handle                             | T, or NIL when already closed  |
//! | 4  | connection octets start end        | START + count, START at EOF    |
//! | 5  | connection octets start end        | END, after writing everything  |
//! | 6  | connection [timeout-ms]            | receive timeout in ms or NIL   |
//! | 7  | handle timeout-ms                  | T when readable                |
//! | 8  | handle octets                      | local address                  |
//! | 9  | connection octets                  | peer address                   |
//! | 10 | errno                              | the OS description, a string   |
//! | 11 | handle                             | descriptor                     |
//! | 12 | errno                              | error kind index (see below)   |
//! | 13 | ipv6-p                             | unbound datagram socket        |
//! | 14 | datagram host port                 | T, after binding               |
//! | 15 | datagram host port                 | T, after connecting            |
//! | 16 | datagram octets start end host port| count sent                     |
//! | 17 | datagram octets start end from     | START + count received         |
//! | 18 | handle option [value]              | the option's value             |
//! | 19 | octets                             | host name, a string            |
//! | 20 | host octets                        | number of addresses            |
//! | 21 | handle direction delay-us          | descriptor, after arming a park|
//! | 22 | descriptor direction               | NIL, after the fiber resumes   |
//! | 23 | connection octets start end write  | START + count, or WOULD-BLOCK  |
//! | 24 | host port datagram-p               | lookup ticket                  |
//! | 25 | ticket                             | address count, or NIL (parked) |
//! | 26 | ticket index                       | connection, connecting         |
//! | 27 | connection                         | true when connected            |
//! | 28 | ticket                             | NIL, after releasing it        |
//! | 29 | ticket octets                      | number of addresses            |
//!
//! Operations 24-29 connect and resolve names without pinning a carrier.
//! Operation 24 starts a lookup of HOST on the blocking pool
//! (blocking.rs) and answers a ticket, or [`CANNOT_PARK`] for a thread
//! running alone, which uses operations 0 and 20 instead. A numeric host
//! needs no worker. Operation 25 answers the number of addresses found,
//! or a failure code, once the lookup is done; until then it arms the
//! caller's park and answers NIL. Operation 26 starts a nonblocking
//! connect to the INDEXth address and answers the connection; operation
//! 27 answers a true value once it has connected, after which it blocks as usual,
//! or the connect's failure, or [`WOULD_BLOCK`] while it is in progress
//! (the caller parks on it for writing). Operation 29 fills OCTETS with
//! the addresses as operation 20 does. Operation 28 releases the ticket
//! and its addresses; call it however the caller finishes.
//!
//! Operations 1, 14, 15, 16 and 19 resolve a name inside the operation.
//! A caller that can park gets [`PARKED`] while the lookup runs on the
//! pool; repeating the same operation collects it. Operation 30 (no
//! arguments) forgets the caller's pending lookup, if any; call it once
//! the repeated operation is done, however it ends.
//!
//! Operation 32 (handle direction) registers a descriptor without arming
//! a park, so one park can wait for any of several sockets: register all
//! but one with operation 32, then arm with operation 21 on the last,
//! immediately before yielding. An event on an earlier descriptor leaves a
//! mark that operation 21 finds, so it is not lost (netpoll.rs). It
//! answers the descriptor for operation 22, or [`CANNOT_PARK`].
//!
//! Operation 31 (no arguments) answers how many parked waits the runtime
//! still holds: poller registrations, pool tickets, lookups and pending
//! in-operation lookups. Tests check that it returns to zero.
//!
//! Operations 21-23 make socket waits park (netpoll.rs), as OpenJDK's
//! NioSocketImpl does for virtual threads: a fiber gives its carrier
//! back, and a thread waits holding no lock. Operation 23 reads or
//! writes without waiting (MSG_DONTWAIT), answering [`WOULD_BLOCK`] when
//! the connection is not ready and START + count otherwise (START at end
//! of file; a write may be partial). Operation 21 then registers the
//! descriptor with the poller for DIRECTION (0 to read, 1 to write), arms
//! the fiber's deadline (DELAY-US microseconds, or NIL for none) and
//! requests its park at the next poll. It answers the descriptor, which
//! the caller passes to operation 22 once it resumes, however it was
//! woken. Both answer [`CANNOT_PARK`] for a thread running alone or a
//! target without a poller; the caller then uses the blocking operations
//! 2, 4, 5 and 7. On a pipe, operation 23 tests readiness first and writes
//! at most PIPE_BUF octets, so it cannot block either.
//!
//! Operation 1 takes an optional fifth argument, IPV6_V6ONLY for the
//! listener. Operation 2 takes an optional second argument: NIL accepts
//! without waiting and answers NIL when no connection is pending.
//!
//! Pipes to child processes (process.rs) share the table: operations 3,
//! 4, 5, 7 and 11 accept them.
//!
//! A timeout of NIL means none. Operation 6 with 0 clears the timeout;
//! operation 7 waits indefinitely for a negative timeout and polls for 0.
//! An address fills the first 4 (IPv4) or 16 (IPv6) octets and returns
//! PORT * 32 + LENGTH. Failures return a negative fixnum: -errno, or
//! [`UNRESOLVED`] for a host that did not resolve, [`NAME_TRY_AGAIN`] or
//! [`NAME_NO_RECOVERY`] for a lookup that failed for now or for good, or
//! [`TIMED_OUT`] when a receive, send or connect timeout expired. A handle
//! that is closed, unknown or of the wrong kind fails with EBADF.
//!
//! Operation 12 classifies an errno as the index of its keyword in
//! `+ERROR-KINDS+` in lisp/sockets.lisp, using the target's own errno
//! values. Operation 16 sends to HOST and PORT, or to the connected peer
//! when HOST is NIL. Operation 17 also writes the sender into FROM, an
//! octet vector of at least 19 elements: the address in octets 0-15, the
//! port in 16-17 (big-endian) and the address length in 18. Operation 20
//! fills OCTETS with 17-octet records, an address length (4 or 16) and
//! the address, as many as fit.
//!
//! Operation 18 options, by code: 0 TCP_NODELAY, 1 SO_KEEPALIVE,
//! 2 SO_REUSEADDR, 3 SO_BROADCAST, 4 SO_RCVTIMEO, 5 SO_SNDTIMEO,
//! 6 SO_RCVBUF, 7 SO_SNDBUF, 8 IPV6_V6ONLY. Flags take and return NIL or
//! T, timeouts microseconds or NIL (none), and buffer sizes bytes.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::collections::HashMap;
use std::io::{ErrorKind, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::os::fd::{AsRawFd, FromRawFd, RawFd};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

/// A host that did not resolve carries no errno.
const UNRESOLVED: isize = -65536;
/// A receive or connect timeout expired.
const TIMED_OUT: isize = -65537;
/// A wait deferred to the thread's next park. Yield, then ask again.
const DEFERRED: isize = -65538;
/// A name lookup that failed for now (EAI_AGAIN).
const NAME_TRY_AGAIN: isize = -65539;
/// A name lookup that failed for good (EAI_FAIL).
const NAME_NO_RECOVERY: isize = -65540;
/// A fiber's nonblocking transfer found the connection not ready.
const WOULD_BLOCK: isize = -65541;
/// The caller cannot park: a thread running alone, a pipe for a
/// nonblocking transfer, or a target without a poller.
const CANNOT_PARK: isize = -65542;
/// A lookup inside the operation is running on the blocking pool and the
/// caller is armed to park: yield, then repeat the same operation.
const PARKED: isize = -65543;
/// The longest a blocking wait goes without checking for interrupts.
const INTERRUPT_SLICE_MS: i32 = 20;
/// A handle that is closed, unknown or of the wrong kind.
const CLOSED: usize = (-9isize as usize) << 1; // EBADF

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

// Linux values, shared by every EGCL target architecture.
const AF_INET: u16 = 2;
const AF_INET6: u16 = 10;
const SOCK_STREAM: i32 = 1;
const SOCK_NONBLOCK: i32 = 0o4000;
const SOCK_CLOEXEC: i32 = 0o2000000;
const SOL_SOCKET: i32 = 1;
const SO_REUSEADDR: i32 = 2;
const SHUT_RDWR: i32 = 2;
const POLLIN: i16 = 1;

enum Socket {
    Listener(TcpListener),
    Connection(TcpStream),
    /// A UDP socket, and whether it is IPv6.
    Datagram(UdpSocket, bool),
    /// One end of a pipe to a child process (process.rs). Reads, writes,
    /// waits, close and the descriptor work as for a connection.
    Pipe(std::fs::File),
}

impl Socket {
    fn fd(&self) -> RawFd {
        match self {
            Self::Listener(l) => l.as_raw_fd(),
            Self::Connection(c) => c.as_raw_fd(),
            Self::Datagram(d, _) => d.as_raw_fd(),
            Self::Pipe(p) => p.as_raw_fd(),
        }
    }
}

/// Register the parent's end of a pipe, as a handle operations 3, 4, 5,
/// 7 and 11 accept.
pub(super) fn register_pipe(pipe: std::fs::File) -> usize {
    register(Socket::Pipe(pipe))
}

#[derive(Default)]
struct Table {
    next: usize,
    open: HashMap<usize, Arc<Socket>>,
}

/// Lookups the blocking pool runs for operations that resolve inside
/// themselves, by caller: what was asked, and the ticket.
fn pending() -> MutexGuard<'static, HashMap<usize, (String, u64)>> {
    static PENDING: OnceLock<Mutex<HashMap<usize, (String, u64)>>> = OnceLock::new();
    PENDING.get_or_init(Default::default).lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Run JOB, a call that can block, for the request KEY. A caller that
/// cannot park runs it now. Otherwise the first call submits it to the
/// pool, arms the caller's park and answers None; the caller repeats the
/// operation, and the call with the same KEY collects the result.
unsafe fn parked<T: Send + 'static>(
    exec: &mut Execution,
    key: String,
    job: impl FnOnce() -> T + Send + 'static,
) -> Option<T> {
    if !unsafe { super::team::can_park(exec) } {
        return Some(job());
    }
    let id = exec.thread_id;
    let mut pending = pending();
    let ticket = match pending.get(&id).cloned() {
        Some((asked, ticket)) if asked == key => ticket,
        stale => {
            if let Some((_, ticket)) = stale {
                super::blocking::release(ticket);
            }
            let ticket = super::blocking::submit(job);
            pending.insert(id, (key, ticket));
            ticket
        }
    };
    let park = || unsafe { super::team::io_park(exec, None) };
    match super::blocking::poll::<T>(ticket, park) {
        super::blocking::Polled::Ready(value) => {
            pending.remove(&id);
            Some(value)
        }
        super::blocking::Polled::Parked => None,
        // Released by another path: the repeat submits it again.
        super::blocking::Polled::Missing => {
            pending.remove(&id);
            None
        }
    }
}

/// `resolve`, parked as `parked` describes. A numeric host needs no pool.
unsafe fn resolve_parked(
    exec: &mut Execution,
    host: &str,
    port: u16,
    kind: i32,
) -> Option<Result<Vec<SocketAddr>, usize>> {
    if host.parse::<IpAddr>().is_ok() {
        return Some(resolve(host, port, kind));
    }
    let owned = host.to_owned();
    unsafe { parked(exec, format!("{kind} {port} {host}"), move || resolve(&owned, port, kind)) }
}

/// The host name of IP, as operation 19 answers it.
fn reverse(ip: IpAddr) -> Result<String, usize> {
    let (raw, len) = sockaddr(SocketAddr::new(ip, 0));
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

/// Resolved addresses by lookup ticket (operations 24-29).
fn lookups() -> MutexGuard<'static, HashMap<u64, Vec<SocketAddr>>> {
    static LOOKUPS: OnceLock<Mutex<HashMap<u64, Vec<SocketAddr>>>> = OnceLock::new();
    LOOKUPS.get_or_init(Default::default).lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Operation 23 on a pipe, which has no per-call nonblocking flag: test
/// readiness without waiting, then read, or write at most PIPE_BUF octets,
/// which POSIX completes without blocking once the pipe is writable.
fn pipe_transfer(fd: RawFd, bytes: &mut [u8], start: usize, write: bool) -> usize {
    let mut ready = PollFd { fd, events: if write { libc::POLLOUT } else { POLLIN }, revents: 0 };
    loop {
        match unsafe { poll(&mut ready, 1, 0) } {
            0 => return (WOULD_BLOCK as usize) << 1,
            n if n > 0 => break,
            _ if std::io::Error::last_os_error().kind() == ErrorKind::Interrupted => {}
            _ => return os_failure(),
        }
    }
    loop {
        let n = unsafe {
            if write {
                libc::write(fd, bytes.as_ptr().cast(), bytes.len().min(libc::PIPE_BUF))
            } else {
                libc::read(fd, bytes.as_mut_ptr().cast(), bytes.len())
            }
        };
        if n >= 0 {
            return (start + n as usize) << 1;
        }
        let e = std::io::Error::last_os_error();
        match e.kind() {
            ErrorKind::Interrupted => {}
            ErrorKind::WouldBlock => return (WOULD_BLOCK as usize) << 1,
            _ => return failure(&e),
        }
    }
}

/// Fill OUT with 17-octet records, an address length (4 or 16) and the
/// address, as many as fit. Answer how many.
fn address_records(addresses: &[SocketAddr], out: &mut [u8]) -> usize {
    let mut count = 0;
    for (address, record) in addresses.iter().zip(out.chunks_exact_mut(17)) {
        let ip: Vec<u8> = match address.ip() {
            IpAddr::V4(ip) => ip.octets().to_vec(),
            IpAddr::V6(ip) => ip.octets().to_vec(),
        };
        record[0] = ip.len() as u8;
        record[1..=ip.len()].copy_from_slice(&ip);
        count += 1;
    }
    count
}

/// Start a nonblocking connect to ADDRESS. The stream stays nonblocking
/// until `finish_connect` sees it connected.
fn start_connect(address: SocketAddr) -> Result<TcpStream, usize> {
    let domain = if address.is_ipv4() { AF_INET } else { AF_INET6 };
    let fd = unsafe { socket(i32::from(domain), SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(os_failure());
    }
    // SAFETY: a fresh descriptor this stream now owns.
    let stream = unsafe { TcpStream::from_raw_fd(fd) };
    let (raw, len) = sockaddr(address);
    if unsafe { libc::connect(fd, raw.as_ptr().cast(), len) } == 0 {
        stream.set_nonblocking(false).map_err(|e| failure(&e))?;
        return Ok(stream);
    }
    match std::io::Error::last_os_error().raw_os_error() {
        Some(libc::EINPROGRESS | libc::EINTR) => Ok(stream),
        _ => Err(os_failure()),
    }
}

/// T once STREAM's connect has completed, after making it blocking again,
/// WOULD_BLOCK while it is in progress, or the connect's failure.
fn finish_connect(stream: &TcpStream) -> Result<bool, usize> {
    let mut fd = PollFd { fd: stream.as_raw_fd(), events: libc::POLLOUT, revents: 0 };
    if unsafe { poll(&mut fd, 1, 0) } == 0 {
        return Ok(false);
    }
    match stream.take_error() {
        Ok(None) => stream.set_nonblocking(false).map(|()| true).map_err(|e| failure(&e)),
        Ok(Some(e)) | Err(e) => Err(failure(&e)),
    }
}

fn table() -> MutexGuard<'static, Table> {
    static TABLE: OnceLock<Mutex<Table>> = OnceLock::new();
    TABLE
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}

fn register(socket: Socket) -> usize {
    let mut table = table();
    table.next += 1;
    let id = table.next;
    table.open.insert(id, Arc::new(socket));
    id << 1
}

/// Remove a pipe from the table and return it, for tests.
#[cfg(test)]
pub(super) fn take_pipe(handle: usize) -> Option<std::fs::File> {
    let socket = table().open.remove(&(handle >> 1))?;
    match Arc::try_unwrap(socket) {
        Ok(Socket::Pipe(file)) => Some(file),
        _ => None,
    }
}

fn lookup(handle: usize) -> Option<Arc<Socket>> {
    (handle & 1 == 0)
        .then(|| table().open.get(&(handle >> 1)).cloned())
        .flatten()
}

fn failure(e: &std::io::Error) -> usize {
    let code = match (e.kind(), e.raw_os_error()) {
        (ErrorKind::WouldBlock | ErrorKind::TimedOut, _) => TIMED_OUT,
        (_, Some(errno)) => -(errno as isize),
        (_, None) => UNRESOLVED,
    };
    (code as usize) << 1
}

fn os_failure() -> usize {
    failure(&std::io::Error::last_os_error())
}

fn milliseconds(exec: &Execution, v: usize) -> Option<Option<Duration>> {
    if v == exec.nil {
        Some(None)
    } else if v & 1 == 0 && (v as isize) > 0 {
        Some(Some(Duration::from_millis((v >> 1) as u64)))
    } else {
        None
    }
}

/// ADDRESS as a sockaddr_in or sockaddr_in6, and its length.
fn sockaddr(address: SocketAddr) -> ([u8; 28], u32) {
    let mut raw = [0u8; 28];
    let len = match address {
        SocketAddr::V4(a) => {
            raw[..2].copy_from_slice(&AF_INET.to_ne_bytes());
            raw[2..4].copy_from_slice(&a.port().to_be_bytes());
            raw[4..8].copy_from_slice(&a.ip().octets());
            16
        }
        SocketAddr::V6(a) => {
            raw[..2].copy_from_slice(&AF_INET6.to_ne_bytes());
            raw[2..4].copy_from_slice(&a.port().to_be_bytes());
            raw[4..8].copy_from_slice(&a.flowinfo().to_ne_bytes());
            raw[8..24].copy_from_slice(&a.ip().octets());
            raw[24..28].copy_from_slice(&a.scope_id().to_ne_bytes());
            28
        }
    };
    (raw, len)
}

/// The socket address in a sockaddr from getaddrinfo, or None for
/// another family.
unsafe fn socket_address(raw: *const libc::sockaddr) -> Option<SocketAddr> {
    match i32::from(unsafe { (*raw).sa_family }) {
        libc::AF_INET => {
            let a = unsafe { &*raw.cast::<libc::sockaddr_in>() };
            let ip = Ipv4Addr::from(u32::from_be(a.sin_addr.s_addr));
            Some(SocketAddr::new(IpAddr::V4(ip), u16::from_be(a.sin_port)))
        }
        libc::AF_INET6 => {
            let a = unsafe { &*raw.cast::<libc::sockaddr_in6>() };
            Some(SocketAddr::V6(std::net::SocketAddrV6::new(
                Ipv6Addr::from(a.sin6_addr.s6_addr),
                u16::from_be(a.sin6_port),
                a.sin6_flowinfo,
                a.sin6_scope_id,
            )))
        }
        _ => None,
    }
}

/// The failure code for a getaddrinfo or getnameinfo result.
fn lookup_failure(code: i32) -> usize {
    let code = match code {
        libc::EAI_AGAIN => NAME_TRY_AGAIN,
        libc::EAI_FAIL => NAME_NO_RECOVERY,
        libc::EAI_SYSTEM => return os_failure(),
        libc::EAI_MEMORY => -(libc::ENOMEM as isize),
        _ => UNRESOLVED,
    };
    (code as usize) << 1
}

/// The addresses of HOST for sockets of KIND, in resolver order. Unlike
/// std's lookup this keeps the reason a lookup failed.
fn resolve(host: &str, port: u16, kind: i32) -> Result<Vec<SocketAddr>, usize> {
    let Ok(name) = std::ffi::CString::new(host) else {
        return Err((UNRESOLVED as usize) << 1);
    };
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
        if let Some(mut address) = unsafe { socket_address(info.ai_addr) } {
            address.set_port(port);
            if !addresses.contains(&address) {
                addresses.push(address);
            }
        }
        entry = info.ai_next;
    }
    unsafe { libc::freeaddrinfo(list) };
    if addresses.is_empty() {
        Err((UNRESOLVED as usize) << 1)
    } else {
        Ok(addresses)
    }
}

/// The first address of HOST that a datagram socket of the given family
/// can use. An IPv6 socket reaches an IPv4 host through its mapped
/// address, which the OS refuses when the socket is IPv6-only.
#[cfg(test)]
fn datagram_address(host: &str, port: u16, ipv6: bool) -> Result<SocketAddr, usize> {
    pick_datagram(resolve(host, port, libc::SOCK_DGRAM)?, port, ipv6)
}

/// The address of ADDRESSES that a datagram socket of the given family
/// can use, as `datagram_address` chooses it.
fn pick_datagram(addresses: Vec<SocketAddr>, port: u16, ipv6: bool) -> Result<SocketAddr, usize> {
    match addresses.iter().find(|a| a.is_ipv6() == ipv6) {
        Some(&address) => Ok(address),
        None => match addresses[0] {
            SocketAddr::V4(a) if ipv6 => {
                Ok(SocketAddr::new(IpAddr::V6(a.ip().to_ipv6_mapped()), port))
            }
            _ => Err((-(libc::EAFNOSUPPORT as isize) as usize) << 1),
        },
    }
}

/// A bound, listening socket. std binds with SO_REUSEADDR and a fixed
/// backlog, so the listener is created here to honour both requests,
/// and IPV6_V6ONLY when given. The listener does not block, so an accept
/// can decline to wait; see [`accept`].
fn listener(
    address: SocketAddr,
    backlog: i32,
    reuse: bool,
    ipv6_only: Option<bool>,
) -> Result<TcpListener, usize> {
    let (raw, len) = sockaddr(address);
    let domain = i32::from(if address.is_ipv4() { AF_INET } else { AF_INET6 });
    let fd = unsafe { socket(domain, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(os_failure());
    }
    // The listener owns the descriptor from here, so every exit closes it.
    let owned = unsafe { TcpListener::from_raw_fd(fd) };
    let flag = i32::from(reuse).to_ne_bytes();
    if unsafe { setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, flag.as_ptr(), 4) } != 0 {
        return Err(os_failure());
    }
    if let (Some(only), true) = (ipv6_only, address.is_ipv6()) {
        set_int(fd, libc::IPPROTO_IPV6, libc::IPV6_V6ONLY, i32::from(only))?;
    }
    if unsafe { bind(fd, raw.as_ptr(), len) } != 0 || unsafe { listen(fd, backlog) } != 0 {
        return Err(os_failure());
    }
    Ok(owned)
}

/// Accept a connection on L. Without WAIT, answer None when none is
/// pending. The listener does not block, so a waiting accept polls; a
/// close shuts the listener down, which ends the poll.
fn accept(l: &TcpListener, wait: bool) -> std::io::Result<Option<TcpStream>> {
    loop {
        match l.accept() {
            Ok((stream, _)) => {
                stream.set_nonblocking(false)?;
                return Ok(Some(stream));
            }
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) if e.kind() == ErrorKind::WouldBlock && !wait => return Ok(None),
            Err(e) if e.kind() == ErrorKind::WouldBlock => {
                let mut fd = PollFd {
                    fd: l.as_raw_fd(),
                    events: POLLIN,
                    revents: 0,
                };
                if unsafe { poll(&mut fd, 1, -1) } < 0 {
                    let e = std::io::Error::last_os_error();
                    if e.kind() != ErrorKind::Interrupted {
                        return Err(e);
                    }
                }
            }
            Err(e) => return Err(e),
        }
    }
}

/// An unbound UDP socket.
fn datagram(ipv6: bool) -> Result<UdpSocket, usize> {
    let domain = if ipv6 { AF_INET6 } else { AF_INET };
    let fd = unsafe { socket(i32::from(domain), libc::SOCK_DGRAM | SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(os_failure());
    }
    Ok(unsafe { UdpSocket::from_raw_fd(fd) })
}

fn set_int(fd: RawFd, level: i32, name: i32, value: i32) -> Result<(), usize> {
    let size = std::mem::size_of::<i32>() as libc::socklen_t;
    let ptr = std::ptr::from_ref(&value).cast();
    if unsafe { libc::setsockopt(fd, level, name, ptr, size) } == 0 {
        Ok(())
    } else {
        Err(os_failure())
    }
}

fn get_int(fd: RawFd, level: i32, name: i32) -> Result<i32, usize> {
    let mut value: i32 = 0;
    let mut size = std::mem::size_of::<i32>() as libc::socklen_t;
    let ptr = std::ptr::from_mut(&mut value).cast();
    if unsafe { libc::getsockopt(fd, level, name, ptr, &mut size) } == 0 {
        Ok(value)
    } else {
        Err(os_failure())
    }
}

/// The level and name of each operation 18 option code.
const OPTIONS: [(i32, i32); 9] = [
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

/// The value of a socket option, in the form operation 18 describes.
#[derive(Debug, PartialEq)]
enum OptionValue {
    Flag(bool),
    Micros(Option<u64>),
    Bytes(i32),
}

/// Set the option with operation 18 CODE to NEW when given, then read it.
fn socket_option(fd: RawFd, code: usize, new: Option<OptionValue>) -> Result<OptionValue, usize> {
    let (level, name) = OPTIONS[code];
    let timeval_size = std::mem::size_of::<libc::timeval>() as libc::socklen_t;
    match new {
        Some(OptionValue::Flag(on)) => set_int(fd, level, name, i32::from(on))?,
        Some(OptionValue::Bytes(n)) => set_int(fd, level, name, n)?,
        Some(OptionValue::Micros(us)) => {
            let us = us.unwrap_or(0);
            let tv = libc::timeval {
                tv_sec: libc::time_t::try_from(us / 1_000_000)
                    .map_err(|_| (-(libc::EDOM as isize) as usize) << 1)?,
                tv_usec: (us % 1_000_000) as libc::suseconds_t,
            };
            let ptr = std::ptr::from_ref(&tv).cast();
            if unsafe { libc::setsockopt(fd, level, name, ptr, timeval_size) } != 0 {
                return Err(os_failure());
            }
        }
        None => {}
    }
    Ok(match code {
        4 | 5 => {
            let mut tv: libc::timeval = unsafe { std::mem::zeroed() };
            let mut size = timeval_size;
            let ptr = std::ptr::from_mut(&mut tv).cast();
            if unsafe { libc::getsockopt(fd, level, name, ptr, &mut size) } != 0 {
                return Err(os_failure());
            }
            let us = (tv.tv_sec as u64) * 1_000_000 + tv.tv_usec as u64;
            OptionValue::Micros((us > 0).then_some(us))
        }
        6 | 7 => OptionValue::Bytes(get_int(fd, level, name)?),
        _ => OptionValue::Flag(get_int(fd, level, name)? != 0),
    })
}

/// The index of ERRNO's keyword in +ERROR-KINDS+ (lisp/sockets.lisp).
/// The order follows Miser's socket error kinds.
fn error_kind(errno: i32) -> usize {
    match errno {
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
        // Whatever std classifies that the table above does not.
        _ => match std::io::Error::from_raw_os_error(errno).kind() {
            ErrorKind::TimedOut => 18,
            ErrorKind::ConnectionRefused => 20,
            ErrorKind::ConnectionReset => 16,
            ErrorKind::ConnectionAborted | ErrorKind::BrokenPipe => 15,
            ErrorKind::AddrInUse => 10,
            ErrorKind::AddrNotAvailable => 11,
            ErrorKind::HostUnreachable => 22,
            ErrorKind::NetworkUnreachable => 13,
            ErrorKind::NetworkDown => 12,
            ErrorKind::PermissionDenied => 3,
            ErrorKind::OutOfMemory => 5,
            _ => 0,
        },
    }
}

/// The Lisp heap as one socket operation sees it. While other threads run
/// (TEAM is set), each access takes the team's heap lock for itself alone,
/// so a name lookup, connect, accept or transfer that blocks holds no lock
/// another thread needs. Before, a blocked helper held it throughout, which
/// serialized I/O across threads and carriers and could deadlock a peer.
///
/// A resolved octet slice stays valid once the lock is released: object
/// words do not move when the heap's tables grow, and only a collection
/// moves or frees them, which cannot start while this thread runs the
/// helper. The octet vector is an argument of the operation, so it is live.
struct Heap<'a> {
    heap: *mut ConsSpace,
    literals: *const Vec<PackedString>,
    team: Option<&'a super::team::Team>,
}

impl Heap<'_> {
    fn with<R>(&self, f: impl FnOnce(&mut ConsSpace, &[PackedString]) -> R) -> R {
        let _guard = self.team.map(super::team::Team::lock_heap);
        // SAFETY: the lock, or a single running thread, makes this the only
        // borrow of the heap.
        f(unsafe { &mut *self.heap }, unsafe { &*self.literals })
    }

    fn text(&self, v: usize) -> Option<String> {
        self.with(|heap, literals| {
            heap.string_value(v)
                .or_else(|| literals.iter().find(|s| s.tagged() == v).map(PackedString::text))
        })
    }

    /// The octets of the vector V. Use them only during this operation.
    fn octets<'b>(&self, v: usize) -> Option<&'b mut [u8]> {
        self.with(|heap, _| {
            heap.objects.octet_slice_mut(v).map(|s| {
                // SAFETY: see the type's comment.
                unsafe { std::slice::from_raw_parts_mut(s.as_mut_ptr(), s.len()) }
            })
        })
    }
}

fn address(exec: &mut Execution, heap: &Heap, name: SocketAddr, octets: usize) -> usize {
    let bytes: Vec<u8> = match name.ip() {
        std::net::IpAddr::V4(ip) => ip.octets().to_vec(),
        std::net::IpAddr::V6(ip) => ip.octets().to_vec(),
    };
    match heap.octets(octets) {
        Some(out) if out.len() >= bytes.len() => {
            out[..bytes.len()].copy_from_slice(&bytes);
            (usize::from(name.port()) * 32 + bytes.len()) << 1
        }
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

/// TEAM is set when other threads may run and the caller holds no heap
/// lock (team::locked_access); each heap access then locks for itself.
pub(super) unsafe fn operation(
    exec: &mut Execution,
    args: &[usize],
    team: Option<&super::team::Team>,
) -> usize {
    let heap = Heap {
        heap: exec.heap.cast::<ConsSpace>(),
        literals: exec.literals.cast::<Vec<PackedString>>(),
        team,
    };
    let text = |v| heap.text(v);
    let fixnum = |v: usize| (v & 1 == 0).then_some((v as isize) >> 1);
    let truth = |exec: &Execution, b: bool| if b { 2 } else { exec.nil };
    let Some((&op, args)) = args.split_first() else {
        exec.pending = exec.type_error;
        return 0;
    };
    let op = fixnum(op);
    // Opening a socket is the network permission; using one is not.
    // Name lookups count as opening, since they reach the network.
    if matches!(op, Some(0..=2 | 13 | 19 | 20)) && !exec.network {
        exec.pending = exec.type_error;
        return 0;
    }
    match (op, args) {
        (Some(0), &[host, port, timeout]) => {
            let (Some(host), Some(port), Some(timeout)) = (
                text(host),
                fixnum(port).and_then(|p| u16::try_from(p).ok()),
                milliseconds(exec, timeout),
            ) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let addresses = match resolve(&host, port, SOCK_STREAM) {
                Ok(a) => a,
                Err(code) => return code,
            };
            let mut last = (UNRESOLVED as usize) << 1;
            for address in addresses {
                let attempt = match timeout {
                    Some(t) => TcpStream::connect_timeout(&address, t),
                    None => TcpStream::connect(address),
                };
                match attempt {
                    Ok(stream) => return register(Socket::Connection(stream)),
                    Err(e) => last = failure(&e),
                }
            }
            last
        }
        (Some(1), &[host, port, backlog, reuse, ref only @ ..]) if only.len() <= 1 => {
            let (Some(host), Some(port), Some(backlog)) = (
                text(host),
                fixnum(port).and_then(|p| u16::try_from(p).ok()),
                fixnum(backlog).and_then(|b| i32::try_from(b).ok()),
            ) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let only = only.first().map(|&v| v != exec.nil);
            let Some(addresses) = (unsafe { resolve_parked(exec, &host, port, SOCK_STREAM) }) else {
                return (PARKED as usize) << 1;
            };
            let addresses = match addresses {
                Ok(a) => a,
                Err(code) => return code,
            };
            let mut last = (UNRESOLVED as usize) << 1;
            for address in addresses {
                match listener(address, backlog, reuse != exec.nil, only) {
                    Ok(l) => return register(Socket::Listener(l)),
                    Err(code) => last = code,
                }
            }
            last
        }
        (Some(2), &[handle, ref wait @ ..]) if wait.len() <= 1 => {
            let wait = wait.first().is_none_or(|&w| w != exec.nil);
            match lookup(handle).as_deref() {
                Some(Socket::Listener(l)) => match accept(l, wait) {
                    Ok(Some(stream)) => register(Socket::Connection(stream)),
                    Ok(None) => exec.nil,
                    Err(e) => failure(&e),
                },
                _ => CLOSED,
            }
        }
        (Some(3), &[handle]) => {
            let Some(socket) = (handle & 1 == 0)
                .then(|| table().open.remove(&(handle >> 1)))
                .flatten()
            else {
                return CLOSED;
            };
            // Wake a thread blocked in accept or read on this socket. The
            // descriptor closes when its last reference drops.
            unsafe { shutdown(socket.fd(), SHUT_RDWR) };
            2
        }
        (Some(op @ (4 | 5)), &[handle, octets, start, end]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let (Some(start), Some(end)) = (fixnum(start), fixnum(end)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(bytes) = heap
                .octets(octets)
                .and_then(|v| v.get_mut(usize::try_from(start).ok()?..usize::try_from(end).ok()?))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            fn transfer(mut stream: impl Read + Write, op: isize, bytes: &mut [u8]) -> std::io::Result<usize> {
                if op == 4 {
                    stream.read(bytes)
                } else {
                    stream.write_all(bytes).map(|()| bytes.len())
                }
            }
            loop {
                let result = match &*socket {
                    Socket::Connection(stream) => transfer(stream, op, bytes),
                    Socket::Pipe(pipe) => transfer(pipe, op, bytes),
                    Socket::Listener(_) | Socket::Datagram(..) => return CLOSED,
                };
                match result {
                    Ok(n) => break (start as usize + n) << 1,
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) => break failure(&e),
                }
            }
        }
        (Some(6), &[handle, ref rest @ ..]) if rest.len() <= 1 => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let Socket::Connection(stream) = &*socket else {
                return CLOSED;
            };
            if let Some(&timeout) = rest.first() {
                let timeout = if timeout == 0 {
                    Some(None)
                } else {
                    milliseconds(exec, timeout)
                };
                let Some(timeout) = timeout else {
                    exec.pending = exec.type_error;
                    return 0;
                };
                if let Err(e) = stream.set_read_timeout(timeout) {
                    return failure(&e);
                }
            }
            match stream.read_timeout() {
                Ok(Some(t)) => (t.as_millis().max(1) as usize) << 1,
                Ok(None) => exec.nil,
                Err(e) => failure(&e),
            }
        }
        (Some(7), &[handle, timeout]) => {
            let Some(timeout) = fixnum(timeout) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            // -2 asks before a blocking read or accept. A lone thread
            // simply proceeds to the operation. Otherwise wait as long as
            // the operation itself would: the receive timeout, if any.
            let pre = timeout == -2;
            if pre && unsafe { super::team::parallel(exec) }.is_none() {
                return truth(exec, true);
            }
            let timeout = if pre {
                let timeout = match &*socket {
                    Socket::Connection(c) => c.read_timeout(),
                    Socket::Datagram(d, _) => d.read_timeout(),
                    Socket::Listener(_) | Socket::Pipe(_) => Ok(None),
                };
                timeout
                    .ok()
                    .flatten()
                    .map_or(-1, |d| isize::try_from(d.as_millis()).unwrap_or(isize::MAX))
            } else {
                timeout
            };
            let timeout = i32::try_from(timeout.max(-1)).unwrap_or(i32::MAX);
            let fd = socket.fd();
            drop(socket);
            // Poll returns the ready count or a failure code. Wait in
            // short slices so INTERRUPT-THREAD can wake the thread: a
            // queued interrupt answers DEFERRED, the caller yields, runs
            // the interrupt at its poll and asks again.
            let interrupted = std::ptr::from_ref(&exec.interrupted).addr();
            let wait = move || {
                // SAFETY: the execution outlives its own deferred job.
                let interrupted =
                    unsafe { &*(interrupted as *const std::sync::atomic::AtomicBool) };
                let mut fd = PollFd {
                    fd,
                    events: POLLIN,
                    revents: 0,
                };
                let start = std::time::Instant::now();
                loop {
                    let remaining = if timeout < 0 {
                        INTERRUPT_SLICE_MS
                    } else {
                        let spent = i32::try_from(start.elapsed().as_millis()).unwrap_or(i32::MAX);
                        (timeout - spent.min(timeout)).min(INTERRUPT_SLICE_MS)
                    };
                    match unsafe { poll(&mut fd, 1, remaining) } {
                        n if n > 0 => break Ok(true),
                        0 if timeout >= 0 && remaining < INTERRUPT_SLICE_MS => break Ok(false),
                        0 if interrupted.load(std::sync::atomic::Ordering::Acquire) => {
                            break Err((DEFERRED as usize) << 1);
                        }
                        0 => continue,
                        _ if std::io::Error::last_os_error().kind() == ErrorKind::Interrupted => {
                            continue;
                        }
                        _ => break Err(os_failure()),
                    }
                }
            };
            // A wait that can block runs at the thread's next park while
            // other threads run, so collections need not wait for it.
            // Answer DEFERRED; the caller yields and asks again.
            let result = match unsafe { super::team::take_native_result::<Result<bool, usize>>(exec) } {
                Some(result) => result,
                None if timeout == 0 => wait(),
                None => match unsafe { super::team::defer_native(exec, Box::new(wait)) } {
                    None => return (DEFERRED as usize) << 1,
                    Some(wait) => wait(),
                },
            };
            match result {
                Ok(ready) => truth(exec, ready),
                Err(code) => code,
            }
        }
        (Some(21), &[handle, direction, delay]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let direction = match fixnum(direction) {
                Some(0) => super::netpoll::READ,
                Some(1) => super::netpoll::WRITE,
                _ => {
                    exec.pending = exec.type_error;
                    return 0;
                }
            };
            let delay = if delay == exec.nil {
                None
            } else if let Some(d) = fixnum(delay).and_then(|d| u64::try_from(d).ok()) {
                Some(d)
            } else {
                exec.pending = exec.type_error;
                return 0;
            };
            let fd = socket.fd();
            let Some((team, id)) = (unsafe { super::team::io_park(exec, delay) }) else {
                return (CANNOT_PARK as usize) << 1;
            };
            match super::netpoll::register(direction, fd, team, id, socket) {
                Ok(()) => {
                    // An event on a descriptor registered earlier for this
                    // park (operation 32) found it unarmed: park not at all.
                    if super::netpoll::take_fired(id) {
                        unsafe { super::team::io_unpark(exec) };
                    }
                    (fd as usize) << 1
                }
                Err(errno) => {
                    unsafe { super::team::io_unpark(exec) };
                    if errno == 38 {
                        (CANNOT_PARK as usize) << 1
                    } else {
                        ((-(errno as isize)) as usize) << 1
                    }
                }
            }
        }
        (Some(22), &[fd, direction]) => {
            let (Some(fd), Some(direction @ 0..=1)) = (
                fixnum(fd).and_then(|f| i32::try_from(f).ok()),
                fixnum(direction),
            ) else {
                exec.pending = exec.type_error;
                return 0;
            };
            super::netpoll::deregister(direction as usize, fd, exec.thread_id);
            exec.nil
        }
        (Some(23), &[handle, octets, start, end, write]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let (fd, is_pipe) = match &*socket {
                Socket::Connection(stream) => (stream.as_raw_fd(), false),
                Socket::Pipe(pipe) => (pipe.as_raw_fd(), true),
                Socket::Listener(_) | Socket::Datagram(..) => return CLOSED,
            };
            let (Some(start), Some(end)) = (fixnum(start), fixnum(end)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(bytes) = heap
                .octets(octets)
                .and_then(|v| v.get_mut(usize::try_from(start).ok()?..usize::try_from(end).ok()?))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            if is_pipe {
                return pipe_transfer(fd, bytes, start as usize, write != exec.nil);
            }
            loop {
                // The octets stay on the Lisp heap only for this call, while
                // the fiber runs: no buffer is exposed across a park.
                let n = unsafe {
                    if write == exec.nil {
                        libc::recv(fd, bytes.as_mut_ptr().cast(), bytes.len(), libc::MSG_DONTWAIT)
                    } else {
                        libc::send(
                            fd,
                            bytes.as_ptr().cast(),
                            bytes.len(),
                            libc::MSG_DONTWAIT | libc::MSG_NOSIGNAL,
                        )
                    }
                };
                if n >= 0 {
                    break (start as usize + n as usize) << 1;
                }
                let e = std::io::Error::last_os_error();
                match e.kind() {
                    ErrorKind::Interrupted => continue,
                    ErrorKind::WouldBlock => break (WOULD_BLOCK as usize) << 1,
                    _ => break failure(&e),
                }
            }
        }
        (Some(24), &[host, port, datagram]) => {
            let (Some(host), Some(port)) = (text(host), fixnum(port).and_then(|p| u16::try_from(p).ok())) else {
                exec.pending = exec.type_error;
                return 0;
            };
            if !unsafe { super::team::can_park(exec) } {
                return (CANNOT_PARK as usize) << 1;
            }
            let kind = if datagram == exec.nil { SOCK_STREAM } else { libc::SOCK_DGRAM };
            let ticket = if host.parse::<IpAddr>().is_ok() {
                super::blocking::ready(resolve(&host, port, kind))
            } else {
                super::blocking::submit(move || resolve(&host, port, kind))
            };
            (ticket as usize) << 1
        }
        (Some(25), &[ticket]) => {
            let Some(ticket) = fixnum(ticket).and_then(|t| u64::try_from(t).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            if let Some(addresses) = lookups().get(&ticket) {
                return addresses.len() << 1;
            }
            let park = || unsafe { super::team::io_park(exec, None) };
            match super::blocking::poll::<Result<Vec<SocketAddr>, usize>>(ticket, park) {
                super::blocking::Polled::Ready(Ok(addresses)) => {
                    let count = addresses.len();
                    lookups().insert(ticket, addresses);
                    count << 1
                }
                super::blocking::Polled::Ready(Err(code)) => code,
                super::blocking::Polled::Parked => exec.nil,
                super::blocking::Polled::Missing => CLOSED,
            }
        }
        (Some(26), &[ticket, index]) => {
            let (Some(ticket), Some(index)) = (
                fixnum(ticket).and_then(|t| u64::try_from(t).ok()),
                fixnum(index).and_then(|i| usize::try_from(i).ok()),
            ) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(address) = lookups().get(&ticket).and_then(|a| a.get(index).copied()) else {
                return CLOSED;
            };
            match start_connect(address) {
                Ok(stream) => register(Socket::Connection(stream)),
                Err(code) => code,
            }
        }
        (Some(27), &[handle]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let Socket::Connection(stream) = &*socket else {
                return CLOSED;
            };
            match finish_connect(stream) {
                Ok(true) => 2,
                Ok(false) => (WOULD_BLOCK as usize) << 1,
                Err(code) => code,
            }
        }
        (Some(28), &[ticket]) => {
            if let Some(ticket) = fixnum(ticket).and_then(|t| u64::try_from(t).ok()) {
                lookups().remove(&ticket);
                super::blocking::release(ticket);
            }
            exec.nil
        }
        (Some(29), &[ticket, octets]) => {
            let Some(ticket) = fixnum(ticket).and_then(|t| u64::try_from(t).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(addresses) = lookups().get(&ticket).cloned() else {
                return CLOSED;
            };
            let Some(out) = heap.octets(octets) else {
                exec.pending = exec.type_error;
                return 0;
            };
            address_records(&addresses, out) << 1
        }
        (Some(32), &[handle, direction]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let direction = match fixnum(direction) {
                Some(0) => super::netpoll::READ,
                Some(1) => super::netpoll::WRITE,
                _ => {
                    exec.pending = exec.type_error;
                    return 0;
                }
            };
            let Some((team, id)) = (unsafe { super::team::io_waiter(exec) }) else {
                return (CANNOT_PARK as usize) << 1;
            };
            let fd = socket.fd();
            match super::netpoll::register(direction, fd, team, id, socket) {
                Ok(()) => (fd as usize) << 1,
                Err(38) => (CANNOT_PARK as usize) << 1,
                Err(errno) => ((-(errno as isize)) as usize) << 1,
            }
        }
        (Some(31), &[]) => {
            let count = super::netpoll::registered()
                + super::blocking::outstanding()
                + lookups().len()
                + pending().len();
            count << 1
        }
        (Some(30), &[]) => {
            if let Some((_, ticket)) = pending().remove(&exec.thread_id) {
                super::blocking::release(ticket);
            }
            exec.nil
        }
        (Some(op @ (8 | 9)), &[handle, octets]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let name = match (&*socket, op) {
                (Socket::Listener(l), 8) => l.local_addr(),
                (Socket::Connection(c), 8) => c.local_addr(),
                (Socket::Connection(c), _) => c.peer_addr(),
                (Socket::Datagram(d, _), 8) => d.local_addr(),
                (Socket::Datagram(d, _), _) => d.peer_addr(),
                _ => return CLOSED,
            };
            match name {
                Ok(name) => address(exec, &heap, name, octets),
                Err(e) => failure(&e),
            }
        }
        (Some(10), &[errno]) => {
            let Some(errno) = fixnum(errno).and_then(|e| i32::try_from(e).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let message = std::io::Error::from_raw_os_error(errno).to_string();
            heap.with(|heap, _| allocation_result(exec, heap.string(&message), heap.objects.due()))
        }
        (Some(11), &[handle]) => match lookup(handle) {
            Some(socket) => (socket.fd() as usize) << 1,
            None => CLOSED,
        },
        (Some(12), &[errno]) => match fixnum(errno).and_then(|e| i32::try_from(e).ok()) {
            Some(errno) => error_kind(errno) << 1,
            None => {
                exec.pending = exec.type_error;
                0
            }
        },
        (Some(13), &[ipv6]) => {
            let ipv6 = ipv6 != exec.nil;
            match datagram(ipv6) {
                Ok(d) => register(Socket::Datagram(d, ipv6)),
                Err(code) => code,
            }
        }
        (Some(op @ (14 | 15)), &[handle, host, port]) => {
            let (Some(host), Some(port)) =
                (text(host), fixnum(port).and_then(|p| u16::try_from(p).ok()))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let Socket::Datagram(d, ipv6) = &*socket else {
                return CLOSED;
            };
            let Some(addresses) = (unsafe { resolve_parked(exec, &host, port, libc::SOCK_DGRAM) }) else {
                return (PARKED as usize) << 1;
            };
            let address = match addresses.and_then(|a| pick_datagram(a, port, *ipv6)) {
                Ok(a) => a,
                Err(code) => return code,
            };
            if op == 15 {
                return match d.connect(address) {
                    Ok(()) => truth(exec, true),
                    Err(e) => failure(&e),
                };
            }
            let (raw, len) = sockaddr(address);
            if unsafe { bind(d.as_raw_fd(), raw.as_ptr(), len) } == 0 {
                truth(exec, true)
            } else {
                os_failure()
            }
        }
        (Some(16), &[handle, octets, start, end, host, port]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let Socket::Datagram(d, ipv6) = &*socket else {
                return CLOSED;
            };
            let target = if host == exec.nil {
                None
            } else {
                let (Some(host), Some(port)) =
                    (text(host), fixnum(port).and_then(|p| u16::try_from(p).ok()))
                else {
                    exec.pending = exec.type_error;
                    return 0;
                };
                let Some(addresses) = (unsafe { resolve_parked(exec, &host, port, libc::SOCK_DGRAM) }) else {
                    return (PARKED as usize) << 1;
                };
                match addresses.and_then(|a| pick_datagram(a, port, *ipv6)) {
                    Ok(a) => Some(a),
                    Err(code) => return code,
                }
            };
            let (Some(start), Some(end)) = (fixnum(start), fixnum(end)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(bytes) = heap
                .octets(octets)
                .and_then(|v| v.get(usize::try_from(start).ok()?..usize::try_from(end).ok()?))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            loop {
                let result = match target {
                    Some(address) => d.send_to(bytes, address),
                    None => d.send(bytes),
                };
                match result {
                    Ok(n) => break n << 1,
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) => break failure(&e),
                }
            }
        }
        (Some(17), &[handle, octets, start, end, from]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let Socket::Datagram(d, _) = &*socket else {
                return CLOSED;
            };
            let (Some(start), Some(end)) = (fixnum(start), fixnum(end)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(bytes) = heap
                .octets(octets)
                .and_then(|v| v.get_mut(usize::try_from(start).ok()?..usize::try_from(end).ok()?))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            let (count, sender) = loop {
                match d.recv_from(bytes) {
                    Ok(received) => break received,
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) => return failure(&e),
                }
            };
            let Some(out) = heap.octets(from).filter(|o| o.len() >= 19) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let ip: Vec<u8> = match sender.ip() {
                IpAddr::V4(ip) => ip.octets().to_vec(),
                IpAddr::V6(ip) => ip.octets().to_vec(),
            };
            out[..ip.len()].copy_from_slice(&ip);
            out[16..18].copy_from_slice(&sender.port().to_be_bytes());
            out[18] = ip.len() as u8;
            (start as usize + count) << 1
        }
        (Some(18), &[handle, code, ref value @ ..]) if value.len() <= 1 => {
            let Some(code) = fixnum(code)
                .and_then(|c| usize::try_from(c).ok())
                .filter(|&c| c < OPTIONS.len())
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            let new = match (value.first(), code) {
                (None, _) => None,
                (Some(&v), 4 | 5) if v == exec.nil || v == 0 => Some(OptionValue::Micros(None)),
                (Some(&v), 4 | 5) => match fixnum(v).and_then(|n| u64::try_from(n).ok()) {
                    Some(us) => Some(OptionValue::Micros(Some(us))),
                    None => {
                        exec.pending = exec.type_error;
                        return 0;
                    }
                },
                (Some(&v), 6 | 7) => match fixnum(v).and_then(|n| i32::try_from(n).ok()) {
                    Some(n) if n > 0 => Some(OptionValue::Bytes(n)),
                    _ => {
                        exec.pending = exec.type_error;
                        return 0;
                    }
                },
                (Some(&v), _) => Some(OptionValue::Flag(v != exec.nil)),
            };
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            match socket_option(socket.fd(), code, new) {
                Ok(OptionValue::Flag(on)) => truth(exec, on),
                Ok(OptionValue::Micros(None)) => exec.nil,
                Ok(OptionValue::Micros(Some(us))) => (us as usize) << 1,
                Ok(OptionValue::Bytes(n)) => (n as usize) << 1,
                Err(code) => code,
            }
        }
        (Some(19), &[octets]) => {
            let ip = match heap.octets(octets).map(|o| &*o) {
                Some(&[a, b, c, d]) => IpAddr::V4(Ipv4Addr::new(a, b, c, d)),
                Some(o) if o.len() == 16 => {
                    IpAddr::V6(Ipv6Addr::from(<[u8; 16]>::try_from(o).unwrap_or_default()))
                }
                _ => {
                    exec.pending = exec.type_error;
                    return 0;
                }
            };
            let Some(name) = (unsafe { parked(exec, format!("reverse {ip}"), move || reverse(ip)) }) else {
                return (PARKED as usize) << 1;
            };
            let name = match name {
                Ok(name) => name,
                Err(code) => return code,
            };
            heap.with(|heap, _| allocation_result(exec, heap.string(&name), heap.objects.due()))
        }
        (Some(20), &[host, octets]) => {
            let Some(host) = text(host) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let addresses = match resolve(&host, 0, SOCK_STREAM) {
                Ok(a) => a,
                Err(code) => return code,
            };
            let Some(out) = heap.octets(octets) else {
                exec.pending = exec.type_error;
                return 0;
            };
            address_records(&addresses, out) << 1
        }
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handles_are_not_reused_and_close_wakes_accept() {
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, true, None).unwrap();
        let port = l.local_addr().unwrap().port();
        let first = register(Socket::Listener(l));
        let waiter = lookup(first).unwrap();
        let blocked = std::thread::spawn(move || match &*waiter {
            Socket::Listener(l) => accept(l, true).is_err(),
            _ => false,
        });
        std::thread::sleep(Duration::from_millis(50));
        assert!(!blocked.is_finished());
        let socket = table().open.remove(&(first >> 1)).unwrap();
        unsafe { shutdown(socket.fd(), SHUT_RDWR) };
        drop(socket);
        assert!(blocked.join().unwrap());
        assert!(lookup(first).is_none());
        let second = register(Socket::Listener(
            listener(format!("127.0.0.1:{port}").parse().unwrap(), 5, true, None).unwrap(),
        ));
        assert_ne!(first, second);
        table().open.remove(&(second >> 1));
    }

    #[test]
    fn listener_errors_carry_errno() {
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, false, None).unwrap();
        let taken = l.local_addr().unwrap();
        let code = listener(taken, 5, false, None).unwrap_err();
        assert_eq!((code as isize) >> 1, -98); // EADDRINUSE
        assert_eq!(error_kind(98), 10);
    }

    #[test]
    fn accept_without_waiting_and_accepted_streams_block() {
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, true, None).unwrap();
        assert!(accept(&l, false).unwrap().is_none());
        let _client = TcpStream::connect(l.local_addr().unwrap()).unwrap();
        let server = accept(&l, true).unwrap().unwrap();
        let timeout = Some(Duration::from_millis(20));
        server.set_read_timeout(timeout).unwrap();
        // A non-blocking stream would answer at once; this one times out.
        let start = std::time::Instant::now();
        assert!((&server).read(&mut [0u8]).is_err());
        assert!(start.elapsed() >= Duration::from_millis(15));
    }

    #[test]
    fn options_read_back() {
        let d = datagram(false).unwrap();
        let fd = d.as_raw_fd();
        let on = Some(OptionValue::Flag(true));
        assert_eq!(socket_option(fd, 3, on), Ok(OptionValue::Flag(true)));
        let us = OptionValue::Micros(Some(1_500_000));
        let expected = OptionValue::Micros(Some(1_500_000));
        assert_eq!(socket_option(fd, 4, Some(us)), Ok(expected));
        let none = Some(OptionValue::Micros(None));
        assert_eq!(socket_option(fd, 4, none), Ok(OptionValue::Micros(None)));
        // TCP_NODELAY does not apply to UDP.
        let code = socket_option(fd, 0, None).unwrap_err() as isize >> 1;
        assert!(matches!(error_kind(-code as i32), 7 | 9));
    }

    #[test]
    fn lookups_keep_their_reason() {
        let local = resolve("127.0.0.1", 7, SOCK_STREAM).unwrap();
        assert_eq!(local, vec!["127.0.0.1:7".parse().unwrap()]);
        let missing = resolve("host.invalid", 7, SOCK_STREAM).unwrap_err();
        assert_eq!(missing, (UNRESOLVED as usize) << 1);
        let mapped = datagram_address("127.0.0.1", 9, true).unwrap();
        assert_eq!(mapped, "[::ffff:127.0.0.1]:9".parse().unwrap());
    }
}
