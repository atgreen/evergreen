// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Terminal control for EGCL-TERMINAL (lisp/terminal.lisp), reached
//! through EGCL-PRIM:FOREIGN-OPERATION 22: raw mode, the window size,
//! resize notification and raw reads with a timeout.
//!
//! The second argument selects the operation:
//!
//! | op | arguments                    | result                                  |
//! |----|------------------------------|-----------------------------------------|
//! | 0  | fd                           | 1 when FD is a terminal, else 0         |
//! | 1  | fd output-processing         | the raw-mode depth after entering       |
//! | 2  |                              | the raw-mode depth after leaving        |
//! | 3  | fd                           | ROWS * 65536 + COLUMNS                  |
//! | 4  |                              | 1 when the window changed since asked   |
//! | 5  | fd timeout-ms                | 1 readable, 0 timed out, 2 resized      |
//! | 6  | fd octets start end          | START + count read, START at EOF        |
//! | 7  |                              | the raw-mode depth                      |
//!
//! Failures return -errno. Operation 6 never blocks: with nothing to read
//! it fails with EAGAIN. Raw mode nests: the first entry saves the
//! terminal's settings and the last exit restores them. While raw mode is
//! on, process exit (atexit), a fatal signal that would otherwise kill the
//! process with its default action (SIGHUP, SIGINT, SIGQUIT, SIGTERM,
//! SIGABRT, SIGBUS, SIGILL and, through the stack guard, SIGSEGV) also
//! restores them. Signals that already have a handler are left alone.
//!
//! SIGWINCH sets a flag (operations 4 and 5 read and clear it); it does
//! not interrupt other system calls (SA_RESTART). Operation 5 waits in
//! short slices and checks the flag and INTERRUPT-THREAD between them. A
//! timeout below 0 waits indefinitely, and 0 polls. While other threads
//! run, a wait that can block answers DEFERRED (-65538), as sockets do;
//! the caller yields and asks again. A queued interrupt also answers
//! DEFERRED, so the interrupt runs when the caller yields.
use super::{ConsSpace, Execution};
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::sync::{Mutex, Once};

/// A wait deferred to the thread's next park. Yield, then ask again.
const DEFERRED: i64 = -65538;
/// The longest a blocking wait goes without checking for interrupts and
/// resizes.
const SLICE_MS: i32 = 20;

/// The settings raw mode saved, as the signal handlers see them. They are
/// written before ACTIVE is set and read only while it is.
struct Saved(UnsafeCell<std::mem::MaybeUninit<libc::termios>>);
// SAFETY: written under STATE's lock before ACTIVE is released; read
// after ACTIVE is acquired.
unsafe impl Sync for Saved {}

static SAVED: Saved = Saved(UnsafeCell::new(std::mem::MaybeUninit::uninit()));
static SAVED_FD: AtomicI32 = AtomicI32::new(-1);
static ACTIVE: AtomicBool = AtomicBool::new(false);
static RESIZED: AtomicBool = AtomicBool::new(false);
static DEPTH: Mutex<usize> = Mutex::new(0);

const FATAL: [i32; 7] = [
    libc::SIGHUP, libc::SIGINT, libc::SIGQUIT, libc::SIGTERM, libc::SIGABRT, libc::SIGBUS,
    libc::SIGILL,
];

fn errno() -> i64 {
    -i64::from(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EIO))
}

/// Put the saved settings back, once. Async-signal-safe: tcsetattr is.
pub(super) fn restore_saved() {
    if ACTIVE.swap(false, Ordering::AcqRel) {
        // SAFETY: ACTIVE was set, so SAVED holds the settings for SAVED_FD.
        unsafe {
            libc::tcsetattr(
                SAVED_FD.load(Ordering::Relaxed),
                libc::TCSANOW,
                (*SAVED.0.get()).as_ptr(),
            );
        }
    }
}

extern "C" fn on_winch(_: i32) {
    RESIZED.store(true, Ordering::Release);
}

extern "C" fn on_fatal(sig: i32) {
    restore_saved();
    // SA_RESETHAND restored the default action, and SA_NODEFER lets it
    // take effect now. A fault refaults on return instead.
    unsafe { libc::raise(sig) };
}

extern "C" fn at_exit() {
    restore_saved();
}

fn install(sig: i32, handler: extern "C" fn(i32), flags: i32, only_default: bool) {
    // SAFETY: plain sigaction calls on zeroed, owned structures.
    unsafe {
        let mut current: libc::sigaction = std::mem::zeroed();
        if libc::sigaction(sig, std::ptr::null(), &mut current) != 0
            || (only_default && current.sa_sigaction != libc::SIG_DFL)
        {
            return;
        }
        let mut action: libc::sigaction = std::mem::zeroed();
        action.sa_sigaction = handler as *const () as usize;
        action.sa_flags = flags;
        libc::sigemptyset(&mut action.sa_mask);
        libc::sigaction(sig, &action, std::ptr::null_mut());
    }
}

