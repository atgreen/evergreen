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
//! | 0  | command input output error environment directory | #(pid input output error) |
//! | 1  | pid hang                                    | status, or NIL if running   |
//! | 2  | pid signal                                  | 0                           |
//! | 3  | pid                                         | handle readable at exit     |
//!
//! Call 3 opens a pidfd for PID and registers it in the socket table as a
//! pipe, so a fiber can park on it with socket operation 21 until the
//! child ends, then collect the status with call 1 without hanging. It
//! fails with -ENOSYS where the kernel or target has no pidfd_open.
//! COMMAND is a simple vector of strings, a program and its arguments,
//! or a string for the shell: `/bin/sh -c` on Unix, and on Windows
//! `%ComSpec% /d /s /c "COMMAND"`, passed unquoted so cmd parses it as
//! typed ([`command`]). INPUT, OUTPUT and ERROR are each
//! 0 for the null device, 1 to inherit this process's descriptor, 2 for a
//! pipe, 3 (ERROR only) to share OUTPUT, or a file name: read for INPUT,
//! appended to and created if missing for the others. The result vector
//! holds a pipe handle for each 2 and NIL otherwise. ENVIRONMENT is NIL
//! to inherit, or a simple vector of "NAME=VALUE" strings that replaces
//! it. DIRECTORY is NIL or the child's working directory.
//!
//! A status is the exit code, or 2^32 plus the signal that ended the
//! process: Windows exit codes use all 32 bits. A failure returns -errno,
//! as posix.rs does, or a negative Windows error code. Waiting with HANG
//! true can block: it runs at the thread's next park while other threads
//! run and answers [`DEFERRED`]; the caller yields and asks again.
//!
//! On Windows the runtime keeps each child it started, since a process
//! handle, not the ID, is what can be waited for or ended. Call 2 ends
//! the child with TerminateProcess whatever SIGNAL is (0 only asks
//! whether it runs), and its status then reports that signal, as a
//! signalled Unix child's does. Call 3 answers a handle to the child
//! process instead of a pidfd; socket operation 21 waits for it through
//! the thread pool (netpoll/windows.rs).
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::fs::{File, OpenOptions};
#[cfg(unix)]
use std::os::fd::OwnedFd as Owned;
#[cfg(windows)]
use std::os::windows::io::OwnedHandle as Owned;
use std::process::{Command, Stdio};

/// A call deferred to the thread's next park. Yield, then ask again.
const DEFERRED: i64 = -65538;
/// A status at or above this is a signal that ended the process.
const SIGNALED: i64 = 1 << 32;

// Failures, as this target's own error numbers.
#[cfg(unix)]
const EPERM: i64 = libc::EPERM as i64;
#[cfg(unix)]
const EIO: i64 = libc::EIO as i64;
#[cfg(all(unix, not(any(target_os = "linux", target_os = "macos"))))]
const ENOSYS: i64 = libc::ENOSYS as i64;
#[cfg(windows)]
const EPERM: i64 = 5; // ERROR_ACCESS_DENIED
#[cfg(windows)]
const EIO: i64 = 1117; // ERROR_IO_DEVICE
#[cfg(windows)]
const ECHILD: i64 = 128; // ERROR_WAIT_NO_CHILDREN

/// The result of a deferred wait. A distinct type, so another module's
/// deferred result is never taken for this one.
struct Waited(Option<i64>);

fn errno(e: &std::io::Error) -> i64 {
    e.raw_os_error().map_or(-EIO, |code| -i64::from(code))
}

/// A pipe no child inherits unless given it: (read end, write end).
fn pipe() -> std::io::Result<(Owned, Owned)> {
    let (read, write) = std::io::pipe()?;
    Ok((read.into(), write.into()))
}

/// What to run: a program and its arguments, or a command for the shell.
pub(super) enum Program {
    Argv(Vec<String>),
    Shell(String),
}

/// A Command for PROGRAM. The shell is /bin/sh on Unix. On Windows it is
/// cmd.exe, which parses its command line itself, so the command goes to
/// it as typed: /s strips the quotes around it and /d skips AutoRun.
pub(super) fn command(program: &Program) -> Command {
    match program {
        Program::Argv(argv) => {
            let mut command = Command::new(&argv[0]);
            command.args(&argv[1..]);
            command
        }
        #[cfg(unix)]
        Program::Shell(text) => {
            let mut command = Command::new("/bin/sh");
            command.arg("-c").arg(text);
            command
        }
        #[cfg(windows)]
        Program::Shell(text) => {
            use std::os::windows::process::CommandExt;
            let shell = std::env::var_os("ComSpec").unwrap_or_else(|| "cmd.exe".into());
            let mut command = Command::new(shell);
            command.raw_arg(format!("/d /s /c \"{text}\""));
            command
        }
    }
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
fn connect(spec: &Spec, input: bool) -> std::io::Result<(Option<Owned>, Option<File>)> {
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
            (Some(Owned::from(file)), None)
        }
    })
}

