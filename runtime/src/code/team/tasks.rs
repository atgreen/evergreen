// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Threads and fibers on WebAssembly, which has one native thread. Each is
//! a task with its own Lisp stack, and they take turns.
//!
//! The engine's stack cannot be switched. A task gives way at a poll by
//! returning from every frame to whoever ran it, as deep recursion does
//! (wasm.rs), and later resumes in the frames that it left in linear
//! memory. The main thread never returns like that, and neither can a task
//! with runtime or JavaScript frames below its Lisp. Those run the other
//! tasks above themselves until they may go on.
//!
//! All tasks share one queue, that of carrier 0. The carrier of a fiber is
//! only what Lisp sees.
use super::super::wasm::{self, YIELDED};
use super::{
    Chain, Execution, Local, MutexGuard, Ordering, Packets, State, Team,
    ThreadState, diagnostics, micros, refill,
};
use std::ptr::null_mut;

/// A task runs this long before a loop trip or call makes it give way.
const SLICE_MICROS: u64 = 5_000;
/// How long to wait when no task has a deadline. Only the user can end it.
const IDLE_MICROS: u64 = 1_000_000;

pub(super) struct Task {
    exec: Execution,
    stack: wasm::Stack,
    packets: Packets,
    // Borrows only the tables that outlive every task.
    chain: Option<Chain<'static>>,
    /// The dynamic bindings and control records while other tasks run.
    local: Local,
    inline_data: Vec<usize>,
    prefix: [usize; 4],
    /// The poll it left from.
    left: Option<(usize, usize)>,
}

// SAFETY: there is one native thread.
unsafe impl Send for Task {}

impl Drop for Task {
    fn drop(&mut self) {
        self.stack.free();
    }
}

impl Task {
    pub(super) fn new(exec: Execution, size: usize) -> Option<Box<Self>> {
        let mut task = Box::new(Task {
            stack: wasm::Stack::new(size.next_multiple_of(64 << 10))?,
            exec,
            packets: Packets::default(),
            chain: None,
            local: Local::default(),
            inline_data: vec![0; crate::abi::HOME_LIMIT as usize],
            prefix: [0; 4],
            left: None,
        });
        // The box keeps these addresses.
        let this = std::ptr::from_mut(&mut *task);
        let exec = &mut task.exec;
        exec.fiber = this.cast();
        exec.packets = unsafe { &raw mut (*this).packets }.cast();
        exec.scratch = unsafe { (*this).packets.scratch.as_mut_ptr() };
        // SAFETY: the parent's chain borrows the window's tables, and the
        // entry that owns them ends only after every task.
        let chain = unsafe { &mut *exec.chain.cast::<Chain<'static>>() }.child();
        task.chain = Some(chain);
        task.exec.chain = std::ptr::from_mut(task.chain.as_mut().unwrap()).cast();
        task.exec.inline_data = task.inline_data.as_mut_ptr();
        task.exec.local_objects = null_mut();
        task.exec.wasm_reset();
        Some(task)
    }

    /// Run until the task ends or gives way. True if it ended.
    unsafe fn run(&mut self, team: &Team, room: usize) -> bool {
        self.stack.budget = room;
        let below = wasm::mount(self.stack);
        let status = unsafe { self.enter(team) };
        self.stack = wasm::mount(below);
        if status == YIELDED {
            return false;
        }
        self.finish(team, status);
        true
    }

    unsafe fn enter(&mut self, team: &Team) -> usize {
        let exec = &mut self.exec;
        let id = exec.thread_id;
        let (start, roots, closing, fresh) = {
            let mut state = team.state.lock().unwrap();
            let record = state.threads.get_mut(&id).unwrap();
            let start = record.start.take();
            let roots = std::mem::take(&mut record.parked);
            if start.is_some() {
                record.exec = std::ptr::from_mut(exec).addr();
                if !record.interrupts.is_empty() {
                    exec.interrupted.store(true, Ordering::Release);
                }
            }
            let closing = state.closing;
            (start, roots, closing, state.lend(0, exec))
        };
        if let Some((fp, pc)) = self.left.take() {
            unsafe { &mut *exec.chain.cast::<Chain>() }.swap_local(&mut self.local);
            // Nothing moved the frames, so the same walk finds the same homes.
            let Ok(homes) = (unsafe { super::homes(exec, fp, pc, |_| {}) }) else {
                std::process::abort();
            };
            homes.visit(|slots| unsafe { super::take_roots(exec, slots, &roots) });
        }
        if !fresh {
            let _heap = team.lock_heap();
            exec.cons_start = exec.cons_end;
            unsafe { refill(exec) };
        }
        begin_slice(exec);
        let prefix = self.prefix.as_mut_ptr();
        match start {
            Some(_) if closing => 1,
            Some(callable) => unsafe { super::super::egcl_enter(exec, callable, 0, [0; 6].as_ptr(), prefix) },
            None => {
                if closing {
                    exec.pending = 5;
                }
                unsafe { wasm::resume(exec, usize::from(closing), prefix) }
            }
        }
    }

    fn finish(&mut self, team: &Team, status: usize) {
        let exec = &mut self.exec;
        let id = exec.thread_id;
        let mut state = team.state.lock().unwrap();
        state.give_back(0, exec);
        state.cancel_wait(id);
        let record = state.threads.get_mut(&id).unwrap();
        record.exec = 0;
        record.dump = diagnostics::Slot::default();
        record.state = ThreadState::Exited;
        record.result = Some(if status != 0 {
            Err(())
        } else {
            Ok(if self.prefix[0] == 0 { exec.nil } else { self.prefix[1] })
        });
        state.wake_joiners(id);
    }
}

/// Whether EXEC can give way by returning: it is a task, and all below its
/// innermost Lisp frame is Lisp.
pub(super) fn can_return(team: &Team, exec: &Execution) -> bool {
    !exec.fiber.is_null()
        && exec.boundary.is_null()
        && team.state.lock().unwrap().threads[&exec.thread_id].native.is_none()
}

/// Leave EXEC's stack at the poll (FP, PC), with its roots published. The
/// poll must return 1 at once.
pub(super) unsafe fn leave(team: &Team, exec: &mut Execution, fp: usize, pc: usize, roots: Vec<usize>, frames: Vec<usize>) {
    let id = exec.thread_id;
    // SAFETY: Task::new made this pointer, and the task is running.
    let task = exec.fiber.cast::<Task>();
    unsafe {
        (*task).left = Some((fp, pc));
        (&mut *exec.chain.cast::<Chain>()).swap_local(&mut (*task).local);
    }
    let mut state = team.state.lock().unwrap();
    let record = state.threads.get_mut(&id).unwrap();
    record.parked = roots;
    record.dump.parked.clone_from(&frames);
    super::PARK_FRAMES.set(std::mem::replace(&mut record.frames, frames));
    state.give_back(0, exec);
    state.set(id, ThreadState::Parked);
    drop(state);
    unsafe { wasm::give_way(exec, fp, pc) };
}

/// EXEC's turn starts now.
pub(super) fn begin_slice(exec: &mut Execution) {
    exec.slice_end = micros() + SLICE_MICROS;
}

/// Ask for a poll that gives way, if EXEC has had its turn and others wait.
pub(in super::super) fn slice(exec: &mut Execution) {
    if !exec.parallel || !exec.boundary.is_null() {
        return;
    }
    let now = micros();
    if now < exec.slice_end {
        return;
    }
    exec.slice_end = now + SLICE_MICROS;
    if let Some(team) = unsafe { exec.team.cast::<Team>().as_ref() } {
        let state = team.state.lock().unwrap();
        // The thread that runs this task is in no queue.
        let below = exec.thread_id != 0
            && (wasm::interrupt_waiting()
                || state.hosts.last().is_some_and(|host| {
                    let host = &state.threads[host];
                    host.wake_at <= now || !host.interrupts.is_empty()
                }));
        if below
            || state.carriers.get(&0).is_some_and(|c| {
                !c.ready.is_empty() || c.timers.first().is_some_and(|&(at, _)| at <= now)
            })
        {
            exec.yield_now = true;
            exec.poll = Some(super::super::poll);
            exec.poll_requested = true;
        }
    }
}

impl Team {
    /// Run other tasks until thread ID, whose roots are published, may go
    /// on. Each gets at most one turn before it does, and ROOM octets of Lisp
    /// stack in one segment.
    pub(super) fn take_turns<'a>(&'a self, mut state: MutexGuard<'a, State>, id: usize, room: usize) -> MutexGuard<'a, State> {
        state.hosts.push(id);
        state = self.turns(state, id, room);
        state.hosts.pop();
        state
    }