/// Watch for window changes from the first use on, for the process's life.
fn watch_resizes() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| install(libc::SIGWINCH, on_winch, libc::SA_RESTART, false));
}

/// Restore the terminal at exit and on fatal signals, once raw mode is used.
fn guard_exit() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        // SAFETY: registers a function that only calls tcsetattr.
        unsafe { libc::atexit(at_exit) };
        for sig in FATAL {
            install(sig, on_fatal, libc::SA_RESETHAND | libc::SA_NODEFER, true);
        }
    });
}

fn depth() -> std::sync::MutexGuard<'static, usize> {
    DEPTH.lock().unwrap_or_else(|e| e.into_inner())
}

fn enter_raw(fd: i32, output_processing: bool) -> i64 {
    let mut depth = depth();
    if *depth > 0 {
        *depth += 1;
        return *depth as i64;
    }
    // SAFETY: tcgetattr fills this zeroed, owned structure.
    let mut saved: libc::termios = unsafe { std::mem::zeroed() };
    if unsafe { libc::tcgetattr(fd, &mut saved) } != 0 {
        return errno();
    }
    let mut raw = saved;
    // cfmakeraw, optionally keeping output processing (newline to CRLF).
    unsafe { libc::cfmakeraw(&mut raw) };
    if output_processing {
        raw.c_oflag |= saved.c_oflag & (libc::OPOST | libc::ONLCR);
    }
    raw.c_cc[libc::VMIN] = 1;
    raw.c_cc[libc::VTIME] = 0;
    guard_exit();
    watch_resizes();
    // SAFETY: ACTIVE is clear, so no handler reads SAVED now.
    unsafe { (*SAVED.0.get()).write(saved) };
    SAVED_FD.store(fd, Ordering::Relaxed);
    ACTIVE.store(true, Ordering::Release);
    // Keep typeahead: TCSANOW, not TCSAFLUSH.
    if unsafe { libc::tcsetattr(fd, libc::TCSANOW, &raw) } != 0 {
        let code = errno();
        ACTIVE.store(false, Ordering::Release);
        return code;
    }
    *depth = 1;
    1
}

fn leave_raw() -> i64 {
    let mut depth = depth();
    match *depth {
        0 => 0,
        1 => {
            *depth = 0;
            if ACTIVE.swap(false, Ordering::AcqRel) {
                // SAFETY: ACTIVE was set, so SAVED holds SAVED_FD's settings.
                let status = unsafe {
                    libc::tcsetattr(
                        SAVED_FD.load(Ordering::Relaxed),
                        libc::TCSADRAIN,
                        (*SAVED.0.get()).as_ptr(),
                    )
                };
                if status != 0 {
                    return errno();
                }
            }
            0
        }
        n => {
            *depth = n - 1;
            (n - 1) as i64
        }
    }
}

fn window_size(fd: i32) -> i64 {
    // SAFETY: TIOCGWINSZ fills this zeroed, owned structure.
    let mut size: libc::winsize = unsafe { std::mem::zeroed() };
    if unsafe { libc::ioctl(fd, libc::TIOCGWINSZ, &mut size) } != 0 {
        return errno();
    }
    if size.ws_row == 0 || size.ws_col == 0 {
        return -i64::from(libc::ENOTTY);
    }
    i64::from(size.ws_row) * 65536 + i64::from(size.ws_col)
}

/// Wait up to TIMEOUT ms (below 0: indefinitely) for FD to be readable.
/// 1 readable, 0 timed out, 2 resized, DEFERRED for a queued interrupt.
fn wait(fd: i32, timeout: i32, interrupted: &AtomicBool) -> i64 {
    let start = std::time::Instant::now();
    loop {
        if RESIZED.swap(false, Ordering::AcqRel) {
            return 2;
        }
        let remaining = if timeout < 0 {
            SLICE_MS
        } else {
            let spent = i32::try_from(start.elapsed().as_millis()).unwrap_or(i32::MAX);
            (timeout - spent.min(timeout)).min(SLICE_MS)
        };
        let mut poll = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
        match unsafe { libc::poll(&mut poll, 1, remaining) } {
            n if n > 0 => {
                return if poll.revents & libc::POLLNVAL != 0 { -i64::from(libc::EBADF) } else { 1 };
            }
            0 if timeout >= 0 && remaining < SLICE_MS => return 0,
            n if n < 0 && std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted => {
                return errno();
            }
            _ if interrupted.load(Ordering::Acquire) => return DEFERRED,
            _ => {}
        }
    }
}

