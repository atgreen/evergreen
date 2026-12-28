// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Timed waits that wake on time. macOS coalesces the timers behind
//! condition variables and nanosleep: on a GitHub runner a 10 ms wait
//! returns 20 to 45 ms late, whatever the thread's QoS class. A kevent
//! timeout wakes within about 2 ms (tests/macos/timer-probe.c), so on
//! macOS both waits here are kevent calls. Elsewhere they are the
//! standard library's.
use std::{
    sync::{Mutex, MutexGuard},
    time::Duration,
};

/// Sleep for at least `duration`.
pub(super) fn sleep(duration: Duration) {
    #[cfg(target_os = "macos")]
    if kq::sleep(duration) {
        return;
    }
    #[cfg(target_family = "wasm")]
    super::wasm::pause(duration);
    #[cfg(not(target_family = "wasm"))]
    std::thread::sleep(duration);
}

/// A condition variable for one waiting thread. As with a Condvar,
/// notifiers hold the waiter's mutex, and a wait can end early, so the
/// waiter rechecks its condition. On macOS a notify that lands between
/// releasing the mutex and the kevent call stays pending, so the wait
/// still sees it.
pub(super) struct Wake {
    #[cfg(target_os = "macos")]
    queue: Option<kq::Queue>,
    condvar: std::sync::Condvar,
}

impl Default for Wake {
    fn default() -> Self {
        Wake {
            #[cfg(target_os = "macos")]
            queue: kq::Queue::new(),
            condvar: std::sync::Condvar::new(),
        }
    }
}

impl Wake {
    pub(super) fn notify_one(&self) {
        #[cfg(target_os = "macos")]
        if let Some(queue) = &self.queue {
            return queue.trigger();
        }
        self.condvar.notify_one();
    }

    /// Release `guard`, wait for a notify or `timeout`, and relock
    /// `mutex`, which `guard` must lock. The wait can end early, so
    /// the caller must check its condition and deadline again.
    pub(super) fn wait<'a, T>(
        &self,
        guard: MutexGuard<'a, T>,
        mutex: &'a Mutex<T>,
        timeout: Option<Duration>,
    ) -> MutexGuard<'a, T> {
        #[cfg(target_os = "macos")]
        if let Some(queue) = &self.queue {
            drop(guard);
            queue.wait(timeout);
            return mutex.lock().unwrap();
        }
        let _ = mutex;
        match timeout {
            // Only an interrupt can end this wait.
            #[cfg(target_family = "wasm")]
            None => {
                super::wasm::pause(Duration::from_secs(1));
                guard
            }
            #[cfg(not(target_family = "wasm"))]
            None => self.condvar.wait(guard).unwrap(),
            // No other thread can notify, so the wait lasts to its timeout.
            #[cfg(target_family = "wasm")]
            Some(timeout) => {
                super::wasm::pause(timeout);
                guard
            }
            #[cfg(not(target_family = "wasm"))]
            Some(timeout) => self.condvar.wait_timeout(guard, timeout).unwrap().0,
        }
    }
}

#[cfg(target_os = "macos")]
mod kq {
    use super::Duration;
    use std::time::Instant;

    /// A kqueue with one EVFILT_USER event. EV_CLEAR keeps a trigger
    /// pending until a wait takes it.
    pub(super) struct Queue(i32);

