// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The poller on Windows, after OpenJDK's WEPollPoller and the wepoll
//! library under it. Windows has no epoll, but the AFD driver behind
//! Winsock answers IOCTL_AFD_POLL: a one-shot readiness poll on a socket
//! that completes through an I/O completion port. One thread waits on the
//! port and wakes the fibers, as the Linux poller threads do.
//!
//! wepoll keeps at most one AFD poll outstanding per socket (wepoll issue
//! 35: a second one on the same socket can be lost), so this does too.
//! The poll asks for the union of what the socket's readers and writers
//! wait for. A waiter that needs an event the outstanding poll does not
//! cover cancels it; the poller thread then resubmits with the new union
//! once the cancelled poll completes. OpenJDK avoids the question by not
//! polling for writes on Windows at all, retrying writes after a sleep.
//!
//! The kernel writes the poll's status and result into its block, so a
//! block lives at a fixed address from submission until its completion
//! arrives, even when it was cancelled or its socket closed meanwhile.
//! Nothing on the Lisp heap is handed to the kernel. A completion is
//! matched to its socket by the block's identity, not the handle value,
//! so a closed socket's late completion cannot wake waiters on a new
//! socket that reuses the handle.
//!
//! The AFD poll tests the socket's state when it is submitted, so an
//! event between a fiber's failed attempt and its registration completes
//! the poll at once: no wakeup is lost. Lock order: the registry, then
//! the team state, then the fired set, as on Linux.
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

type Handle = super::super::sockets::Handle;

const AFD_POLL_RECEIVE: u32 = 0x0001;
const AFD_POLL_SEND: u32 = 0x0004;
const AFD_POLL_DISCONNECT: u32 = 0x0008;
const AFD_POLL_ABORT: u32 = 0x0010;
const AFD_POLL_LOCAL_CLOSE: u32 = 0x0020;
const AFD_POLL_ACCEPT: u32 = 0x0080;
const AFD_POLL_CONNECT_FAIL: u32 = 0x0100;

/// What wakes a reader: data, a connection to accept, end of file, or
/// an error or close, after which the retried operation reports it.
const READ_EVENTS: u32 = AFD_POLL_RECEIVE
    | AFD_POLL_ACCEPT
    | AFD_POLL_DISCONNECT
    | AFD_POLL_ABORT
    | AFD_POLL_LOCAL_CLOSE;
/// What wakes a writer: room to send (also a completed connect), or a
/// failed connect, an error or a close.
const WRITE_EVENTS: u32 =
    AFD_POLL_SEND | AFD_POLL_CONNECT_FAIL | AFD_POLL_ABORT | AFD_POLL_LOCAL_CLOSE;

const IOCTL_AFD_POLL: u32 = 0x0001_2024;
const STATUS_SUCCESS: i32 = 0;
const STATUS_PENDING: i32 = 0x103;
const SYNCHRONIZE: u32 = 0x0010_0000;
const FILE_SHARE_READ_WRITE: u32 = 3;
const FILE_OPEN: u32 = 1;
const FILE_SKIP_SET_EVENT_ON_HANDLE: u8 = 2;
const INVALID_HANDLE_VALUE: usize = !0;
const INFINITE: u32 = 0xFFFF_FFFF;
const SIO_BASE_HANDLE: u32 = 0x4800_0022;

#[repr(C)]
struct IoStatusBlock {
    /// NTSTATUS, in a union with a pointer.
    status: i32,
    _high: u32,
    information: usize,
}

#[repr(C)]
struct AfdPollHandleInfo {
    handle: usize,
    events: u32,
    status: i32,
}

#[repr(C)]
struct AfdPollInfo {
    timeout: i64,
    number_of_handles: u32,
    exclusive: u32,
    handles: [AfdPollHandleInfo; 1],
}

#[repr(C)]
struct UnicodeString {
    length: u16,
    maximum_length: u16,
    buffer: *const u16,
}

#[repr(C)]
struct ObjectAttributes {
    length: u32,
    root_directory: usize,
    object_name: *const UnicodeString,
    attributes: u32,
    security_descriptor: *const u8,
    security_quality_of_service: *const u8,
}

#[repr(C)]
struct OverlappedEntry {
    completion_key: usize,
    overlapped: *mut Poll,
    internal: usize,
    bytes: u32,
}

