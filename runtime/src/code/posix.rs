// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Unix calls for EGCL-POSIX (lisp/posix.lisp), reached through
//! EGCL-PRIM:FOREIGN-OPERATION 20. Each call reads errno on the native
//! thread that made it, before any other call, so the error is the call's
//! own: reading errno through EGCL-FFI afterwards could see a later one.
//!
//! The second argument selects the call:
//!
//! | op | arguments                        | result                           |
//! |----|----------------------------------|----------------------------------|
//! | 0  | errno                            | the OS description, a string     |
//! | 1  |                                  | getpid                           |
//! | 2  |                                  | getppid                          |
//! | 3  |                                  | the page size                    |
//! | 4  | pid signal                       | kill                             |
//! | 5  | pid options status-address       | waitpid; status as a C int there |
//! | 6  | path flags mode                  | open                             |
//! | 7  | fd                               | close                            |
//! | 8  | path mode                        | chmod                            |
//! | 9  | address length prot flags fd off | mmap, the mapping's address      |
//! | 10 | address length                   | munmap                           |
//! | 11 | path fields-address              | stat; 13 64-bit fields there     |
//! | 12 | number [word ...] (up to 6)      | the raw Linux syscall's result   |
//! | 13 | status which                     | a wait-status macro, see below   |
//!
//! A failure returns -errno, from -4095 to -1, as the Linux syscall ABI
//! does; no call here succeeds with a result in that range. Addresses are
//! integers; lisp/posix.lisp converts them to and from foreign pointers.
//! Calls that can block (waitpid without WNOHANG, open and raw syscalls)
//! run at the thread's next park while other threads run, so collections
//! need not wait for them: they answer [`DEFERRED`], and the caller yields
//! and repeats the operation to collect the result.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::ffi::CString;

/// A call deferred to the thread's next park. Yield, then ask again.
const DEFERRED: i64 = -65538;

/// The result of a deferred call. A distinct type, so another module's
/// deferred result is never taken for this one.
struct Deferred(i64);

fn last_errno() -> i64 {
    -i64::from(std::io::Error::last_os_error().raw_os_error().unwrap_or(libc::EIO))
}

/// A C result that is -1 on failure, as -errno.
fn checked(result: i64) -> i64 {
    if result == -1 { last_errno() } else { result }
}

fn wait_status(status: i32, which: i64) -> Option<i64> {
    Some(match which {
        0 => i64::from(libc::WIFEXITED(status)),
        1 => i64::from(libc::WIFSIGNALED(status)),
        2 => i64::from(libc::WIFSTOPPED(status)),
        3 => i64::from(libc::WEXITSTATUS(status)),
        4 => i64::from(libc::WTERMSIG(status)),
        5 => i64::from(libc::WSTOPSIG(status)),
        _ => return None,
    })
}

fn strerror(errno: i32) -> String {
    let mut buffer = vec![0u8; 128];
    loop {
        // SAFETY: strerror_r writes at most buffer.len() bytes to this
        // owned buffer. Unlike strerror it shares no static storage.
        let status = unsafe { libc::strerror_r(errno, buffer.as_mut_ptr().cast(), buffer.len()) };
        if status == libc::ERANGE {
            buffer.resize(buffer.len() * 2, 0);
            continue;
        }
        let length = buffer.iter().position(|&b| b == 0).unwrap_or(buffer.len());
        return if length == 0 {
            format!("Unknown error {errno}")
        } else {
            String::from_utf8_lossy(&buffer[..length]).into_owned()
        };
    }
}

