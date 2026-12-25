// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A bounded pool for blocking calls that have no nonblocking form, such
//! as getaddrinfo. A fiber or thread submits a job, parks, and collects
//! the result when a worker wakes it, so its carrier runs other fibers
//! meanwhile. OpenJDK does the same job with jdk.internal.misc.Blocker,
//! which lets the scheduler add a compensating carrier; EGCL keeps its
//! carriers fixed and runs the call on a worker instead.
//!
//! Each job has a ticket. A worker stores the result in the ticket's slot
//! and wakes the parked caller while holding the pool lock; the caller
//! takes the result, or abandons the ticket, under the same lock. A
//! caller that has abandoned or collected its ticket can therefore get no
//! stale wakeup, and a late result is simply dropped. Lock order: pool,
//! then the team state.
use std::any::Any;
use std::collections::{HashMap, VecDeque};
use std::sync::{Condvar, Mutex, MutexGuard, OnceLock};

type Value = Box<dyn Any + Send>;
type Job = Box<dyn FnOnce() -> Value + Send>;

/// Workers start on demand, up to this many. Further jobs queue.
const WORKERS: usize = 16;

#[derive(Default)]
struct Slot {
    result: Option<Value>,
    /// The parked caller to wake: its team and ID (team::io_park).
    waiter: Option<(usize, usize)>,
}

#[derive(Default)]
struct State {
    queue: VecDeque<(u64, Job)>,
    slots: HashMap<u64, Slot>,
    next: u64,
    workers: usize,
    idle: usize,
}

#[derive(Default)]
struct Pool {
    state: Mutex<State>,
    work: Condvar,
    /// Notified whenever a job finishes, for callers that cannot park.
    done: Condvar,
}

fn pool() -> &'static Pool {
    static POOL: OnceLock<Pool> = OnceLock::new();
    POOL.get_or_init(Pool::default)
}

fn lock() -> MutexGuard<'static, State> {
    pool().state.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn work() {
    let pool = pool();
    loop {
        let (ticket, job) = {
            let mut state = lock();
            loop {
                if let Some(next) = state.queue.pop_front() {
                    break next;
                }
                state.idle += 1;
                state = pool.work.wait(state).unwrap_or_else(std::sync::PoisonError::into_inner);
                state.idle -= 1;
            }
        };
        let value = job();
        let mut state = lock();
        if let Some(slot) = state.slots.get_mut(&ticket) {
            slot.result = Some(value);
            if let Some((team, id)) = slot.waiter.take() {
                unsafe { super::team::io_wake(team, id) };
            }
        }
        drop(state);
        pool.done.notify_all();
    }
}

/// Run JOB on a worker. Answer its ticket.
pub(super) fn submit<T: Send + 'static>(job: impl FnOnce() -> T + Send + 'static) -> u64 {
    let mut state = lock();
    let ticket = state.next;
    state.next += 1;
    state.slots.insert(ticket, Slot::default());
    state.queue.push_back((ticket, Box::new(move || Box::new(job()) as Value)));
    if state.idle == 0 && state.workers < WORKERS {
        state.workers += 1;
        std::thread::Builder::new()
            .name("egcl-blocking".into())
            .spawn(work)
            .expect("start a blocking-call worker");
    } else {
        pool().work.notify_one();
    }
    ticket
}

/// A ticket whose result is already known, so the caller need not park.
pub(super) fn ready<T: Send + 'static>(value: T) -> u64 {
    let mut state = lock();
    let ticket = state.next;
    state.next += 1;
    state.slots.insert(ticket, Slot { result: Some(Box::new(value)), waiter: None });
    ticket
}

pub(super) enum Polled<T> {
    Ready(T),
    /// Not finished: the caller is armed to park until a worker wakes it.
    Parked,
    /// No such ticket, or a result of another type.
    Missing,
}

/// Take TICKET's result, or arm the caller's park with PARK (which
/// returns its team and ID, or None when it cannot park, in which case
/// this waits for the result in place).
pub(super) fn poll<T: 'static>(ticket: u64, park: impl FnOnce() -> Option<(usize, usize)>) -> Polled<T> {
    let mut state = lock();
    let Some(slot) = state.slots.get_mut(&ticket) else {
        return Polled::Missing;
    };
    if slot.result.is_none() {
        if let Some(waiter) = park() {
            slot.waiter = Some(waiter);
            return Polled::Parked;
        }
        // Only this thread runs Lisp: blocking here holds up no one.
        while state.slots.get(&ticket).is_some_and(|s| s.result.is_none()) {
            state = pool().done.wait(state).unwrap_or_else(std::sync::PoisonError::into_inner);
        }
    }
    let Some(value) = state.slots.remove(&ticket).and_then(|s| s.result) else {
        return Polled::Missing;
    };
    value.downcast::<T>().map_or(Polled::Missing, |v| Polled::Ready(*v))
}

/// Whether TICKET's result is in, without taking it.
#[cfg_attr(not(windows), allow(dead_code))]
pub(super) fn finished(ticket: u64) -> bool {
    lock().slots.get(&ticket).is_some_and(|s| s.result.is_some())
}

/// How many tickets are outstanding, for tests.
pub(super) fn outstanding() -> usize {
    lock().slots.len()
}

/// Abandon TICKET. A job still queued is dropped; one already running
/// finishes and its result is discarded.
pub(super) fn release(ticket: u64) {
    let mut state = lock();
    state.slots.remove(&ticket);
    state.queue.retain(|(t, _)| *t != ticket);
}
