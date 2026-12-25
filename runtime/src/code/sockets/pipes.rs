// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Pipes to child processes on Windows, for fibers. An anonymous pipe has
//! no readiness that WSAPoll or AFD reports and no overlapped I/O, so a
//! read or write that may block runs on the blocking pool (blocking.rs)
//! while the fiber parks, as OpenJDK runs such a call under a Blocker.
//!
//! The worker reads into, or writes from, a buffer of its own; the fiber
//! copies to or from its Lisp octets when it runs again, so no Lisp
//! object is exposed across a park. Each pipe has at most one read and
//! one write on the pool. Octets a worker read stay with the pipe until
//! someone takes them, so a cancelled reader loses nothing: the next read
//! gets them. A cancelled writer's octets were copied and are written
//! anyway; the next writer waits for that write first. A thread that
//! cannot park (sockets.rs operations 4, 5 and 7) goes through the same
//! state, so it never reads around a worker's read.
//!
//! Lock order: the pipe's state, then the pool, then the team state.
use super::{PARKED, Socket};
use std::collections::{HashMap, VecDeque};
use std::io::{Read, Write};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

/// The longest read a worker makes at once.
const CHUNK: usize = 65536;

type ReadResult = Result<Vec<u8>, usize>;
type WriteResult = Result<usize, usize>;

#[derive(Default)]
struct State {
    /// Octets a worker read that no caller has taken yet.
    leftover: VecDeque<u8>,
    /// After the leftover: end of file (0) or a failure code, for good.
    end: Option<usize>,
    /// The read on the pool, if any.
    read: Option<u64>,
    /// The write on the pool: its ticket, and the caller and octets it
    /// was submitted for, so that caller can collect it.
    write: Option<(u64, usize, usize, usize)>,
}

impl State {
    /// Take a worker's read result into the pipe.
    fn absorb(&mut self, result: ReadResult) {
        match result {
            Ok(octets) if octets.is_empty() => self.end = Some(0),
            Ok(octets) => self.leftover.extend(octets),
            Err(code) => self.end = Some(code),
        }
    }

    /// Answer a read from what the pipe holds: START + count, START at end
    /// of file, or a failure code. None when it holds nothing.
    fn take(&mut self, bytes: &mut [u8], start: usize) -> Option<usize> {
        if !self.leftover.is_empty() {
            let n = bytes.len().min(self.leftover.len());
            for (slot, octet) in bytes.iter_mut().zip(self.leftover.drain(..n)) {
                *slot = octet;
            }
            return Some((start + n) << 1);
        }
        self.end.map(|end| if end == 0 { start << 1 } else { end })
    }
}

fn states() -> MutexGuard<'static, HashMap<usize, Arc<Mutex<State>>>> {
    static STATES: OnceLock<Mutex<HashMap<usize, Arc<Mutex<State>>>>> = OnceLock::new();
    STATES
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn state(id: usize) -> Arc<Mutex<State>> {
    Arc::clone(states().entry(id).or_default())
}

fn lock(state: &Mutex<State>) -> MutexGuard<'_, State> {
    state
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn file(socket: &Socket) -> &std::fs::File {
    match socket {
        Socket::Pipe(file) => file,
        _ => unreachable!("a pipe job on a socket"),
    }
}

fn read_job(socket: Arc<Socket>, len: usize) -> impl FnOnce() -> ReadResult + Send + 'static {
    move || {
        let mut octets = vec![0; len.clamp(1, CHUNK)];
        loop {
            match file(&socket).read(&mut octets) {
                Ok(n) => {
                    octets.truncate(n);
                    return Ok(octets);
                }
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => return Err(super::failure(&e)),
            }
        }
    }
}

fn write_job(
    socket: Arc<Socket>,
    octets: Vec<u8>,
) -> impl FnOnce() -> WriteResult + Send + 'static {
    move || {
        file(&socket)
            .write_all(&octets)
            .map(|()| octets.len())
            .map_err(|e| super::failure(&e))
    }
}