#[link(name = "ntdll")]
unsafe extern "system" {
    fn NtCreateFile(
        handle: *mut usize,
        access: u32,
        attributes: *const ObjectAttributes,
        status: *mut IoStatusBlock,
        allocation: *const i64,
        file_attributes: u32,
        share: u32,
        disposition: u32,
        options: u32,
        extended: *const u8,
        extended_length: u32,
    ) -> i32;
    fn NtDeviceIoControlFile(
        handle: usize,
        event: usize,
        apc: *const u8,
        apc_context: *mut Poll,
        status: *mut IoStatusBlock,
        code: u32,
        input: *const AfdPollInfo,
        input_length: u32,
        output: *mut AfdPollInfo,
        output_length: u32,
    ) -> i32;
    fn NtCancelIoFileEx(
        handle: usize,
        request: *mut IoStatusBlock,
        status: *mut IoStatusBlock,
    ) -> i32;
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn CreateIoCompletionPort(file: usize, port: usize, key: usize, threads: u32) -> usize;
    fn GetQueuedCompletionStatusEx(
        port: usize,
        entries: *mut OverlappedEntry,
        count: u32,
        removed: *mut u32,
        milliseconds: u32,
        alertable: i32,
    ) -> i32;
    fn SetFileCompletionNotificationModes(file: usize, flags: u8) -> i32;
    fn CloseHandle(handle: *mut std::ffi::c_void) -> i32;
}

#[link(name = "ws2_32")]
unsafe extern "system" {
    fn WSAIoctl(
        s: usize,
        code: u32,
        input: *const u8,
        input_length: u32,
        output: *mut usize,
        output_length: u32,
        returned: *mut u32,
        overlapped: *mut u8,
        completion: *const u8,
    ) -> i32;
}

/// One outstanding AFD poll. The kernel owns it from submission to
/// completion; see the module comment.
#[repr(C)]
struct Poll {
    status: IoStatusBlock,
    info: AfdPollInfo,
    /// The socket it polls, as registered.
    socket: Handle,
    /// The events asked for.
    events: u32,
}

/// The kernel's block, owned by the registry: sent between threads only
/// under its lock.
struct Pending(*mut Poll);
unsafe impl Send for Pending {}

struct Waiter {
    team: usize,
    id: usize,
    _socket: Arc<dyn Send + Sync>,
}

#[derive(Default)]
struct Entry {
    /// Waiters by direction: super::READ and super::WRITE.
    waiters: [Vec<Waiter>; 2],
    poll: Option<Pending>,
}

impl Entry {
    fn wanted(&self) -> u32 {
        let mut events = 0;
        if !self.waiters[super::READ].is_empty() {
            events |= READ_EVENTS;
        }
        if !self.waiters[super::WRITE].is_empty() {
            events |= WRITE_EVENTS;
        }
        events
    }
}

#[derive(Default)]
struct Registry {
    sockets: HashMap<Handle, Entry>,
    /// Thread-pool waits on waitable handles (child processes), by handle.
    waits: HashMap<Handle, Vec<Wait>>,
    /// Polls submitted and not yet completed, including cancelled ones
    /// whose entry is gone.
    outstanding: usize,
}

struct Poller {
    port: usize,
    afd: usize,
    registry: Mutex<Registry>,
}

/// A waiter on a waitable handle, through RegisterWaitForSingleObject:
/// the thread pool calls `signalled` once the handle is signalled.
struct Wait {
    team: usize,
    id: usize,
    /// The wait object, for UnregisterWaitEx.
    object: usize,
    /// What `signalled` gets, freed once the wait is unregistered.
    context: *mut (Handle, usize),
    _socket: Arc<dyn Send + Sync>,
}
// The context is only touched under the registry lock or after
// UnregisterWaitEx has waited out the callback.
unsafe impl Send for Wait {}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn RegisterWaitForSingleObject(
        object: *mut usize,
        handle: usize,
        callback: unsafe extern "system" fn(*mut std::ffi::c_void, u8),
        context: *mut std::ffi::c_void,
        milliseconds: u32,
        flags: u32,
    ) -> i32;
    fn UnregisterWaitEx(object: usize, completion: usize) -> i32;
    fn GetLastError() -> u32;
}
const WT_EXECUTEONLYONCE: u32 = 0x8;

/// The thread pool's callback: the handle is signalled. Wake the waiter
/// if it is still registered, as an event would.
unsafe extern "system" fn signalled(context: *mut std::ffi::c_void, _timed_out: u8) {
    let (fd, id) = unsafe { *context.cast::<(Handle, usize)>() };
    let Some(poller) = poller() else {
        return;
    };
    let registry = poller.registry.lock().unwrap();
    if let Some(wait) = registry.waits.get(&fd).and_then(|list| list.iter().find(|w| w.id == id)) {
        unsafe { super::super::team::io_wake(wait.team, wait.id) };
        fired().insert(wait.id);
    }
}

