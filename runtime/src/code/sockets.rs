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
//! at most PIPE_BUF octets, so it cannot block either. On Windows a pipe
//! has no readiness to poll: operation 23 runs the transfer on the
//! blocking pool and answers [`PARKED`] while it runs (sockets/pipes.rs),
//! and operation 21 on a child process handle (process.rs call 3) waits
//! for the child through the thread pool.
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
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

/// The system calls, which differ between Unix and Windows.
#[cfg_attr(unix, path = "sockets/unix.rs")]
#[cfg_attr(windows, path = "sockets/windows.rs")]
mod sys;
#[cfg(windows)]
#[path = "sockets/pipes.rs"]
mod pipes;
pub(super) use sys::Handle;
use sys::{AF_INET, AF_INET6, OPTIONS, Raw, SOCK_DGRAM, SOCK_STREAM};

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
const CLOSED: usize = (-(sys::EBADF as isize) as usize) << 1;

enum Socket {
    Listener(TcpListener),
    Connection(TcpStream),
    /// A UDP socket, and whether it is IPv6.
    Datagram(UdpSocket, bool),
    /// One end of a pipe to a child process (process.rs). Reads, writes,
    /// waits, close and the descriptor work as for a connection. On
    /// Windows a pipe has no readiness the poller can wait for, so fibers
    /// wait on one as threads do.
    Pipe(std::fs::File),
    /// A child process to wait for (process.rs, call 3). Windows signals
    /// a process handle when the child ends; operation 21 waits for that.
    #[cfg(windows)]
    Process(std::os::windows::io::OwnedHandle),
}

impl Socket {
    fn handle(&self) -> Handle {
        match self {
            Self::Listener(l) => l.handle(),
            Self::Connection(c) => c.handle(),
            Self::Datagram(d, _) => d.handle(),
            Self::Pipe(p) => p.handle(),
            #[cfg(windows)]
            Self::Process(h) => std::os::windows::io::AsRawHandle::as_raw_handle(h) as Handle,
        }
    }
}

/// Register the parent's end of a pipe, as a handle operations 3, 4, 5,
/// 7 and 11 accept.
pub(super) fn register_pipe(pipe: std::fs::File) -> usize {
    register(Socket::Pipe(pipe))
}

/// Register a handle to a child process, which operation 21 can wait for.
#[cfg(windows)]
pub(super) fn register_process(process: std::os::windows::io::OwnedHandle) -> usize {
    register(Socket::Process(process))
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
    sys::name_of(&raw, len)
}

/// Resolved addresses by lookup ticket (operations 24-29).
fn lookups() -> MutexGuard<'static, HashMap<u64, Vec<SocketAddr>>> {
    static LOOKUPS: OnceLock<Mutex<HashMap<u64, Vec<SocketAddr>>>> = OnceLock::new();
    LOOKUPS.get_or_init(Default::default).lock().unwrap_or_else(std::sync::PoisonError::into_inner)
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
    let handle = sys::new_socket(address.is_ipv6(), SOCK_STREAM, true)?;
    // SAFETY: a fresh socket this stream now owns.
    let stream: TcpStream = unsafe { sys::adopt(handle) };
    let (raw, len) = sockaddr(address);
    if sys::connect_to(handle, &raw, len)? && !sys::NONBLOCKING {
        stream.set_nonblocking(false).map_err(|e| failure(&e))?;
    }
    Ok(stream)
}