fn stat(path: &CString, fields: usize) -> i64 {
    // SAFETY: stat fills this zeroed, owned struct.
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::stat(path.as_ptr(), &mut st) } == -1 {
        return last_errno();
    }
    #[allow(clippy::unnecessary_cast)] // field widths differ between targets
    let words = [
        st.st_dev as u64,
        st.st_ino as u64,
        st.st_mode as u64,
        st.st_nlink as u64,
        st.st_uid as u64,
        st.st_gid as u64,
        st.st_rdev as u64,
        st.st_size as i64 as u64,
        st.st_atime as i64 as u64,
        st.st_mtime as i64 as u64,
        st.st_ctime as i64 as u64,
        st.st_blksize as i64 as u64,
        st.st_blocks as i64 as u64,
    ];
    // SAFETY: the caller supplies 13 writable, 8-byte aligned words.
    unsafe { std::ptr::copy_nonoverlapping(words.as_ptr(), fields as *mut u64, words.len()) };
    0
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    let text = |v| {
        heap.string_value(v)
            .or_else(|| literals.iter().find(|s| s.tagged() == v).map(PackedString::text))
    };
    let path = |v| text(v).and_then(|p| CString::new(p).ok());
    let num = |v: usize| unsafe { crate::data::integer(v) }.and_then(|n| n.to_i128());
    let int = |v: usize| num(v).and_then(|n| i32::try_from(n).ok());
    // Words accept signed and unsigned 64-bit values, as C words do.
    let word = |v: usize| num(v).filter(|n| (-(1i128 << 63)..1i128 << 64).contains(n)).map(|n| n as u64);
    let Some((op, args)) = args.split_first().and_then(|(&op, rest)| Some((num(op)?, rest))) else {
        exec.pending = exec.type_error;
        return 0;
    };
    let result: Option<i64> = match (op, args) {
        (0, &[errno]) => {
            let Some(errno) = int(errno) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let message = strerror(errno);
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            return allocation_result(exec, heap.string(&message), heap.objects.due());
        }
        // These cannot fail.
        (1, &[]) => Some(i64::from(unsafe { libc::getpid() })),
        (2, &[]) => Some(i64::from(unsafe { libc::getppid() })),
        (3, &[]) => Some(checked(unsafe { libc::sysconf(libc::_SC_PAGESIZE) })),
        (4, &[pid, signal]) => (|| Some(checked(i64::from(unsafe { libc::kill(int(pid)?, int(signal)?) }))))(),
        (5, &[pid, options, status]) => (|| {
            let (pid, options, status) = (int(pid)?, int(options)?, word(status)? as usize);
            // SAFETY: the caller supplies a writable C int at STATUS.
            let wait = move || checked(i64::from(unsafe { libc::waitpid(pid, status as *mut i32, options) }));
            Some(if options & libc::WNOHANG != 0 { wait() } else { blocking(exec, wait) })
        })(),
        (6, &[file, flags, mode]) => (|| {
            let (file, flags, mode) = (path(file)?, int(flags)?, int(mode)? as libc::c_uint);
            // Mode is passed even when FLAGS do not need it.
            Some(blocking(exec, move || checked(i64::from(unsafe { libc::open(file.as_ptr(), flags, mode) }))))
        })(),
        // Do not retry EINTR: on Linux the descriptor is already closed.
        (7, &[fd]) => (|| Some(checked(i64::from(unsafe { libc::close(int(fd)?) }))))(),
        (8, &[file, mode]) => (|| {
            let (file, mode) = (path(file)?, int(mode)? as libc::mode_t);
            Some(checked(i64::from(unsafe { libc::chmod(file.as_ptr(), mode) })))
        })(),
        (9, &[address, length, protection, flags, fd, offset]) => (|| {
            let (address, length) = (word(address)? as usize, word(length)? as usize);
            let (protection, flags, fd) = (int(protection)?, int(flags)?, int(fd)?);
            let offset = word(offset)? as i64 as libc::off_t;
            // SAFETY: scalar arguments in mmap's ABI. As with EGCL-FFI, the
            // caller owns the mapping and any fixed-address choice.
            let mapped = unsafe { libc::mmap(address as *mut _, length, protection, flags, fd, offset) };
            Some(if mapped == libc::MAP_FAILED { last_errno() } else { mapped as i64 })
        })(),
        (10, &[address, length]) => (|| {
            let (address, length) = (word(address)? as usize, word(length)? as usize);
            // SAFETY: the caller owns the mapping.
            Some(checked(i64::from(unsafe { libc::munmap(address as *mut _, length) })))
        })(),
        (11, &[file, fields]) => (|| {
            let (file, fields) = (path(file)?, word(fields)? as usize);
            (fields != 0 && fields.is_multiple_of(8)).then_some(())?;
            Some(stat(&file, fields))
        })(),
        (12, &[number, ref words @ ..]) if words.len() <= 6 => (|| {
            let number = word(number)? as libc::c_long;
            let mut w = [0 as libc::c_long; 6];
            for (slot, &value) in w.iter_mut().zip(words) {
                *slot = word(value)? as libc::c_long;
            }
            // SAFETY: the caller chose the syscall ABI and owns every
            // foreign buffer until the call returns.
            // Darwin's syscall(2) is deprecated and its numbers are not
            // Linux's, so raw system calls are not offered there.
            #[cfg(target_os = "macos")]
            {
                let _ = (number, w);
                Some(-i64::from(libc::ENOSYS))
            }
            #[cfg(not(target_os = "macos"))]
            Some(blocking(exec, move || {
                checked(unsafe { libc::syscall(number, w[0], w[1], w[2], w[3], w[4], w[5]) })
            }))
        })(),
        (13, &[status, which]) => (|| wait_status(int(status)?, num(which)? as i64))(),
        _ => None,
    };
    match result {
        Some(value) => {
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            let value = crate::data::integer_value(&mut heap.objects, &crate::bignum::Int::from_i128(value.into()));
            allocation_result(exec, value, heap.objects.due())
        }
        None => {
            exec.pending = exec.type_error;
            0
        }
    }
}

