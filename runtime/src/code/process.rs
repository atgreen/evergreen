// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Child processes for EGCL-EXT:LAUNCH-PROGRAM (lisp/process.lisp),
//! reached through EGCL-PRIM:FOREIGN-OPERATION 24. A pipe to a child is a
//! handle in the socket table (sockets.rs), so Lisp reads, writes, waits
//! for and closes it as it does a connection. Starting a process needs
//! the subprocess permission; waiting for or signalling one does not.
//!
//! The second argument selects the call:
//!
//! | op | arguments                                   | result                      |
//! |----|---------------------------------------------|-----------------------------|
//! | 0  | argv input output error environment directory | #(pid input output error) |
//! | 1  | pid hang                                    | status, or NIL if running   |
//! | 2  | pid signal                                  | 0                           |
//! | 3  | pid                                         | handle readable at exit     |
//!
//! Call 3 opens a pidfd for PID and registers it in the socket table as a
//! pipe, so a fiber can park on it with socket operation 21 until the
//! child ends, then collect the status with call 1 without hanging. It
//! fails with -ENOSYS where the kernel or target has no pidfd_open.
//! ARGV is a simple vector of strings. INPUT, OUTPUT and ERROR are each
//! 0 for the null device, 1 to inherit this process's descriptor, 2 for a
//! pipe, 3 (ERROR only) to share OUTPUT, or a file name: read for INPUT,
//! appended to and created if missing for the others. The result vector
//! holds a pipe handle for each 2 and NIL otherwise. ENVIRONMENT is NIL
//! to inherit, or a simple vector of "NAME=VALUE" strings that replaces
//! it. DIRECTORY is NIL or the child's working directory.
//!
//! A status is the exit code, or 256 plus the signal that ended the
//! process. A failure returns -errno, as posix.rs does. Waiting with HANG
//! true can block: it runs at the thread's next park while other threads
//! run and answers [`DEFERRED`]; the caller yields and asks again.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::fs::{File, OpenOptions};
use std::os::fd::{FromRawFd, OwnedFd};
use std::process::{Command, Stdio};

/// A call deferred to the thread's next park. Yield, then ask again.
const DEFERRED: i64 = -65538;

/// The result of a deferred wait. A distinct type, so another module's
/// deferred result is never taken for this one.
struct Waited(Option<i64>);

fn errno(e: &std::io::Error) -> i64 {
    -i64::from(e.raw_os_error().unwrap_or(libc::EIO))
}

/// A pipe whose descriptors close on exec: (read end, write end).
fn pipe() -> std::io::Result<(OwnedFd, OwnedFd)> {
    let mut fds = [0; 2];
    if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) })
}

/// How one of the child's standard descriptors is connected.
enum Spec {
    Null,
    Inherit,
    Pipe,
    Output,
    File(String),
}

/// The child's end of a descriptor, and the parent's end of a pipe.
fn connect(spec: &Spec, input: bool) -> std::io::Result<(Option<OwnedFd>, Option<File>)> {
    Ok(match spec {
        Spec::Null | Spec::Inherit | Spec::Output => (None, None),
        Spec::Pipe => {
            let (read, write) = pipe()?;
            if input {
                (Some(read), Some(File::from(write)))
            } else {
                (Some(write), Some(File::from(read)))
            }
        }
        Spec::File(name) => {
            let file = if input {
                File::open(name)?
            } else {
                OpenOptions::new().append(true).create(true).open(name)?
            };
            (Some(OwnedFd::from(file)), None)
        }
    })
}

fn stdio(spec: &Spec, fd: Option<OwnedFd>) -> Stdio {
    match (spec, fd) {
        (_, Some(fd)) => Stdio::from(fd),
        (Spec::Inherit, None) => Stdio::inherit(),
        _ => Stdio::null(),
    }
}