/// T once STREAM's connect has completed, after making it blocking again
/// where sockets block, false while it is in progress, or the connect's failure.
fn finish_connect(stream: &TcpStream) -> Result<bool, usize> {
    if !sys::ready(stream.handle(), true, 0)? {
        return Ok(false);
    }
    match stream.take_error() {
        Ok(None) if sys::NONBLOCKING => Ok(true),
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

/// Whether HANDLE (tagged) is still in the table.
fn is_open(handle: usize) -> bool {
    table().open.contains_key(&(handle >> 1))
}

/// Wait until the socket ID (its tagged handle) is ready to read or write,
/// for at most TIMEOUT. Wait in short slices, so closing ID ends the wait
/// with [`CLOSED`]; [`TIMED_OUT`] when TIMEOUT passes.
fn wait(id: usize, handle: Handle, write: bool, timeout: Option<Duration>) -> Result<(), usize> {
    let deadline = timeout.map(|t| Instant::now() + t);
    loop {
        if !is_open(id) {
            return Err(CLOSED);
        }
        let slice = match deadline {
            None => INTERRUPT_SLICE_MS,
            Some(d) => match d.saturating_duration_since(Instant::now()) {
                left if left.is_zero() => return Err((TIMED_OUT as usize) << 1),
                left => i32::try_from(left.as_millis()).unwrap_or(i32::MAX).clamp(1, INTERRUPT_SLICE_MS),
            },
        };
        if sys::ready(handle, write, slice)? {
            return Ok(());
        }
    }
}

/// Make ATTEMPT, a call on the socket ID, until it neither is interrupted
/// nor would block. A blocking socket (Linux) would block only once its
/// timeout expires, which fails with [`TIMED_OUT`]. A nonblocking one
/// (Windows, macOS) waits for readiness first, for at most the socket's TIMEOUT.
fn blocking<T>(
    id: usize,
    handle: Handle,
    write: bool,
    timeout: impl Fn() -> Option<Duration>,
    mut attempt: impl FnMut() -> std::io::Result<T>,
) -> Result<T, usize> {
    loop {
        match attempt() {
            Ok(v) => return Ok(v),
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) if sys::NONBLOCKING && e.kind() == ErrorKind::WouldBlock => {
                wait(id, handle, write, timeout())?;
            }
            Err(e) => return Err(failure(&e)),
        }
    }
}

/// Read into, or write all of, BYTES on the stream S of socket ID. Answer
/// the count, 0 at end of file.
fn transfer<S>(id: usize, s: &S, write: bool, bytes: &mut [u8], timeout: impl Fn(bool) -> Option<Duration>) -> Result<usize, usize>
where
    S: Raw,
    for<'a> &'a S: Read + Write,
{
    let handle = s.handle();
    if !write {
        return blocking(id, handle, false, || timeout(false), || { let mut s = s; s.read(bytes) });
    }
    let mut done = 0;
    while done < bytes.len() {
        let rest = &bytes[done..];
        match blocking(id, handle, true, || timeout(true), || { let mut s = s; s.write(rest) })? {
            0 => return Err(failure(&ErrorKind::WriteZero.into())),
            n => done += n,
        }
    }
    Ok(done)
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
            sys::put_family(&mut raw, AF_INET, 16);
            raw[2..4].copy_from_slice(&a.port().to_be_bytes());
            raw[4..8].copy_from_slice(&a.ip().octets());
            16
        }
        SocketAddr::V6(a) => {
            sys::put_family(&mut raw, AF_INET6, 28);
            raw[2..4].copy_from_slice(&a.port().to_be_bytes());
            raw[4..8].copy_from_slice(&a.flowinfo().to_ne_bytes());
            raw[8..24].copy_from_slice(&a.ip().octets());
            raw[24..28].copy_from_slice(&a.scope_id().to_ne_bytes());
            28
        }
    };
    (raw, len)
}

/// The socket address in the sockaddr at RAW (as `sockaddr` lays it
/// out), or None for another family.
unsafe fn socket_address(raw: *const u8) -> Option<SocketAddr> {
    let bytes = |at: usize, n: usize| unsafe { std::slice::from_raw_parts(raw.add(at), n) };
    let port = || u16::from_be_bytes([bytes(2, 2)[0], bytes(2, 2)[1]]);
    let word = |at| u32::from_ne_bytes(<[u8; 4]>::try_from(bytes(at, 4)).unwrap_or_default());
    match sys::family([bytes(0, 2)[0], bytes(0, 2)[1]]) {
        AF_INET => {
            let ip = <[u8; 4]>::try_from(bytes(4, 4)).ok()?;
            Some(SocketAddr::new(IpAddr::V4(Ipv4Addr::from(ip)), port()))
        }
        AF_INET6 => {
            let ip = <[u8; 16]>::try_from(bytes(8, 16)).ok()?;
            Some(SocketAddr::V6(std::net::SocketAddrV6::new(Ipv6Addr::from(ip), port(), word(4), word(24))))
        }
        _ => None,
    }
}

/// The addresses of HOST for sockets of KIND, in resolver order. Unlike
/// std's lookup this keeps the reason a lookup failed.
fn resolve(host: &str, port: u16, kind: i32) -> Result<Vec<SocketAddr>, usize> {
    let Ok(name) = std::ffi::CString::new(host) else {
        return Err((UNRESOLVED as usize) << 1);
    };
    let mut addresses = Vec::new();
    for mut address in sys::lookup(&name, kind)? {
        address.set_port(port);
        if !addresses.contains(&address) {
            addresses.push(address);
        }
    }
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
    pick_datagram(resolve(host, port, SOCK_DGRAM)?, port, ipv6)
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
            _ => Err((-(sys::EAFNOSUPPORT as isize) as usize) << 1),
        },
    }
}