/// Unregister WAIT, waiting for a callback in progress, and free its
/// context. Call it without the registry lock, which the callback takes.
fn unregister(wait: Wait) {
    unsafe { UnregisterWaitEx(wait.object, INVALID_HANDLE_VALUE) };
    drop(unsafe { Box::from_raw(wait.context) });
}

/// Park ID on FD, a waitable handle such as a child process's, until it
/// is signalled. The thread pool waits for it, so no thread of ours does.
pub(in super::super) fn register_wait(
    fd: Handle,
    team: usize,
    id: usize,
    socket: Arc<dyn Send + Sync>,
) -> Result<(), i32> {
    let Some(poller) = poller() else {
        return Err(38);
    };
    let context = Box::into_raw(Box::new((fd, id)));
    // Hold the lock while registering, so the callback, which takes it,
    // finds this wait however soon the handle is signalled.
    let mut registry = poller.registry.lock().unwrap();
    let mut object = 0;
    let ok = unsafe { RegisterWaitForSingleObject(&mut object, fd, signalled, context.cast(), INFINITE, WT_EXECUTEONLYONCE) };
    if ok == 0 {
        drop(unsafe { Box::from_raw(context) });
        return Err(unsafe { GetLastError() } as i32);
    }
    registry.waits.entry(fd).or_default().push(Wait { team, id, object, context, _socket: socket });
    Ok(())
}

/// Waiters an event reached, until they arm or deregister.
fn fired() -> MutexGuard<'static, HashSet<usize>> {
    static FIRED: OnceLock<Mutex<HashSet<usize>>> = OnceLock::new();
    FIRED
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Take ID's fired mark: whether an event reached it since it last armed
/// or deregistered.
pub(in super::super) fn take_fired(id: usize) -> bool {
    fired().remove(&id)
}

/// The poller, started on first use, or None when this Windows (or wine)
/// cannot open the AFD device: fibers then wait as threads do.
fn poller() -> Option<&'static Poller> {
    static POLLER: OnceLock<Option<Poller>> = OnceLock::new();
    let poller = POLLER.get_or_init(open).as_ref()?;
    static STARTED: std::sync::Once = std::sync::Once::new();
    STARTED.call_once(|| {
        std::thread::Builder::new()
            .name("egcl-poller".into())
            .spawn(move || poller.run())
            .expect("start the I/O poller thread");
    });
    Some(poller)
}

/// A completion port and an AFD device handle bound to it. Opening
/// \Device\Afd with no extended attributes gives a handle to the driver
/// that is not itself a socket.
fn open() -> Option<Poller> {
    let port = unsafe { CreateIoCompletionPort(INVALID_HANDLE_VALUE, 0, 0, 1) };
    if port == 0 {
        return None;
    }
    let name: Vec<u16> = r"\Device\Afd\Egcl".encode_utf16().collect();
    let name = UnicodeString {
        length: (name.len() * 2) as u16,
        maximum_length: (name.len() * 2) as u16,
        buffer: name.as_ptr(),
    };
    let attributes = ObjectAttributes {
        length: std::mem::size_of::<ObjectAttributes>() as u32,
        root_directory: 0,
        object_name: &name,
        attributes: 0,
        security_descriptor: std::ptr::null(),
        security_quality_of_service: std::ptr::null(),
    };
    let mut afd = 0;
    let mut status = IoStatusBlock {
        status: 0,
        _high: 0,
        information: 0,
    };
    let created = unsafe {
        NtCreateFile(
            &mut afd,
            SYNCHRONIZE,
            &attributes,
            &mut status,
            std::ptr::null(),
            0,
            FILE_SHARE_READ_WRITE,
            FILE_OPEN,
            0,
            std::ptr::null(),
            0,
        )
    };
    let bound = created == STATUS_SUCCESS
        && unsafe { CreateIoCompletionPort(afd, port, 0, 0) } != 0
        && unsafe { SetFileCompletionNotificationModes(afd, FILE_SKIP_SET_EVENT_ON_HANDLE) } != 0;
    if !bound {
        if created == STATUS_SUCCESS {
            unsafe { CloseHandle(afd as *mut _) };
        }
        unsafe { CloseHandle(port as *mut _) };
        return None;
    }
    Some(Poller {
        port,
        afd,
        registry: Mutex::new(Registry::default()),
    })
}