/// Start ARGV and register the parent's ends of its pipes.
fn spawn(
    argv: &[String],
    specs: [Spec; 3],
    environment: Option<Vec<String>>,
    directory: Option<String>,
) -> Result<[Option<usize>; 4], i64> {
    let mut command = Command::new(&argv[0]);
    command.args(&argv[1..]);
    if let Some(environment) = environment {
        command.env_clear();
        for entry in environment {
            let (name, value) = entry.split_once('=').unwrap_or((&entry, ""));
            command.env(name, value);
        }
    }
    if let Some(directory) = directory {
        command.current_dir(directory);
    }
    let [input, output, error] = &specs;
    let (child_in, parent_in) = connect(input, true).map_err(|e| errno(&e))?;
    let (child_out, parent_out) = connect(output, false).map_err(|e| errno(&e))?;
    let (child_err, parent_err) = match error {
        // Share whatever OUTPUT is connected to.
        Spec::Output => match &child_out {
            Some(fd) => (Some(fd.try_clone().map_err(|e| errno(&e))?), None),
            None => (None, None),
        },
        spec => connect(spec, false).map_err(|e| errno(&e))?,
    };
    command.stdin(stdio(input, child_in));
    command.stdout(stdio(output, child_out));
    command.stderr(match error {
        Spec::Output => stdio(output, child_err),
        spec => stdio(spec, child_err),
    });
    // The Command holds the child's ends; they close when it drops, so
    // the parent sees end of file once the child exits.
    let child = command.spawn().map_err(|e| errno(&e))?;
    drop(command);
    let register = |pipe: Option<File>| pipe.map(super::sockets::register_pipe);
    Ok([
        Some((child.id() as usize) << 1),
        register(parent_in),
        register(parent_out),
        register(parent_err),
    ])
}

/// A socket-table handle that becomes readable when PID ends (call 3).
#[cfg(target_os = "linux")]
fn pidfd(pid: i32) -> usize {
    use std::os::fd::FromRawFd;
    let fd = unsafe { libc::syscall(libc::SYS_pidfd_open, pid, 0) };
    if fd < 0 {
        return (errno(&std::io::Error::last_os_error()) as isize as usize) << 1;
    }
    // SAFETY: a fresh descriptor this file now owns.
    let file = unsafe { std::fs::File::from_raw_fd(fd as i32) };
    super::sockets::register_pipe(file)
}

#[cfg(not(target_os = "linux"))]
fn pidfd(_pid: i32) -> usize {
    ((-libc::ENOSYS) as isize as usize) << 1
}

/// The status of PID, waiting for it to end when HANG is true.
fn wait(pid: i32, hang: bool) -> Option<i64> {
    let mut status = 0;
    let flags = if hang { 0 } else { libc::WNOHANG };
    loop {
        let result = unsafe { libc::waitpid(pid, &mut status, flags) };
        if result == -1 {
            let e = std::io::Error::last_os_error();
            if e.kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Some(errno(&e));
        }
        if result == 0 {
            return None;
        }
        return Some(if libc::WIFSIGNALED(status) {
            256 + i64::from(libc::WTERMSIG(status))
        } else {
            i64::from(libc::WEXITSTATUS(status))
        });
    }
}