/// Run a call that can block. With other threads running it is deferred
/// to this thread's next park, and the first attempt answers DEFERRED.
fn blocking(exec: &mut Execution, call: impl FnOnce() -> i64 + Send + 'static) -> i64 {
    if let Some(Deferred(result)) = unsafe { super::team::take_native_result::<Deferred>(exec) } {
        return result;
    }
    match unsafe { super::team::defer_native(exec, Box::new(move || Deferred(call()))) } {
        None => DEFERRED,
        Some(job) => job().0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failures_are_negative_errno() {
        let missing = CString::new("/nonexistent/egcl-posix").unwrap();
        let mut words = [0u64; 13];
        assert_eq!(stat(&missing, words.as_mut_ptr() as usize), -i64::from(libc::ENOENT));
        let root = CString::new("/").unwrap();
        assert_eq!(stat(&root, words.as_mut_ptr() as usize), 0);
        assert_eq!(words[2] as libc::mode_t & libc::S_IFMT, libc::S_IFDIR);
        assert!(strerror(libc::ENOENT).contains("No such file"));
        assert_eq!(wait_status(0, 0), Some(1));
    }

    /// lisp/posix.lisp spells these constants as literals.
    #[test]
    fn lisp_constants_match_libc() {
        let lisp = include_str!("../../../lisp/posix.lisp");
        for (name, value) in [
            ("wnohang", libc::WNOHANG), ("o-rdonly", libc::O_RDONLY),
            ("prot-read", libc::PROT_READ), ("prot-write", libc::PROT_WRITE),
            ("prot-none", libc::PROT_NONE), ("map-shared", libc::MAP_SHARED),
            ("map-private", libc::MAP_PRIVATE), ("map-anon", libc::MAP_ANON),
            ("wuntraced", libc::WUNTRACED), ("sigstop", libc::SIGSTOP),
            ("sigcont", libc::SIGCONT), ("sigterm", libc::SIGTERM), ("sigkill", libc::SIGKILL),
        ] {
            let spelled = if matches!(value, 0x20 | 0x1000) { format!("#x{value:x}") } else { value.to_string() };
            let line = lisp.lines().find(|l| l.starts_with(&format!("(defvar {name} "))).unwrap();
            let branch = if cfg!(target_os = "macos") { "#+darwin" } else { "#-darwin" };
            assert!(
                line == format!("(defvar {name} {spelled})") || line.contains(&format!("{branch} {spelled}")),
                "{name} = {value}: {line}"
            );
        }
    }
}
