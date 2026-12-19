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
//!
//! A timeout of NIL means none. Operation 6 with 0 clears the timeout;
//! operation 7 waits indefinitely for a negative timeout and polls for 0.
//! An address fills the first 4 (IPv4) or 16 (IPv6) octets and returns
//! PORT * 32 + LENGTH. Failures return a negative fixnum: -errno, or
//! [`UNRESOLVED`] for a host that did not resolve, or [`TIMED_OUT`] when a
//! receive or connect timeout expired. A handle that is closed, unknown or
//! of the wrong kind fails with EBADF.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::collections::HashMap;
use std::io::{ErrorKind, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::os::fd::{AsRawFd, FromRawFd, RawFd};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

/// A host that did not resolve carries no errno.
const UNRESOLVED: isize = -65536;
/// A receive or connect timeout expired.
const TIMED_OUT: isize = -65537;
/// A wait deferred to the thread's next park. Yield, then ask again.
const DEFERRED: isize = -65538;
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
const SOCK_CLOEXEC: i32 = 0o2000000;
const SOL_SOCKET: i32 = 1;
const SO_REUSEADDR: i32 = 2;
const SHUT_RDWR: i32 = 2;
const POLLIN: i16 = 1;

enum Socket {
    Listener(TcpListener),
    Connection(TcpStream),
}

impl Socket {
    fn fd(&self) -> RawFd {
        match self {
            Self::Listener(l) => l.as_raw_fd(),
            Self::Connection(c) => c.as_raw_fd(),
        }
    }
}

#[derive(Default)]
struct Table {
    next: usize,
    open: HashMap<usize, Arc<Socket>>,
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

/// A bound, listening socket. std binds with SO_REUSEADDR and a fixed
/// backlog, so the listener is created here to honour both requests.
fn listener(address: SocketAddr, backlog: i32, reuse: bool) -> Result<TcpListener, usize> {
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
    let domain = if address.is_ipv4() { AF_INET } else { AF_INET6 };
    let fd = unsafe { socket(i32::from(domain), SOCK_STREAM | SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(os_failure());
    }
    // The listener owns the descriptor from here, so every exit closes it.
    let owned = unsafe { TcpListener::from_raw_fd(fd) };
    let flag = i32::from(reuse).to_ne_bytes();
    if unsafe { setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, flag.as_ptr(), 4) } != 0
        || unsafe { bind(fd, raw.as_ptr(), len) } != 0
        || unsafe { listen(fd, backlog) } != 0
    {
        return Err(os_failure());
    }
    Ok(owned)
}

fn address(exec: &mut Execution, heap: &mut ConsSpace, name: SocketAddr, octets: usize) -> usize {
    let bytes: Vec<u8> = match name.ip() {
        std::net::IpAddr::V4(ip) => ip.octets().to_vec(),
        std::net::IpAddr::V6(ip) => ip.octets().to_vec(),
    };
    match heap.objects.octet_slice_mut(octets) {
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

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    let text = |v| {
        heap.string_value(v).or_else(|| {
            literals
                .iter()
                .find(|s| s.tagged() == v)
                .map(PackedString::text)
        })
    };
    let fixnum = |v: usize| (v & 1 == 0).then_some((v as isize) >> 1);
    let truth = |exec: &Execution, b: bool| if b { 2 } else { exec.nil };
    let Some((&op, args)) = args.split_first() else {
        exec.pending = exec.type_error;
        return 0;
    };
    let op = fixnum(op);
    // Opening a socket is the network permission; using one is not.
    if matches!(op, Some(0..=2)) && !exec.network {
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
            let addresses = match (host.as_str(), port).to_socket_addrs() {
                Ok(a) => a,
                Err(_) => return (UNRESOLVED as usize) << 1,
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
        (Some(1), &[host, port, backlog, reuse]) => {
            let (Some(host), Some(port), Some(backlog)) = (
                text(host),
                fixnum(port).and_then(|p| u16::try_from(p).ok()),
                fixnum(backlog).and_then(|b| i32::try_from(b).ok()),
            ) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let addresses = match (host.as_str(), port).to_socket_addrs() {
                Ok(a) => a,
                Err(_) => return (UNRESOLVED as usize) << 1,
            };
            let mut last = (UNRESOLVED as usize) << 1;
            for address in addresses {
                match listener(address, backlog, reuse != exec.nil) {
                    Ok(l) => return register(Socket::Listener(l)),
                    Err(code) => last = code,
                }
            }
            last
        }
        (Some(2), &[handle]) => match lookup(handle).as_deref() {
            Some(Socket::Listener(l)) => loop {
                match l.accept() {
                    Ok((stream, _)) => break register(Socket::Connection(stream)),
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) => break failure(&e),
                }
            },
            _ => CLOSED,
        },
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
            let Socket::Connection(stream) = &*socket else {
                return CLOSED;
            };
            let (Some(start), Some(end)) = (fixnum(start), fixnum(end)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(bytes) = heap
                .objects
                .octet_slice_mut(octets)
                .and_then(|v| v.get_mut(usize::try_from(start).ok()?..usize::try_from(end).ok()?))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            let mut stream = stream;
            loop {
                let result = if op == 4 {
                    stream.read(bytes)
                } else {
                    stream.write_all(bytes).map(|()| bytes.len())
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
                match &*socket {
                    Socket::Connection(c) => c
                        .read_timeout()
                        .ok()
                        .flatten()
                        .map_or(-1, |d| isize::try_from(d.as_millis()).unwrap_or(isize::MAX)),
                    _ => -1,
                }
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
        (Some(op @ (8 | 9)), &[handle, octets]) => {
            let Some(socket) = lookup(handle) else {
                return CLOSED;
            };
            let name = match (&*socket, op) {
                (Socket::Listener(l), 8) => l.local_addr(),
                (Socket::Connection(c), 8) => c.local_addr(),
                (Socket::Connection(c), _) => c.peer_addr(),
                _ => return CLOSED,
            };
            match name {
                Ok(name) => address(exec, heap, name, octets),
                Err(e) => failure(&e),
            }
        }
        (Some(10), &[errno]) => {
            let Some(errno) = fixnum(errno).and_then(|e| i32::try_from(e).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let message = std::io::Error::from_raw_os_error(errno).to_string();
            allocation_result(exec, heap.string(&message), heap.objects.due())
        }
        (Some(11), &[handle]) => match lookup(handle) {
            Some(socket) => (socket.fd() as usize) << 1,
            None => CLOSED,
        },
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
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, true).unwrap();
        let port = l.local_addr().unwrap().port();
        let first = register(Socket::Listener(l));
        let waiter = lookup(first).unwrap();
        let blocked = std::thread::spawn(move || match &*waiter {
            Socket::Listener(l) => l.accept().is_err(),
            Socket::Connection(_) => false,
        });
        std::thread::sleep(Duration::from_millis(50));
        let socket = table().open.remove(&(first >> 1)).unwrap();
        unsafe { shutdown(socket.fd(), SHUT_RDWR) };
        drop(socket);
        assert!(blocked.join().unwrap());
        assert!(lookup(first).is_none());
        let second = register(Socket::Listener(
            listener(format!("127.0.0.1:{port}").parse().unwrap(), 5, true).unwrap(),
        ));
        assert_ne!(first, second);
        table().open.remove(&(second >> 1));
    }

    #[test]
    fn listener_errors_carry_errno() {
        let l = listener("127.0.0.1:0".parse().unwrap(), 5, false).unwrap();
        let taken = l.local_addr().unwrap();
        let code = listener(taken, 5, false).unwrap_err();
        assert_eq!((code as isize) >> 1, -98); // EADDRINUSE
    }
}