fn fixnum(v: usize) -> Option<i64> {
    (v & 1 == 0).then_some((v as isize >> 1) as i64)
}

fn tagged(n: i64) -> usize {
    (n as usize) << 1
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let fd = |v: usize| fixnum(v).and_then(|n| i32::try_from(n).ok()).filter(|&n| n >= 0);
    let result = match (args.first().copied().and_then(fixnum), &args[args.len().min(1)..]) {
        (Some(0), &[f]) => fd(f).map(|f| i64::from(unsafe { libc::isatty(f) } == 1)),
        (Some(1), &[f, output]) => fd(f).map(|f| enter_raw(f, output != exec.nil)),
        (Some(2), &[]) => Some(leave_raw()),
        (Some(3), &[f]) => fd(f).map(window_size),
        (Some(4), &[]) => {
            watch_resizes();
            Some(i64::from(RESIZED.swap(false, Ordering::AcqRel)))
        }
        (Some(5), &[f, timeout]) => (|| {
            let (f, timeout) = (fd(f)?, fixnum(timeout)?);
            let timeout = i32::try_from(timeout.max(-1)).unwrap_or(i32::MAX);
            watch_resizes();
            if let Some(Waited(result)) = unsafe { super::team::take_native_result::<Waited>(exec) } {
                return Some(result);
            }
            if timeout == 0 {
                return Some(wait(f, 0, &exec.interrupted));
            }
            let interrupted = std::ptr::from_ref(&exec.interrupted).addr();
            let job = move || {
                // SAFETY: the execution outlives its own deferred job.
                let interrupted = unsafe { &*(interrupted as *const AtomicBool) };
                Waited(wait(f, timeout, interrupted))
            };
            Some(match unsafe { super::team::defer_native(exec, Box::new(job)) } {
                None => DEFERRED,
                Some(job) => job().0,
            })
        })(),
        (Some(6), &[f, octets, start, end]) => (|| {
            let (f, start, end) = (fd(f)?, usize::try_from(fixnum(start)?).ok()?, usize::try_from(fixnum(end)?).ok()?);
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            let bytes = heap.objects.octet_slice_mut(octets)?.get_mut(start..end)?;
            // Never block: a wait's result can be stale after an interrupt.
            let mut poll = libc::pollfd { fd: f, events: libc::POLLIN, revents: 0 };
            if unsafe { libc::poll(&mut poll, 1, 0) } == 0 {
                return Some(-i64::from(libc::EAGAIN));
            }
            loop {
                // SAFETY: reads into a live, writable slice of the vector.
                let n = unsafe { libc::read(f, bytes.as_mut_ptr().cast(), bytes.len()) };
                if n >= 0 {
                    break Some((start + n as usize) as i64);
                }
                if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
                    break Some(errno());
                }
            }
        })(),
        (Some(7), &[]) => Some(*depth() as i64),
        _ => None,
    };
    match result {
        Some(n) => tagged(n),
        None => {
            exec.pending = exec.type_error;
            0
        }
    }
}

/// The result of a deferred wait. A distinct type, so another module's
/// deferred result is never taken for this one.
struct Waited(i64);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_terminals_fail_cleanly() {
        let file = std::fs::File::open("/dev/null").unwrap();
        let fd = std::os::fd::AsRawFd::as_raw_fd(&file);
        // ENOTTY on Linux; macOS answers ENODEV for /dev/null.
        assert!(window_size(fd) < 0);
        assert!(enter_raw(fd, true) < 0);
        assert!(!ACTIVE.load(Ordering::Acquire));
        assert_eq!(leave_raw(), 0);
    }

    /// One test, as RESIZED is shared.
    #[test]
    fn waits() {
        // A pipe holding a byte is readable. (macOS's poll rejects
        // /dev/null.)
        let mut fds = [0; 2];
        assert_eq!(unsafe { libc::pipe(fds.as_mut_ptr()) }, 0);
        assert_eq!(unsafe { libc::write(fds[1], b"x".as_ptr().cast(), 1) }, 1);
        assert_eq!(wait(fds[0], 100, &AtomicBool::new(false)), 1);
        let mut byte = 0u8;
        assert_eq!(unsafe { libc::read(fds[0], (&raw mut byte).cast(), 1) }, 1);
        let start = std::time::Instant::now();
        assert_eq!(wait(fds[0], 50, &AtomicBool::new(false)), 0);
        assert!(start.elapsed().as_millis() >= 45);
        RESIZED.store(true, Ordering::Release);
        assert_eq!(wait(fds[0], -1, &AtomicBool::new(false)), 2);
        assert_eq!(wait(fds[0], -1, &AtomicBool::new(true)), DEFERRED);
        unsafe {
            libc::close(fds[0]);
            libc::close(fds[1]);
        }
    }
}