/// The base provider socket under SOCKET, which AFD polls. A layered
/// service provider may wrap it; without one they are the same.
fn base(socket: Handle) -> usize {
    let mut base = socket;
    let mut returned = 0;
    let failed = unsafe {
        WSAIoctl(
            socket,
            SIO_BASE_HANDLE,
            std::ptr::null(),
            0,
            &mut base,
            std::mem::size_of::<usize>() as u32,
            &mut returned,
            std::ptr::null_mut(),
            std::ptr::null(),
        )
    } != 0;
    if failed { socket } else { base }
}

/// Wake every waiter of LIST, marking each as fired.
fn wake(list: &mut Vec<Waiter>) {
    for waiter in list.drain(..) {
        unsafe { super::super::team::io_wake(waiter.team, waiter.id) };
        fired().insert(waiter.id);
    }
}

impl Poller {
    /// Submit a poll for SOCKET's wanted events, or wake its waiters at
    /// once if AFD refuses: their retried operation reports why.
    fn submit(&self, registry: &mut Registry, socket: Handle) {
        let Some(entry) = registry.sockets.get_mut(&socket) else {
            return;
        };
        let events = entry.wanted();
        if events == 0 || entry.poll.is_some() {
            return;
        }
        let poll = Box::into_raw(Box::new(Poll {
            status: IoStatusBlock {
                status: STATUS_PENDING,
                _high: 0,
                information: 0,
            },
            info: AfdPollInfo {
                timeout: i64::MAX,
                number_of_handles: 1,
                exclusive: 0,
                handles: [AfdPollHandleInfo {
                    handle: base(socket),
                    events,
                    status: 0,
                }],
            },
            socket,
            events,
        }));
        let size = std::mem::size_of::<AfdPollInfo>() as u32;
        let status = unsafe {
            NtDeviceIoControlFile(
                self.afd,
                0,
                std::ptr::null(),
                poll,
                &raw mut (*poll).status,
                IOCTL_AFD_POLL,
                &raw const (*poll).info,
                size,
                &raw mut (*poll).info,
                size,
            )
        };
        // Success and pending both complete through the port.
        if status == STATUS_SUCCESS || status == STATUS_PENDING {
            entry.poll = Some(Pending(poll));
            registry.outstanding += 1;
        } else {
            drop(unsafe { Box::from_raw(poll) });
            let [readers, writers] = &mut entry.waiters;
            wake(readers);
            wake(writers);
            registry.sockets.remove(&socket);
        }
    }

    /// Ask the kernel to complete SOCKET's outstanding poll now, if any.
    /// Its completion still arrives through the port.
    fn cancel(&self, entry: &Entry) {
        if let Some(Pending(poll)) = entry.poll {
            if unsafe { std::ptr::read_volatile(&raw const (*poll).status.status) }
                == STATUS_PENDING
            {
                let mut status = IoStatusBlock {
                    status: 0,
                    _high: 0,
                    information: 0,
                };
                unsafe { NtCancelIoFileEx(self.afd, &raw mut (*poll).status, &mut status) };
            }
        }
    }

    fn run(&self) {
        let mut entries: [OverlappedEntry; 64] = unsafe { std::mem::zeroed() };
        loop {
            let mut n = 0;
            let ok = unsafe {
                GetQueuedCompletionStatusEx(
                    self.port,
                    entries.as_mut_ptr(),
                    64,
                    &mut n,
                    INFINITE,
                    0,
                )
            };
            if ok == 0 {
                // Leave waiters to their deadlines rather than spin.
                std::thread::sleep(std::time::Duration::from_millis(10));
                continue;
            }
            let mut registry = self.registry.lock().unwrap();
            for entry in &entries[..n as usize] {
                let poll = unsafe { Box::from_raw(entry.overlapped) };
                registry.outstanding -= 1;
                let socket = poll.socket;
                // An entry lives until its poll completes, so this matches;
                // check rather than trust it.
                let Some(state) = registry.sockets.get_mut(&socket) else {
                    continue;
                };
                if !state
                    .poll
                    .as_ref()
                    .is_some_and(|p| std::ptr::eq(p.0, entry.overlapped))
                {
                    continue;
                }
                state.poll = None;
                let events = match poll.status.status {
                    STATUS_SUCCESS if poll.info.number_of_handles > 0 => {
                        poll.info.handles[0].events
                    }
                    STATUS_SUCCESS => 0,
                    // Cancelled to change what it asks for: nothing fired.
                    s if s as u32 == 0xC000_0120 => 0,
                    // Any other failure: let the waiters find out.
                    _ => READ_EVENTS | WRITE_EVENTS,
                };
                if events & READ_EVENTS != 0 {
                    wake(&mut state.waiters[super::READ]);
                }
                if events & WRITE_EVENTS != 0 {
                    wake(&mut state.waiters[super::WRITE]);
                }
                if state.wanted() == 0 {
                    registry.sockets.remove(&socket);
                } else {
                    self.submit(&mut registry, socket);
                }
            }
        }
    }
}

