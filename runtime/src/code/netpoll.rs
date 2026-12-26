// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Readiness waits for fibers, after OpenJDK's sun.nio.ch.Poller in its
//! SYSTEM_THREADS mode. A fiber whose socket operation would block
//! registers the descriptor here and parks. A poller thread waits in
//! epoll_wait (kevent on macOS) and wakes each registered fiber through
//! its carrier's queue, so the carrier runs other fibers meanwhile.
//!
//! Reads and writes have separate epoll instances and threads, as in the
//! JDK, so one fiber can wait to read a socket while another waits to
//! write it. Registrations are one-shot (EPOLLONESHOT): an event wakes
//! every fiber waiting on that descriptor in that direction, each of
//! which retries its operation and registers again if it must.
//!
//! The poller never touches the Lisp heap. A waiter keeps a reference
//! to its socket, so the descriptor cannot be closed and reused while it
//! is registered; closing a socket shuts it down, which epoll reports as
//! a hangup, and the woken fiber then finds the handle closed.
//!
//! The poller wakes fibers while holding the registry lock, and a fiber
//! removes its own registration under the same lock when it resumes. A
//! fiber that has deregistered can therefore receive no stale wakeup.
//! Lock order: registry, then the team state, then the fired set.
//!
//! A waiter can register several descriptors for one park (socket
//! operation 32), arming the park only with the last (operation 21). An
//! event on an earlier one would find nothing armed to wake, so the
//! poller also marks the waiter as fired, as LockSupport.unpark leaves a
//! permit; arming takes the mark and, if it was set, disarms at once.

/// Wait until the descriptor is readable (or has hung up).
pub(super) const READ: usize = 0;
/// Wait until the descriptor is writable.
pub(super) const WRITE: usize = 1;

/// The poll system calls: epoll on Linux, kqueue on macOS.
#[cfg(target_os = "linux")]
mod sys {
    pub(super) fn create() -> i32 {
        unsafe { libc::epoll_create1(libc::EPOLL_CLOEXEC) }
    }

    /// Wait for events and put the ready descriptors in FDS. False on an
    /// error other than an interrupted wait.
    pub(super) fn wait(queue: i32, fds: &mut Vec<i32>) -> bool {
        let mut events = [libc::epoll_event { events: 0, u64: 0 }; 64];
        let n = unsafe { libc::epoll_wait(queue, events.as_mut_ptr(), 64, -1) };
        if n < 0 {
            return std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted;
        }
        fds.extend(events[..n as usize].iter().map(|e| { e.u64 } as i32));
        true
    }

    /// Arm (or rearm) the one-shot registration of FD.
    pub(super) fn arm(queue: i32, direction: usize, fd: i32) -> Result<(), i32> {
        let wanted = if direction == super::READ { libc::EPOLLIN } else { libc::EPOLLOUT };
        let mut event = libc::epoll_event {
            events: (wanted | libc::EPOLLONESHOT) as u32,
            u64: fd as u64,
        };
        if unsafe { libc::epoll_ctl(queue, libc::EPOLL_CTL_MOD, fd, &mut event) } == 0 {
            return Ok(());
        }
        let errno = std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EINVAL);
        if errno != libc::ENOENT {
            return Err(errno);
        }
        if unsafe { libc::epoll_ctl(queue, libc::EPOLL_CTL_ADD, fd, &mut event) } == 0 {
            Ok(())
        } else {
            Err(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EINVAL))
        }
    }

    pub(super) fn remove(queue: i32, _direction: usize, fd: i32) {
        unsafe { libc::epoll_ctl(queue, libc::EPOLL_CTL_DEL, fd, std::ptr::null_mut()) };
    }
}

/// kqueue filters are per direction, so each poller watches one. A
/// shutdown reports EV_EOF on the read filter, as epoll reports a hangup.
#[cfg(target_os = "macos")]
mod sys {
    fn change(fd: i32, direction: usize, flags: u16) -> libc::kevent {
        libc::kevent {
            ident: fd as usize,
            filter: if direction == super::READ { libc::EVFILT_READ } else { libc::EVFILT_WRITE },
            flags,
            fflags: 0,
            data: 0,
            udata: std::ptr::null_mut(),
        }
    }