fn stdio(spec: &Spec, fd: Option<Owned>) -> Stdio {
    match (spec, fd) {
        (_, Some(fd)) => Stdio::from(fd),
        (Spec::Inherit, None) => Stdio::inherit(),
        _ => Stdio::null(),
    }
}

/// Start PROGRAM and register the parent's ends of its pipes.
fn spawn(
    program: &Program,
    specs: [Spec; 3],
    environment: Option<Vec<String>>,
    directory: Option<String>,
) -> Result<[Option<usize>; 4], i64> {
    let mut command = command(program);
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
    let pid = child.id();
    // Unix waits by ID; Windows keeps the handle.
    #[cfg(windows)]
    children().insert(pid, Child { child, signal: None });
    #[cfg(unix)]
    drop(child);
    let register = |pipe: Option<File>| pipe.map(super::sockets::register_pipe);
    Ok([
        Some((pid as usize) << 1),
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

/// A socket-table handle to the child PID, which operation 21 waits on
/// until the child ends (call 3).
#[cfg(windows)]
fn pidfd(pid: i32) -> usize {
    use std::os::windows::io::AsHandle;
    let handle = match children().get(&(pid as u32)) {
        Some(c) => c.child.as_handle().try_clone_to_owned(),
        None => return ((-ECHILD) as isize as usize) << 1,
    };
    match handle {
        Ok(handle) => super::sockets::register_process(handle),
        Err(e) => (errno(&e) as isize as usize) << 1,
    }
}

/// macOS has no pidfd. A kqueue watching PID's exit (EVFILT_PROC, which
/// does not reap it) is readable once PID ends, so the poller can wait on
/// it as on a pidfd. A PID that has already ended gives a pipe already at
/// end of file instead.
#[cfg(target_os = "macos")]
fn pidfd(pid: i32) -> usize {
    use std::os::fd::FromRawFd;
    let queue = unsafe { libc::kqueue() };
    if queue < 0 {
        return (errno(&std::io::Error::last_os_error()) as isize as usize) << 1;
    }
    unsafe { libc::fcntl(queue, libc::F_SETFD, libc::FD_CLOEXEC) };
    let event = libc::kevent {
        ident: pid as usize,
        filter: libc::EVFILT_PROC,
        flags: libc::EV_ADD | libc::EV_ENABLE,
        fflags: libc::NOTE_EXIT,
        data: 0,
        udata: std::ptr::null_mut(),
    };
    let watched = unsafe { libc::kevent(queue, &event, 1, std::ptr::null_mut(), 0, std::ptr::null()) } == 0;
    // SAFETY: a fresh descriptor this file now owns.
    let file = unsafe { std::fs::File::from_raw_fd(queue) };
    if watched {
        return super::sockets::register_pipe(file);
    }
    drop(file);
    match std::io::pipe() {
        Ok((read, write)) => {
            drop(write);
            super::sockets::register_pipe(std::fs::File::from(std::os::fd::OwnedFd::from(read)))
        }
        Err(e) => (errno(&e) as isize as usize) << 1,
    }
}

#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
fn pidfd(_pid: i32) -> usize {
    ((-ENOSYS) as isize as usize) << 1
}

/// The status of PID, waiting for it to end when HANG is true.
#[cfg(unix)]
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
            SIGNALED + i64::from(libc::WTERMSIG(status))
        } else {
            i64::from(libc::WEXITSTATUS(status))
        });
    }
}

/// Send SIGNAL to PID.
#[cfg(unix)]
fn signal(pid: i32, signal: i32) -> i64 {
    if unsafe { libc::kill(pid, signal) } == 0 { 0 } else { errno(&std::io::Error::last_os_error()) }
}

/// A child this runtime started, and the signal call 2 ended it with.
#[cfg(windows)]
struct Child {
    child: std::process::Child,
    signal: Option<i32>,
}

#[cfg(windows)]
fn children() -> std::sync::MutexGuard<'static, std::collections::HashMap<u32, Child>> {
    static CHILDREN: std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<u32, Child>>> =
        std::sync::OnceLock::new();
    CHILDREN.get_or_init(Default::default).lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// The status of PID, waiting for it to end when HANG is true. A child