/// FOREIGN-OPERATION 24.
///
/// # Safety
/// The words are live tagged values from a native frame.
pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    let nil = exec.nil;
    let text = |heap: &ConsSpace, v: usize| {
        heap.string_value(v)
            .or_else(|| literals.iter().find(|s| s.tagged() == v).map(PackedString::text))
    };
    let fixnum = |v: usize| (v & 1 == 0).then_some((v as isize >> 1) as i64);
    let strings = |heap: &ConsSpace, v: usize| {
        let mut out = Vec::new();
        while let Some(word) = heap.element(v, out.len()) {
            out.push(text(heap, word)?);
        }
        Some(out)
    };
    let integer = |n: i64| (n as isize as usize) << 1;
    let result = match args.split_first().map(|(&op, rest)| (fixnum(op), rest)) {
        Some((Some(0), &[argv, input, output, error, environment, directory])) => {
            if !exec.subprocesses {
                return integer(-i64::from(libc::EPERM));
            }
            let spec = |v: usize| match fixnum(v) {
                Some(0) => Some(Spec::Null),
                Some(1) => Some(Spec::Inherit),
                Some(2) => Some(Spec::Pipe),
                Some(3) => Some(Spec::Output),
                Some(_) => None,
                None => text(heap, v).map(Spec::File),
            };
            let parsed = (|| {
                let argv = strings(heap, argv).filter(|a| !a.is_empty())?;
                let specs = [spec(input)?, spec(output)?, spec(error)?];
                if matches!(specs[0], Spec::Output) || matches!(specs[1], Spec::Output) {
                    return None;
                }
                let environment = if environment == nil {
                    None
                } else {
                    Some(strings(heap, environment)?)
                };
                let directory = if directory == nil { None } else { Some(text(heap, directory)?) };
                Some((argv, specs, environment, directory))
            })();
            let Some((argv, specs, environment, directory)) = parsed else {
                exec.pending = exec.type_error;
                return 0;
            };
            match spawn(&argv, specs, environment, directory) {
                Err(code) => return integer(code),
                Ok(words) => {
                    let words = words.map(|w| w.unwrap_or(nil));
                    let value = heap.objects.vector(words.into_iter());
                    return allocation_result(exec, value, heap.objects.due());
                }
            }
        }
        Some((Some(1), &[pid, hang])) => (|| {
            let pid = i32::try_from(fixnum(pid)?).ok().filter(|&p| p > 0)?;
            if hang == nil {
                return Some(wait(pid, false));
            }
            if let Some(Waited(status)) = unsafe { super::team::take_native_result::<Waited>(exec) } {
                return Some(status);
            }
            match unsafe { super::team::defer_native(exec, Box::new(move || Waited(wait(pid, true)))) } {
                None => Some(Some(DEFERRED)),
                Some(job) => Some(job().0),
            }
        })(),
        Some((Some(3), &[pid])) => {
            let Some(pid) = fixnum(pid).and_then(|p| i32::try_from(p).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            return pidfd(pid);
        }
        Some((Some(2), &[pid, signal])) => (|| {
            let pid = i32::try_from(fixnum(pid)?).ok().filter(|&p| p > 0)?;
            let signal = i32::try_from(fixnum(signal)?).ok()?;
            Some(Some(if unsafe { libc::kill(pid, signal) } == 0 {
                0
            } else {
                errno(&std::io::Error::last_os_error())
            }))
        })(),
        _ => None,
    };
    match result {
        Some(Some(n)) => integer(n),
        Some(None) => nil,
        None => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pipes_and_status() {
        let argv = ["/bin/sh", "-c", "read x; echo \"$x$E\"; echo err >&2; exit 3"].map(String::from);
        let [pid, input, output, error] = spawn(
            &argv,
            [Spec::Pipe, Spec::Pipe, Spec::Output],
            Some(vec!["E=!".into()]),
            Some("/".into()),
        )
        .unwrap();
        assert!(error.is_none());
        let pid = (pid.unwrap() >> 1) as i32;
        let table = |h: Option<usize>| super::super::sockets::take_pipe(h.unwrap()).unwrap();
        use std::io::{Read, Write};
        let mut to = table(input);
        to.write_all(b"hi\n").unwrap();
        drop(to);
        let mut text = String::new();
        table(output).read_to_string(&mut text).unwrap();
        assert_eq!(text, "hi!\nerr\n");
        assert_eq!(wait(pid, true), Some(3));
        assert_eq!(wait(pid, false), Some(-i64::from(libc::ECHILD)));
    }

    #[test]
    fn missing_programs_fail_with_errno() {
        let argv = ["/nonexistent/egcl-child".to_string()];
        let code = spawn(&argv, [Spec::Null, Spec::Null, Spec::Null], None, None).unwrap_err();
        assert_eq!(code, -i64::from(libc::ENOENT));
    }
}