/// A bound, listening socket. std binds with SO_REUSEADDR and a fixed
/// backlog, so the listener is created here to honour both requests,
/// and IPV6_V6ONLY when given. The listener does not block, so an accept
/// can decline to wait; see [`accept`].
///
/// Windows already lets a listener bind a port whose old connections
/// linger, which is what SO_REUSEADDR asks for on Unix; its own
/// SO_REUSEADDR would let another socket take over the port, so REUSE is
/// left unset there.
fn listener(
    address: SocketAddr,
    backlog: i32,
    reuse: bool,
    ipv6_only: Option<bool>,
) -> Result<TcpListener, usize> {
    let (raw, len) = sockaddr(address);
    let handle = sys::new_socket(address.is_ipv6(), SOCK_STREAM, true)?;
    // The listener owns the socket from here, so every exit closes it.
    let owned: TcpListener = unsafe { sys::adopt(handle) };
    if cfg!(unix) {
        sys::set_int(handle, OPTIONS[2], i32::from(reuse))?;
    }
    if let (Some(only), true) = (ipv6_only, address.is_ipv6()) {
        sys::set_int(handle, sys::IPV6_ONLY, i32::from(only))?;
    }
    sys::bind_to(handle, &raw, len)?;
    sys::listen_on(handle, backlog)?;
    Ok(owned)
}

/// Accept a connection on L, the listener ID. Without WAIT, answer None
/// when none is pending. The listener does not block, so a waiting accept
/// waits for readiness, which closing ID ends.
fn accept(id: usize, l: &TcpListener, wait: bool) -> Result<Option<TcpStream>, usize> {
    loop {
        match l.accept() {
            Ok((stream, _)) => {
                stream.set_nonblocking(sys::NONBLOCKING).map_err(|e| failure(&e))?;
                return Ok(Some(stream));
            }
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) if e.kind() == ErrorKind::WouldBlock && !wait => return Ok(None),
            Err(e) if e.kind() == ErrorKind::WouldBlock => self::wait(id, l.handle(), false, None)?,
            Err(e) => return Err(failure(&e)),
        }
    }
}

/// An unbound UDP socket.
fn datagram(ipv6: bool) -> Result<UdpSocket, usize> {
    let handle = sys::new_socket(ipv6, SOCK_DGRAM, sys::NONBLOCKING)?;
    Ok(unsafe { sys::adopt(handle) })
}

/// The value of a socket option, in the form operation 18 describes.
#[derive(Debug, PartialEq)]
enum OptionValue {
    Flag(bool),
    Micros(Option<u64>),
    Bytes(i32),
}

/// Set the option with operation 18 CODE to NEW when given, then read it.
fn socket_option(handle: Handle, code: usize, new: Option<OptionValue>) -> Result<OptionValue, usize> {
    let option = OPTIONS[code];
    match new {
        Some(OptionValue::Flag(on)) => sys::set_int(handle, option, i32::from(on))?,
        Some(OptionValue::Bytes(n)) => sys::set_int(handle, option, n)?,
        Some(OptionValue::Micros(us)) => sys::set_timeout(handle, option, us.unwrap_or(0))?,
        None => {}
    }
    Ok(match code {
        4 | 5 => {
            let us = sys::get_timeout(handle, option)?;
            OptionValue::Micros((us > 0).then_some(us))
        }
        6 | 7 => OptionValue::Bytes(sys::get_int(handle, option)?),
        _ => OptionValue::Flag(sys::get_int(handle, option)? != 0),
    })
}