pub(in super::super) fn register(
    direction: usize,
    fd: Handle,
    team: usize,
    id: usize,
    socket: Arc<dyn Send + Sync>,
) -> Result<(), i32> {
    let Some(poller) = poller() else {
        return Err(38); // ENOSYS: the caller waits as a thread does.
    };
    let mut registry = poller.registry.lock().unwrap();
    let entry = registry.sockets.entry(fd).or_default();
    let list = &mut entry.waiters[direction];
    list.retain(|w| w.id != id);
    list.push(Waiter {
        team,
        id,
        _socket: socket,
    });
    match &entry.poll {
        // Covered already.
        Some(Pending(poll)) if unsafe { (**poll).events } & entry.wanted() == entry.wanted() => {}
        // The poller resubmits with the new union when this completes.
        Some(_) => poller.cancel(entry),
        None => poller.submit(&mut registry, fd),
    }
    Ok(())
}

/// How many waiters are registered in both directions, and polls not yet
/// completed, for tests.
pub(in super::super) fn registered() -> usize {
    let held = poller().map_or(0, |p| {
        let registry = p.registry.lock().unwrap();
        let waiting: usize = registry
            .sockets
            .values()
            .map(|e| e.waiters.iter().map(Vec::len).sum::<usize>())
            .sum();
        let waits: usize = registry.waits.values().map(Vec::len).sum();
        waiting + waits + registry.outstanding
    });
    held + fired().len()
}

/// FD is closing: wake its waiters, as an event would. Shutting a
/// listener down does not complete its AFD poll, and a waiter's reference
/// keeps the socket itself open. The entry stays until the cancelled poll
/// completes, as in `deregister`.
pub(in super::super) fn closing(fd: Handle) {
    let Some(poller) = poller() else {
        return;
    };
    let mut registry = poller.registry.lock().unwrap();
    for wait in registry.waits.get(&fd).into_iter().flatten() {
        unsafe { super::super::team::io_wake(wait.team, wait.id) };
        fired().insert(wait.id);
    }
    let Some(entry) = registry.sockets.get_mut(&fd) else {
        return;
    };
    let [readers, writers] = &mut entry.waiters;
    let woken: Vec<Waiter> = readers.drain(..).chain(writers.drain(..)).collect();
    for waiter in &woken {
        unsafe { super::super::team::io_wake(waiter.team, waiter.id) };
        fired().insert(waiter.id);
    }
    match entry.poll {
        Some(_) => poller.cancel(entry),
        None => drop(registry.sockets.remove(&fd)),
    }
    drop(registry);
    drop(woken);
}

pub(in super::super) fn deregister(direction: usize, fd: Handle, id: usize) {
    let Some(poller) = poller() else {
        return;
    };
    let mut registry = poller.registry.lock().unwrap();
    fired().remove(&id);
    // A wait on a waitable handle: unregister it once the lock is free.
    if let Some(list) = registry.waits.get_mut(&fd)
        && let Some(at) = list.iter().position(|w| w.id == id)
    {
        let wait = list.swap_remove(at);
        if list.is_empty() {
            registry.waits.remove(&fd);
        }
        drop(registry);
        unregister(wait);
        return;
    }
    let Some(entry) = registry.sockets.get_mut(&fd) else {
        return;
    };
    let (mine, rest): (Vec<Waiter>, Vec<Waiter>) = std::mem::take(&mut entry.waiters[direction])
        .into_iter()
        .partition(|w| w.id == id);
    entry.waiters[direction] = rest;
    // Still polled for nobody: this fiber woke for another reason. Cancel
    // the poll; its completion frees the block and the entry. The entry
    // stays until then, so a new registration on this handle (even after
    // the socket closes and the handle is reused) waits for the
    // completion instead of submitting a second poll beside it.
    if entry.wanted() == 0 {
        match entry.poll {
            Some(_) => poller.cancel(entry),
            None => drop(registry.sockets.remove(&fd)),
        }
    }
    drop(registry);
    drop(mine);
}