/// is forgotten once its status is collected, as waitpid reaps one.
#[cfg(windows)]
fn wait(pid: i32, hang: bool) -> Option<i64> {
    use std::os::windows::io::AsHandle;
    let pid = pid as u32;
    if hang {
        // Wait on a handle of our own, without the table's lock, so a
        // kill or another child's wait can proceed meanwhile.
        let handle = match children().get(&pid) {
            Some(c) => c.child.as_handle().try_clone_to_owned(),
            None => return Some(-ECHILD),
        };
        let handle = match handle {
            Ok(handle) => handle,
            Err(e) => return Some(errno(&e)),
        };
        #[link(name = "kernel32")]
        unsafe extern "system" {
            fn WaitForSingleObject(handle: *mut std::ffi::c_void, milliseconds: u32) -> u32;
        }
        use std::os::windows::io::AsRawHandle;
        unsafe { WaitForSingleObject(handle.as_raw_handle(), 0xFFFF_FFFF) };
    }
    let mut children = children();
    let Some(entry) = children.get_mut(&pid) else {
        return Some(-ECHILD);
    };
    let status = match entry.child.try_wait() {
        Ok(Some(status)) => status,
        Ok(None) => return None,
        Err(e) => return Some(errno(&e)),
    };
    let signal = entry.signal;
    children.remove(&pid);
    Some(match signal {
        Some(signal) => SIGNALED + i64::from(signal),
        // A DWORD, which std reports as an i32.
        None => i64::from(status.code().unwrap_or(-1) as u32),
    })
}

/// End PID with TerminateProcess, unless SIGNAL is 0, which only asks
/// whether it runs. A child that has already ended is left as it is.
#[cfg(windows)]
fn signal(pid: i32, signal: i32) -> i64 {
    let mut children = children();
    let Some(entry) = children.get_mut(&(pid as u32)) else {
        return -ECHILD;
    };
    if signal == 0 || !matches!(entry.child.try_wait(), Ok(None)) {
        return 0;
    }
    match entry.child.kill() {
        Ok(()) => {
            entry.signal = Some(signal);
            0
        }
        Err(e) => errno(&e),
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
                return integer(-EPERM);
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
                let program = match text(heap, argv) {
                    Some(shell) => Program::Shell(shell),
                    None => Program::Argv(strings(heap, argv).filter(|a| !a.is_empty())?),
                };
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
                Some((program, specs, environment, directory))
            })();
            let Some((program, specs, environment, directory)) = parsed else {
                exec.pending = exec.type_error;
                return 0;
            };
            match spawn(&program, specs, environment, directory) {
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
            Some(Some(self::signal(pid, i32::try_from(fixnum(signal)?).ok()?)))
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
    use std::io::{Read, Write};

    #[cfg(unix)]
    const ECHILD: i64 = libc::ECHILD as i64;

    fn table(h: Option<usize>) -> File {
        super::super::sockets::take_pipe(h.unwrap()).unwrap()
    }

    #[test]
    fn pipes_and_status() {
        #[cfg(unix)]
        let (program, line) = (
            Program::Argv(["/bin/sh", "-c", "read x; echo \"$x$E\"; echo err >&2; exit 3"].map(String::from).to_vec()),
            "hi\n",
        );
        // CALL expands %x% after SET /P has read it.
        #[cfg(windows)]
        let (program, line) =
            (Program::Shell("set /p x=& call echo %x%%E%& 1>&2 echo err& exit /b 3".into()), "hi\r\n");
        let [pid, input, output, error] =
            spawn(&program, [Spec::Pipe, Spec::Pipe, Spec::Output], Some(vec!["E=!".into()]), Some("/".into()))
                .unwrap();
        assert!(error.is_none());
        let pid = (pid.unwrap() >> 1) as i32;
        let mut to = table(input);
        to.write_all(line.as_bytes()).unwrap();
        drop(to);
        let mut text = String::new();
        table(output).read_to_string(&mut text).unwrap();
        assert_eq!(text.replace("\r\n", "\n"), "hi!\nerr\n");
        assert_eq!(wait(pid, true), Some(3));
        assert_eq!(wait(pid, false), Some(-ECHILD));
    }

    #[test]
    fn missing_programs_fail_with_errno() {
        let program = Program::Argv(vec!["/nonexistent/egcl-child".to_string()]);
        let code = spawn(&program, [Spec::Null, Spec::Null, Spec::Null], None, None).unwrap_err();
        #[cfg(unix)]
        assert_eq!(code, -i64::from(libc::ENOENT));
        // ERROR_FILE_NOT_FOUND or ERROR_PATH_NOT_FOUND.
        #[cfg(windows)]
        assert!(matches!(code, -3 | -2), "{code}");
    }

    #[test]
    fn a_killed_child_reports_the_signal() {
        // A child that waits for input that never comes.
        #[cfg(unix)]
        let program = Program::Argv(vec!["/bin/cat".into()]);
        #[cfg(windows)]
        let program = Program::Shell("set /p x=".into());
        let [pid, input, ..] = spawn(&program, [Spec::Pipe, Spec::Null, Spec::Null], None, None).unwrap();
        let pid = (pid.unwrap() >> 1) as i32;
        assert_eq!(wait(pid, false), None);
        assert_eq!(signal(pid, 0), 0);
        assert_eq!(signal(pid, 15), 0);
        assert_eq!(wait(pid, true), Some(SIGNALED + 15));
        drop(table(input));
    }
}
