// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Readiness waits for fibers, after OpenJDK's sun.nio.ch.Poller in its
//! SYSTEM_THREADS mode. A fiber whose socket operation would block
//! registers the descriptor here and parks. A poller thread waits in
//! epoll_wait and wakes each registered fiber through its carrier's
//! queue, so the carrier runs other fibers meanwhile.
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

#[cfg(target_os = "linux")]
mod imp {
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
        epfd: i32,
        events: u32,
        waiters: Mutex<HashMap<i32, Vec<Waiter>>>,
    }

    fn pollers() -> Option<&'static [Poller; 2]> {
        static POLLERS: OnceLock<Option<[Poller; 2]>> = OnceLock::new();
        POLLERS
            .get_or_init(|| {
                let make = |events: u32| {
                    let epfd = unsafe { libc::epoll_create1(libc::EPOLL_CLOEXEC) };
                    (epfd >= 0).then(|| Poller {
                        epfd,
                        events,
                        waiters: Mutex::new(HashMap::new()),
                    })
                };
                let pollers = [make(libc::EPOLLIN as u32)?, make(libc::EPOLLOUT as u32)?];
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
            let mut events = [libc::epoll_event { events: 0, u64: 0 }; 64];
            loop {
                let n = unsafe { libc::epoll_wait(self.epfd, events.as_mut_ptr(), 64, -1) };
                if n < 0 {
                    if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
                        // Leave waiters to their deadlines rather than spin.
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    continue;
                }
                let mut waiters = self.waiters.lock().unwrap();
                for event in &events[..n as usize] {
                    let fd = { event.u64 } as i32;
                    for waiter in waiters.remove(&fd).unwrap_or_default() {
                        unsafe { super::super::team::io_wake(waiter.team, waiter.id) };
                        fired().insert(waiter.id);
                    }
                }
            }
        }

        /// Arm (or rearm) the one-shot registration of FD.
        fn arm(&self, fd: i32) -> Result<(), i32> {
            let mut event = libc::epoll_event {
                events: self.events | libc::EPOLLONESHOT as u32,
                u64: fd as u64,
            };
            if unsafe { libc::epoll_ctl(self.epfd, libc::EPOLL_CTL_MOD, fd, &mut event) } == 0 {
                return Ok(());
            }
            let errno = std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EINVAL);
            if errno != libc::ENOENT {
                return Err(errno);
            }
            if unsafe { libc::epoll_ctl(self.epfd, libc::EPOLL_CTL_ADD, fd, &mut event) } == 0 {
                Ok(())
            } else {
                Err(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EINVAL))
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
        poller.arm(fd).inspect_err(|_| {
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

    /// FD is closing. Its shutdown already wakes epoll waiters as a hangup.
    pub(in super::super) fn closing(_fd: i32) {}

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
                unsafe { libc::epoll_ctl(poller.epfd, libc::EPOLL_CTL_DEL, fd, std::ptr::null_mut()) };
            }
        }
        drop(waiters);
        drop(mine);
    }
}

#[cfg(windows)]
#[path = "netpoll/windows.rs"]
mod imp;

#[cfg(not(any(target_os = "linux", windows)))]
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