    fn turns<'a>(&'a self, mut state: MutexGuard<'a, State>, id: usize, room: usize) -> MutexGuard<'a, State> {
        let mut turns = usize::MAX;
        loop {
            let now = micros();
            let queue = state.carriers.entry(0).or_default();
            while let Some(&(at, next)) = queue.timers.first() {
                if at > now {
                    break;
                }
                queue.timers.pop_first();
                queue.ready.push_back(next);
            }
            turns = turns.min(queue.ready.len());
            if turns > 0 {
                turns -= 1;
                let next = queue.ready.pop_front().unwrap();
                let mut task = state.resume(next).stack.take().unwrap();
                drop(state);
                // SAFETY: only a task in no queue runs, and this took it.
                let ended = unsafe { task.run(self, room) };
                state = self.state.lock().unwrap();
                if ended {
                    self.retire(&mut state, next);
                    drop(task);
                } else {
                    let closing = state.closing;
                    let record = state.threads.get_mut(&next).unwrap();
                    record.stack = Some(task);
                    let at = record.wake_at;
                    let ready = at == 0 || closing || !record.interrupts.is_empty();
                    let queue = state.carriers.get_mut(&0).unwrap();
                    if ready {
                        queue.ready.push_back(next);
                    } else {
                        queue.timers.insert((at, next));
                    }
                }
                continue;
            }
            let record = &state.threads[&id];
            if state.closing
                || !record.interrupts.is_empty()
                || record.wake_at <= now
                || id == 0 && wasm::interrupt_waiting()
            {
                return state;
            }
            let deadline = record.wake_at;
            let queue = &state.carriers[&0];
            if queue.ready.is_empty() {
                let deadline = queue.timers.first().map_or(deadline, |&(at, _)| at.min(deadline));
                drop(state);
                wasm::pause(std::time::Duration::from_micros(deadline.saturating_sub(now).min(IDLE_MICROS)));
                state = self.state.lock().unwrap();
            }
            turns = usize::MAX;
        }
    }

    /// Count out the task ID, which ended.
    fn retire(&self, state: &mut State, id: usize) {
        // Its joiner may have removed the record already.
        let carrier = state.owners.remove(&id);
        if let Some(carrier) = carrier
            && let Some(owner) = state.carriers.get_mut(&carrier)
        {
            owner.live -= 1;
            if owner.live == 0 && owner.idle_hook {
                state.wake(carrier);
            }
        }
        state.signal();
        if self.workers.fetch_sub(1, Ordering::Release) == 1 {
            // Let the last thread leave parallel mode at its next poll.
            state.arm_others(id);
        }
    }
}