    pub(super) fn create() -> i32 {
        let queue = unsafe { libc::kqueue() };
        if queue >= 0 {
            unsafe { libc::fcntl(queue, libc::F_SETFD, libc::FD_CLOEXEC) };
        }
        queue
    }

    pub(super) fn wait(queue: i32, fds: &mut Vec<i32>) -> bool {
        let mut events = [change(0, super::READ, 0); 64];
        let n = unsafe {
            libc::kevent(queue, std::ptr::null(), 0, events.as_mut_ptr(), 64, std::ptr::null())
        };
        if n < 0 {
            return std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted;
        }
        fds.extend(events[..n as usize].iter().map(|e| e.ident as i32));
        true
    }

    pub(super) fn arm(queue: i32, direction: usize, fd: i32) -> Result<(), i32> {
        let event = change(fd, direction, libc::EV_ADD | libc::EV_ENABLE | libc::EV_ONESHOT);
        if unsafe { libc::kevent(queue, &event, 1, std::ptr::null_mut(), 0, std::ptr::null()) } == 0 {
            Ok(())
        } else {
            Err(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EINVAL))
        }
    }

    pub(super) fn remove(queue: i32, direction: usize, fd: i32) {
        let event = change(fd, direction, libc::EV_DELETE);
        unsafe { libc::kevent(queue, &event, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
mod imp {
    use super::sys;
    use std::collections::{HashMap, HashSet};
    use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

    /// Waiters an event reached, until they arm or deregister.
    fn fired() -> MutexGuard<'static, HashSet<usize>> {
        static FIRED: OnceLock<Mutex<HashSet<usize>>> = OnceLock::new();
        FIRED.get_or_init(Default::default).lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Take ID's fired mark: whether an event reached it since it last
    /// armed or deregistered.
    pub(in super::super) fn take_fired(id: usize) -> bool {
        fired().remove(&id)
    }

    struct Waiter {
        team: usize,
        id: usize,
        _socket: Arc<dyn Send + Sync>,
    }

    struct Poller {
        queue: i32,
        direction: usize,
        waiters: Mutex<HashMap<i32, Vec<Waiter>>>,
    }

    fn pollers() -> Option<&'static [Poller; 2]> {
        static POLLERS: OnceLock<Option<[Poller; 2]>> = OnceLock::new();
        POLLERS
            .get_or_init(|| {
                let make = |direction: usize| {
                    let queue = sys::create();
                    (queue >= 0).then(|| Poller {
                        queue,
                        direction,
                        waiters: Mutex::new(HashMap::new()),
                    })
                };
                let pollers = [make(super::READ)?, make(super::WRITE)?];
                Some(pollers)
            })
            .as_ref()
            .inspect(|pollers| {
                static STARTED: std::sync::Once = std::sync::Once::new();
                STARTED.call_once(|| {
                    for (i, name) in ["egcl-read-poller", "egcl-write-poller"].into_iter().enumerate() {
                        let poller: &'static Poller = &pollers[i];
                        std::thread::Builder::new()
                            .name(name.into())
                            .spawn(move || poller.run())
                            .expect("start the I/O poller thread");
                    }
                });
            })
    }

    impl Poller {
        fn run(&self) {
            let mut fds = Vec::with_capacity(64);
            loop {
                fds.clear();
                if !sys::wait(self.queue, &mut fds) {
                    // Leave waiters to their deadlines rather than spin.
                    std::thread::sleep(std::time::Duration::from_millis(10));
                    continue;
                }
                let mut waiters = self.waiters.lock().unwrap();
                for &fd in &fds {
                    for waiter in waiters.remove(&fd).unwrap_or_default() {
                        unsafe { super::super::team::io_wake(waiter.team, waiter.id) };
                        fired().insert(waiter.id);
                    }
                }
            }
        }
    }

    pub(in super::super) fn register(
        direction: usize,
        fd: i32,
        team: usize,
        id: usize,
        socket: Arc<dyn Send + Sync>,
    ) -> Result<(), i32> {
        let Some(poller) = pollers().and_then(|p| p.get(direction)) else {
            return Err(libc::ENOSYS);
        };
        let mut waiters = poller.waiters.lock().unwrap();
        let list = waiters.entry(fd).or_default();
        list.retain(|w| w.id != id);
        list.push(Waiter { team, id, _socket: socket });
        sys::arm(poller.queue, poller.direction, fd).inspect_err(|_| {
            let list = waiters.get_mut(&fd).unwrap();
            list.retain(|w| w.id != id);
            if list.is_empty() {
                waiters.remove(&fd);
            }
        })
    }

    /// How many waiters are registered in both directions, for tests.
    pub(in super::super) fn registered() -> usize {
        let waiting: usize = pollers()
            .map_or(0, |p| p.iter().map(|p| p.waiters.lock().unwrap().values().map(Vec::len).sum::<usize>()).sum());
        waiting + fired().len()
    }

    /// FD is closing. On Linux its shutdown already wakes epoll waiters as
    /// a hangup. kqueue reports nothing when a listener shuts down, so on
    /// macOS wake FD's waiters here, as the poller would.
    pub(in super::super) fn closing(fd: i32) {
        #[cfg(target_os = "macos")]
        for poller in pollers().into_iter().flatten() {
            let mut waiters = poller.waiters.lock().unwrap();
            if let Some(list) = waiters.remove(&fd) {
                sys::remove(poller.queue, poller.direction, fd);
                for waiter in list {
                    unsafe { super::super::team::io_wake(waiter.team, waiter.id) };
                    fired().insert(waiter.id);
                }
            }
        }
        #[cfg(not(target_os = "macos"))]
        let _ = fd;
    }

    pub(in super::super) fn deregister(direction: usize, fd: i32, id: usize) {
        let Some(poller) = pollers().and_then(|p| p.get(direction)) else {
            return;
        };
        let mut waiters = poller.waiters.lock().unwrap();
        fired().remove(&id);
        let Some(list) = waiters.get_mut(&fd) else {
            return;
        };
        let (mine, rest): (Vec<Waiter>, Vec<Waiter>) =
            std::mem::take(list).into_iter().partition(|w| w.id == id);
        *list = rest;
        if list.is_empty() {
            waiters.remove(&fd);
            // Still registered: this fiber woke for another reason. Remove
            // the interest before the socket reference can close the fd.
            if !mine.is_empty() {
                sys::remove(poller.queue, poller.direction, fd);
            }
        }
        drop(waiters);
        drop(mine);
    }
}

#[cfg(windows)]
#[path = "netpoll/windows.rs"]
mod imp;

#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
mod imp {
    use std::sync::Arc;

    pub(in super::super) fn register(
        _direction: usize,
        _fd: super::super::sockets::Handle,
        _team: usize,
        _id: usize,
        _socket: Arc<dyn Send + Sync>,
    ) -> Result<(), i32> {
        Err(38) // ENOSYS: the caller waits as a thread does.
    }

    pub(in super::super) fn deregister(_direction: usize, _fd: super::super::sockets::Handle, _id: usize) {}

    pub(in super::super) fn registered() -> usize {
        0
    }

    pub(in super::super) fn closing(_fd: super::super::sockets::Handle) {}

    pub(in super::super) fn take_fired(_id: usize) -> bool {
        false
    }
}

pub(super) use imp::{closing, deregister, register, registered, take_fired};
#[cfg(windows)]
pub(super) use imp::register_wait;

/// Wait for a waitable handle; only Windows has them (netpoll/windows.rs).
#[cfg(not(windows))]
pub(super) fn register_wait(
    _fd: super::sockets::Handle,
    _team: usize,
    _id: usize,
    _socket: std::sync::Arc<dyn Send + Sync>,
) -> Result<(), i32> {
    Err(38) // ENOSYS: the caller waits as a thread does.
}