/// The index of ERRNO's keyword in +ERROR-KINDS+ (lisp/sockets.lisp).
/// The order follows Miser's socket error kinds.
fn error_kind(errno: i32) -> usize {
    // Whatever std classifies that the target's table does not.
    sys::error_kind(errno).unwrap_or_else(|| match std::io::Error::from_raw_os_error(errno).kind() {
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
    })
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
    let fixnum = |v: usize| crate::data::fixnum_value(v).map(|n| n as isize);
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
                match attempt.and_then(|s| s.set_nonblocking(sys::NONBLOCKING).map(|()| s)) {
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
                Some(Socket::Listener(l)) => match accept(handle, l, wait) {
                    Ok(Some(stream)) => register(Socket::Connection(stream)),
                    Ok(None) => exec.nil,
                    Err(code) => code,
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
            sys::shut(socket.handle());
            // Wake fibers parked on it where shutting down does not
            // (Windows), while this reference keeps its handle unreused.
            super::netpoll::closing(socket.handle());
            #[cfg(windows)]
            pipes::forget(handle);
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
            let write = op == 5;
            let result = match &*socket {
                Socket::Connection(stream) => transfer(handle, stream, write, bytes, |write| {
                    if write { stream.write_timeout() } else { stream.read_timeout() }.ok().flatten()
                }),
                #[cfg(unix)]
                Socket::Pipe(pipe) => transfer(handle, pipe, write, bytes, |_| None),
                #[cfg(windows)]
                Socket::Pipe(_) => pipes::transfer_waiting(handle, &socket, bytes, write),
                _ => return CLOSED,
            };
            match result {
                Ok(n) => (start as usize + n) << 1,
                Err(code) => code,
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
                    _ => Ok(None),
                };
                timeout
                    .ok()
                    .flatten()
                    .map_or(-1, |d| isize::try_from(d.as_millis()).unwrap_or(isize::MAX))
            } else {
                timeout
            };
            let timeout = i32::try_from(timeout.max(-1)).unwrap_or(i32::MAX);
            let fd = socket.handle();
            let pipe = matches!(*socket, Socket::Pipe(_));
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
                let start = Instant::now();
                loop {
                    let remaining = if timeout < 0 {
                        INTERRUPT_SLICE_MS
                    } else {
                        let spent = i32::try_from(start.elapsed().as_millis()).unwrap_or(i32::MAX);
                        (timeout - spent.min(timeout)).min(INTERRUPT_SLICE_MS)
                    };
                    // A close counts as ready: the operation then fails.
                    // On Windows a read on the pool may already have the octets.
                    #[cfg(windows)]
                    let pooled = pipe && pipes::ready(handle);
                    #[cfg(unix)]
                    let pooled = false;
                    let ready = if pooled {
                        Ok(true)
                    } else if pipe {
                        sys::pipe_ready(fd, remaining)
                    } else {
                        sys::ready(fd, false, remaining)
                    };
                    match ready {
                        Ok(true) => break Ok(true),
                        Ok(false) if !is_open(handle) => break Ok(true),
                        Ok(false) if timeout >= 0 && remaining < INTERRUPT_SLICE_MS => break Ok(false),
                        Ok(false) if interrupted.load(std::sync::atomic::Ordering::Acquire) => {
                            break Err((DEFERRED as usize) << 1);
                        }
                        Ok(false) => continue,
                        Err(code) => break Err(code),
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
            #[cfg(windows)]
            if matches!(*socket, Socket::Pipe(_)) {
                return (CANNOT_PARK as usize) << 1;
            }
            // A child process: wait for its handle, not for socket readiness.
            #[cfg(windows)]
            let waitable = matches!(*socket, Socket::Process(_));
            #[cfg(unix)]
            let waitable = false;
            let fd = socket.handle();
            let Some((team, id)) = (unsafe { super::team::io_park(exec, delay) }) else {
                return (CANNOT_PARK as usize) << 1;
            };
            let registered = if waitable {
                super::netpoll::register_wait(fd, team, id, socket)
            } else {
                super::netpoll::register(direction, fd, team, id, socket)
            };
            match registered {
                Ok(()) => {
                    // Closed while registering: operation 3 may have looked
                    // for waiters before this one arrived.
                    if !is_open(handle) {
                        super::netpoll::closing(fd);
                    }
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
                fixnum(fd).and_then(|f| Handle::try_from(f).ok()),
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
            let write = write != exec.nil;
            loop {
                // The octets stay on the Lisp heap only for this call, while
                // the fiber runs: no buffer is exposed across a park.
                let result = match &*socket {
                    Socket::Connection(stream) => sys::transfer_now(stream.handle(), bytes, write),
                    #[cfg(unix)]
                    Socket::Pipe(pipe) => sys::pipe_transfer(pipe.handle(), bytes, write),
                    #[cfg(windows)]
                    Socket::Pipe(_) => {
                        if !unsafe { super::team::can_park(exec) } {
                            return (CANNOT_PARK as usize) << 1;
                        }
                        let socket = Arc::clone(&socket);
                        return unsafe { pipes::transfer(exec, handle, socket, bytes, start as usize, write) };
                    }
                    _ => return CLOSED,
                };
                match result {
                    Ok(n) => break (start as usize + n) << 1,
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) if e.kind() == ErrorKind::WouldBlock => break (WOULD_BLOCK as usize) << 1,
                    Err(e) => break failure(&e),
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
            let kind = if datagram == exec.nil { SOCK_STREAM } else { SOCK_DGRAM };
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
            #[cfg(windows)]
            if matches!(*socket, Socket::Pipe(_) | Socket::Process(_)) {
                return (CANNOT_PARK as usize) << 1;
            }
            let fd = socket.handle();
            match super::netpoll::register(direction, fd, team, id, socket) {
                Ok(()) => {
                    if !is_open(handle) {
                        super::netpoll::closing(fd);
                    }
                    (fd as usize) << 1
                }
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
            Some(socket) => (socket.handle() as usize) << 1,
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
            let Some(addresses) = (unsafe { resolve_parked(exec, &host, port, SOCK_DGRAM) }) else {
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
            match sys::bind_to(d.handle(), &raw, len) {
                Ok(()) => truth(exec, true),
                Err(code) => code,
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
                let Some(addresses) = (unsafe { resolve_parked(exec, &host, port, SOCK_DGRAM) }) else {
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
            let sent = blocking(handle, d.handle(), true, || d.write_timeout().ok().flatten(), || match target {
                Some(address) => d.send_to(bytes, address),
                None => d.send(bytes),
            });
            match sent {
                Ok(n) => n << 1,
                Err(code) => code,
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
            let received = blocking(handle, d.handle(), false, || d.read_timeout().ok().flatten(), || sys::receive_from(d, bytes));
            let (count, sender) = match received {
                Ok(received) => received,
                Err(code) => return code,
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
            match socket_option(socket.handle(), code, new) {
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
            Socket::Listener(l) => accept(first, l, true).is_err(),
            _ => false,
        });
        std::thread::sleep(Duration::from_millis(50));
        assert!(!blocked.is_finished());
        let socket = table().open.remove(&(first >> 1)).unwrap();
        sys::shut(socket.handle());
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
        assert_eq!((code as isize) >> 1, -(sys::EADDRINUSE as isize));
        assert_eq!(error_kind(sys::EADDRINUSE), 10);
    }

    #[test]
    fn accept_without_waiting_and_accepted_streams_block() {
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, true, None).unwrap();
        let address = l.local_addr().unwrap();
        let id = register(Socket::Listener(l));
        let socket = lookup(id).unwrap();
        let Socket::Listener(l) = &*socket else { unreachable!() };
        assert!(accept(id, l, false).unwrap().is_none());
        let _client = TcpStream::connect(address).unwrap();
        let server = accept(id, l, true).unwrap().unwrap();
        let timeout = Some(Duration::from_millis(20));
        server.set_read_timeout(timeout).unwrap();
        // A read that did not wait would answer at once; this one times out.
        let start = Instant::now();
        let read = transfer(id, &server, false, &mut [0u8], |_| server.read_timeout().ok().flatten());
        assert_eq!(read, Err((TIMED_OUT as usize) << 1));
        assert!(start.elapsed() >= Duration::from_millis(15));
        table().open.remove(&(id >> 1));
    }

    #[test]
    fn options_read_back() {
        let d = datagram(false).unwrap();
        let fd = d.handle();
        let on = Some(OptionValue::Flag(true));
        assert_eq!(socket_option(fd, 3, on), Ok(OptionValue::Flag(true)));
        let us = OptionValue::Micros(Some(1_500_000));
        let expected = OptionValue::Micros(Some(1_500_000));
        assert_eq!(socket_option(fd, 4, Some(us)), Ok(expected));
        let none = Some(OptionValue::Micros(None));
        assert_eq!(socket_option(fd, 4, none), Ok(OptionValue::Micros(None)));
        // TCP_NODELAY does not apply to UDP. Linux says so; Winsock may
        // call the argument invalid instead.
        let code = socket_option(fd, 0, None).unwrap_err() as isize >> 1;
        let kind = error_kind(-code as i32);
        assert!(matches!(kind, 4 | 7 | 9), "errno {} has kind {kind}", -code);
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