    impl Queue {
        pub(super) fn new() -> Option<Queue> {
            let fd = unsafe { libc::kqueue() };
            if fd < 0 {
                return None;
            }
            let queue = Queue(fd);
            let change = event(libc::EV_ADD | libc::EV_CLEAR, 0);
            let added = unsafe { libc::kevent(fd, &change, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
            (added == 0).then_some(queue)
        }

        pub(super) fn trigger(&self) {
            let change = event(0, libc::NOTE_TRIGGER);
            unsafe { libc::kevent(self.0, &change, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
        }

        /// Wait for a trigger or the timeout. A signal can end it early.
        pub(super) fn wait(&self, timeout: Option<Duration>) {
            let mut out = event(0, 0);
            let spec = timeout.map(timespec);
            let spec = spec.as_ref().map_or(std::ptr::null(), |s| s as *const _);
            unsafe { libc::kevent(self.0, std::ptr::null(), 0, &mut out, 1, spec) };
        }
    }

    impl Drop for Queue {
        fn drop(&mut self) {
            unsafe { libc::close(self.0) };
        }
    }

    fn event(flags: u16, fflags: u32) -> libc::kevent {
        libc::kevent {
            ident: 0,
            filter: libc::EVFILT_USER,
            flags,
            fflags,
            data: 0,
            udata: std::ptr::null_mut(),
        }
    }

    fn timespec(duration: Duration) -> libc::timespec {
        libc::timespec {
            tv_sec: duration.as_secs().min(libc::time_t::MAX as u64) as libc::time_t,
            tv_nsec: duration.subsec_nanos() as libc::c_long,
        }
    }

    thread_local! {
        // Never triggered: a sleep waits on it for its timeout alone.
        static SLEEP: Option<Queue> = Queue::new();
    }

    /// Sleep on this thread's kqueue. False if it has none.
    pub(super) fn sleep(duration: Duration) -> bool {
        let end = Instant::now() + duration;
        SLEEP.try_with(|queue| {
            let Some(queue) = queue else { return false };
            loop {
                let now = Instant::now();
                if now >= end {
                    return true;
                }
                queue.wait(Some(end - now));
            }
        })
        .unwrap_or(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::time::Instant;
    use std::sync::Arc;

    #[test]
    fn sleep_waits_at_least_its_duration() {
        let start = Instant::now();
        sleep(Duration::from_millis(5));
        assert!(start.elapsed() >= Duration::from_millis(5));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_notify_before_the_wait_is_kept() {
        let mutex = Mutex::new(());
        let wake = Wake::default();
        wake.notify_one();
        let start = Instant::now();
        drop(wake.wait(mutex.lock().unwrap(), &mutex, Some(Duration::from_secs(5))));
        assert!(start.elapsed() < Duration::from_secs(1));
    }

    #[test]
    #[cfg_attr(target_family = "wasm", ignore = "needs a second thread")]
    fn a_notify_ends_the_wait() {
        let pair = Arc::new((Mutex::new(false), Wake::default()));
        let other = pair.clone();
        let waker = std::thread::spawn(move || {
            *other.0.lock().unwrap() = true;
            other.1.notify_one();
        });
        let mut done = pair.0.lock().unwrap();
        while !*done {
            done = pair.1.wait(done, &pair.0, Some(Duration::from_secs(5)));
        }
        waker.join().unwrap();
    }

    // A timed wait may also end early: a condition variable may wake
    // spuriously, and on Windows a 5 ms wait has returned after less
    // than 4 ms. Callers check their deadline again, so this test only
    // checks that the wait ends without a notify.
    #[test]
    fn a_timed_wait_times_out() {
        let mutex = Mutex::new(());
        let wake = Wake::default();
        let start = Instant::now();
        drop(wake.wait(mutex.lock().unwrap(), &mutex, Some(Duration::from_millis(5))));
        assert!(start.elapsed() < Duration::from_secs(1));
    }

    // Twenty 10 ms waits took about 700 ms on a GitHub macOS runner
    // before these waits used kevent (eg2-vfq3.6).
    #[cfg(target_os = "macos")]
    #[test]
    fn waits_wake_on_time() {
        let ten = Duration::from_millis(10);
        let start = Instant::now();
        for _ in 0..20 {
            sleep(ten);
        }
        let slept = start.elapsed();
        let mutex = Mutex::new(());
        let wake = Wake::default();
        let start = Instant::now();
        for _ in 0..20 {
            drop(wake.wait(mutex.lock().unwrap(), &mutex, Some(ten)));
        }
        let waited = start.elapsed();
        let limit = Duration::from_millis(400);
        assert!(slept < limit && waited < limit, "20 sleeps took {slept:?}, 20 waits {waited:?}");
    }
}