/// Operation 23 on a pipe for a caller that can park: START + count,
/// START at end of file, a failure code, or [`PARKED`] with the caller
/// armed to park until the pool finishes; it then repeats the operation.
///
/// # Safety
/// EXEC is the running caller's execution.
pub(super) unsafe fn transfer(
    exec: &mut super::Execution,
    id: usize,
    socket: Arc<Socket>,
    bytes: &mut [u8],
    start: usize,
    write: bool,
) -> usize {
    let state = state(id);
    let mut state = lock(&state);
    let parked = (PARKED as usize) << 1;
    let me = exec.thread_id;
    let exec: *mut super::Execution = exec;
    // SAFETY: the caller's execution outlives this operation.
    let park = move || unsafe { super::super::team::io_park(&mut *exec, None) };
    if !write {
        if let Some(answer) = state.take(bytes, start) {
            return answer;
        }
        let ticket = *state
            .read
            .get_or_insert_with(|| super::super::blocking::submit(read_job(socket, bytes.len())));
        return match super::super::blocking::poll::<ReadResult>(ticket, park) {
            super::super::blocking::Polled::Ready(result) => {
                state.read = None;
                state.absorb(result);
                state.take(bytes, start).unwrap_or(parked)
            }
            super::super::blocking::Polled::Parked => parked,
            super::super::blocking::Polled::Missing => {
                state.read = None;
                parked
            }
        };
    }
    let end = start + bytes.len();
    // A write already on the pool: this caller's, being collected, or an
    // earlier one (perhaps of a cancelled writer) to finish first.
    if let Some((ticket, owner, from, to)) = state.write {
        let mine = (owner, from, to) == (me, start, end);
        match super::super::blocking::poll::<WriteResult>(ticket, park) {
            super::super::blocking::Polled::Parked => return parked,
            super::super::blocking::Polled::Ready(result) => {
                state.write = None;
                if mine {
                    return match result {
                        Ok(n) => (start + n) << 1,
                        Err(code) => code,
                    };
                }
            }
            super::super::blocking::Polled::Missing => state.write = None,
        }
    }
    let ticket = super::super::blocking::submit(write_job(socket, bytes.to_vec()));
    state.write = Some((ticket, me, start, end));
    match super::super::blocking::poll::<WriteResult>(ticket, park) {
        super::super::blocking::Polled::Ready(result) => {
            state.write = None;
            match result {
                Ok(n) => (start + n) << 1,
                Err(code) => code,
            }
        }
        _ => parked,
    }
}

/// Operations 4 and 5 on a pipe, for a caller that waits in place: after
/// any read or write on the pool, read once or write everything.
pub(super) fn transfer_waiting(
    id: usize,
    socket: &Socket,
    bytes: &mut [u8],
    write: bool,
) -> Result<usize, usize> {
    let state = state(id);
    {
        let mut state = lock(&state);
        let wait = || None;
        if write {
            if let Some((ticket, ..)) = state.write.take() {
                let _ = super::super::blocking::poll::<WriteResult>(ticket, wait);
            }
        } else {
            if let Some(ticket) = state.read.take() {
                if let super::super::blocking::Polled::Ready(result) =
                    super::super::blocking::poll::<ReadResult>(ticket, wait)
                {
                    state.absorb(result);
                }
            }
            if let Some(answer) = state.take(bytes, 0) {
                return if answer & 1 == 0 && (answer as isize) >= 0 {
                    Ok(answer >> 1)
                } else {
                    Err(answer)
                };
            }
        }
    }
    let mut file = file(socket);
    loop {
        let result = if write {
            file.write_all(bytes).map(|()| bytes.len())
        } else {
            file.read(bytes)
        };
        match result {
            Ok(n) => return Ok(n),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(super::failure(&e)),
        }
    }
}

/// Whether a read of the pipe would answer at once from what the pool
/// already brought in, for operation 7.
pub(super) fn ready(id: usize) -> bool {
    let Some(state) = states().get(&id).cloned() else {
        return false;
    };
    let state = lock(&state);
    !state.leftover.is_empty()
        || state.end.is_some()
        || state.read.is_some_and(super::super::blocking::finished)
}

/// The pipe ID closed: drop its state and abandon its work on the pool.
/// A worker still inside a read or write keeps the pipe open until the
/// call returns, which the child's exit ensures.
pub(super) fn forget(id: usize) {
    let Some(state) = states().remove(&id) else {
        return;
    };
    let state = lock(&state);
    if let Some(ticket) = state.read {
        super::super::blocking::release(ticket);
    }
    if let Some((ticket, ..)) = state.write {
        super::super::blocking::release(ticket);
    }
}
