// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One native stack per worker. Only the selected thread may access the
//! heap, shared dynamic-chain storage or poll context. Parked threads wait
//! with copied tagged roots and no outstanding borrows of shared state.
#[cfg(target_arch = "x86_64")]
mod stack;
use super::{
    ConsSpace, Execution, Packets, PollContext,
    control::{Chain, Local},
};
use std::{
    collections::BTreeMap,
    sync::{
        Condvar, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    thread::{self, Scope},
    time::Instant,
};

#[derive(Default)]
struct Record {
    carrier: Option<usize>,
    handle: Option<usize>,
    cancelled: bool,
    wake_at: u64,
    frames: Vec<usize>,
    name: usize,
    start: Option<usize>,
    result: Option<Result<usize, ()>>,
    parked: Vec<usize>,
}

struct Held {
    key: usize,
    owner: usize,
    depth: usize,
}

#[derive(Default)]
struct State {
    #[cfg(target_arch = "x86_64")]
    stacks: BTreeMap<usize, stack::Stack>,
    fibers: Vec<usize>,
    locks: Vec<Held>,
    waiters: Vec<(usize, usize)>,
    active: usize,
    last: usize,
    closing: bool,
    threads: BTreeMap<usize, Record>,
}

impl State {
    fn select(&mut self) {
        let now = micros();
        let next = self
            .threads
            .range(self.active + 1..)
            .chain(self.threads.iter())
            .find(|(_, t)| t.result.is_none() && (self.closing || t.wake_at <= now))
            .unwrap()
            .0;
        self.active = *next;
        self.threads.get_mut(&self.active).unwrap().wake_at = 0;
    }
}

#[derive(Default)]
pub(super) struct Team {
    workers: AtomicUsize,
    state: Mutex<State>,
    wake: Condvar,
}

impl Team {
    pub fn busy(&self) -> bool {
        self.workers.load(Ordering::Relaxed) != 0
    }

    pub fn trace(&self, mut visit: impl FnMut(&mut usize)) {
        let mut state = self.state.lock().unwrap();
        state.fibers.iter_mut().for_each(&mut visit);
        for lock in &mut state.locks {
            visit(&mut lock.key);
        }
        for (cv, _) in &mut state.waiters {
            visit(cv);
        }
        for record in state.threads.values_mut() {
            visit(&mut record.name);
            if let Some(handle) = &mut record.handle {
                visit(handle);
            }
            if let Some(word) = &mut record.start {
                visit(word);
            }
            if let Some(Ok(word)) = &mut record.result {
                visit(word);
            }
            record.parked.iter_mut().for_each(&mut visit);
        }
    }

    fn park(&self, exec: &Execution, roots: Vec<usize>) -> (Vec<usize>, bool) {
        let id = exec.thread_id;
        let mut state = self.state.lock().unwrap();
        assert_eq!(id, state.active);
        state.threads.get_mut(&id).unwrap().parked = roots;
        #[cfg(target_arch = "x86_64")]
        if !exec.fiber.is_null() {
            // Return to the scheduler on the carrier's stack BEFORE
            // making this fiber runnable or allowing a different worker
            // to collect. No mutex guard survives a stack switch.
            drop(state);
            unsafe {
                stack::suspend(exec.fiber);
            }
            state = self.state.lock().unwrap();
            assert_eq!(state.active, id);
        } else {
            state.select();
            loop {
                self.wake.notify_all();
                state = self
                    .wake
                    .wait_while(state, |s| {
                        s.active != id && s.threads[&s.active].carrier != Some(id)
                    })
                    .unwrap();
                if state.active == id {
                    break;
                }
                let next = state.active;
                let stack = state.stacks.remove(&next).unwrap();
                drop(state);
                unsafe {
                    stack.resume();
                }
                state = self.state.lock().unwrap();
                assert_eq!(state.active, next);
                if state.threads[&next].result.is_none() {
                    state.stacks.insert(next, stack);
                } else {
                    // Only now is it safe to unmap the completed stack.
                    self.workers.fetch_sub(1, Ordering::Relaxed);
                }
                state.select();
            }
        }
        #[cfg(not(target_arch = "x86_64"))]
        {
            state.select();
            self.wake.notify_all();
            state = self.wake.wait_while(state, |s| s.active != id).unwrap();
        }
        (
            std::mem::take(&mut state.threads.get_mut(&id).unwrap().parked),
            state.closing,
        )
    }
}

pub(super) unsafe fn enter(
    session: &mut Team,
    exec: &mut Execution,
    callable: usize,
    count: usize,
    args: *const usize,
    prefix: *mut usize,
) -> usize {
    if exec.context.is_null() {
        return unsafe { super::egcl_enter(exec, callable, count, args, prefix) };
    }
    // Only quiescent state can cross host calls. Native stacks must
    // always leave the scope that owns the borrowed poll context.
    let team = &*session;
    let status = thread::scope(|scope| {
        exec.team = std::ptr::from_ref(team).cast();
        exec.scope = std::ptr::from_ref(scope).cast();
        let status = unsafe { super::egcl_enter(exec, callable, count, args, prefix) };
        if team.busy() {
            team.state.lock().unwrap().closing = true;
            // Keep returned values alive while unjoined workers leave the
            // window. Scope exit joins every OS thread before releasing it.
            let output = unsafe { std::slice::from_raw_parts_mut(prefix, 4) };
            let n = if status == 0 { output[0] } else { 0 };
            let head = n.min(3);
            let tail = n.saturating_sub(3);
            while team.busy() {
                let mut values = output[1..1 + head].to_vec();
                let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
                values.extend_from_slice(&packets.scratch[..tail]);
                unsafe { switch(exec, &mut values) };
                output[1..1 + head].copy_from_slice(&values[..head]);
                unsafe { &mut *exec.packets.cast::<Packets>() }.scratch[..tail]
                    .copy_from_slice(&values[head..]);
            }
        }
        exec.team = std::ptr::null();
        exec.scope = std::ptr::null();
        status
    });
    if session.state.get_mut().unwrap().closing {
        // Forced shutdown invalidates the whole session, including the
        // canonical main-thread handle used to validate Lisp descriptors.
        *session = Team::default();
    }
    status
}

unsafe fn switch(exec: &mut Execution, slots: &mut [usize]) -> bool {
    let team = unsafe { &*exec.team.cast::<Team>() };
    let mut roots = slots.to_vec();
    let mut local = Local::default();
    {
        let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
        let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
        roots.extend(packets.roots().chain(chain.local_roots()).map(|v| *v));
        chain.swap_local(&mut local);
        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.advance(exec.cons_next);
    }
    let (roots, closing) = team.park(exec, roots);
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    chain.swap_local(&mut local);
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let (homes, private) = roots.split_at(slots.len());
    slots.copy_from_slice(homes);
    for (slot, value) in packets.roots().chain(chain.local_roots()).zip(private) {
        *slot = *value;
    }
    (exec.cons_next, exec.cons_end) =
        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.allocation_range();
    exec.slice_end = 0;
    closing
}

fn micros() -> u64 {
    static START: std::sync::OnceLock<Instant> = std::sync::OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_micros() as u64
}

#[inline]
pub(super) unsafe fn schedule(exec: &mut Execution, fp: usize, pc: usize) -> usize {
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        return 0;
    };
    if !team.busy() {
        return 0;
    }
    unsafe { schedule_busy(exec, fp, pc, team) }
}

#[inline(never)]
unsafe extern "C" fn schedule_busy(
    exec: &mut Execution,
    fp: usize,
    pc: usize,
    team: &Team,
) -> usize {
    exec.poll_requested = true;
    exec.poll = Some(super::poll);
    let now = micros();
    if exec.slice_end == 0 {
        exec.slice_end = now + 500;
    }
    if !exec.yield_now && now < exec.slice_end {
        return 0;
    }
    exec.yield_now = false;
    let homes = {
        let ctx = unsafe { &*exec.context.cast::<PollContext>() };
        let registry = ctx
            .registry
            .iter()
            .copied()
            .chain(ctx.helpers.iter().flat_map(|a| a.ranges()))
            .chain(ctx.live.iter().flat_map(super::live::Live::ranges));
        // Snapshot only validated PCs. Never walk another execution's
        // native stack, or retain references into the code registry.
        let mut state = (!exec.fiber.is_null()).then(|| team.state.lock().unwrap());
        let mut frames = state
            .as_mut()
            .map(|s| &mut s.threads.get_mut(&exec.thread_id).unwrap().frames);
        if let Some(trace) = frames.as_mut() {
            trace.clear();
        }
        unsafe {
            crate::walk::suspend(fp, pc, exec.host_fp, registry, |pc| {
                if let Some(trace) = frames.as_mut() {
                    trace.push(pc);
                }
            })
        }
    };
    let Ok(homes) = homes else {
        exec.pending = 5;
        return 1;
    };
    let mut closing = false;
    homes.visit(|slots| closing = unsafe { switch(exec, slots) });
    if closing && exec.thread_id != 0 {
        exec.pending = 5;
        return 1;
    }
    0
}

struct Worker(Execution);
// SAFETY: The scope joins all workers before the owning entry returns.
// Shared pointers are dereferenced only by State::active. Every transfer
// of that right passes through the same mutex. No live compiler callback
// can run on a worker, and its stack, packet buffer and cursor are private.
unsafe impl Send for Worker {}

impl Worker {
    fn run(mut self) {
        let exec = &mut self.0;
        let team = unsafe { &*exec.team.cast::<Team>() };
        let id = exec.thread_id;
        let (callable, closing) = {
            let state = team.state.lock().unwrap();
            let mut state = team.wake.wait_while(state, |s| s.active != id).unwrap();
            (
                state.threads.get_mut(&id).unwrap().start.take().unwrap(),
                state.closing,
            )
        };
        let mut packets = Packets::default();
        exec.packets = std::ptr::from_mut(&mut packets).cast();
        exec.scratch = packets.scratch.as_mut_ptr();
        // Private dynamic bindings and control records. Only the global
        // values and property lists stay shared with the parent's chain.
        let mut chain = unsafe { &mut *exec.chain.cast::<Chain>() }.child();
        exec.chain = std::ptr::from_mut(&mut chain).cast();
        // Inline deoptimization stages at most HOME_LIMIT words per exit.
        let mut inline_data = vec![0usize; crate::abi::HOME_LIMIT as usize];
        exec.inline_data = inline_data.as_mut_ptr();
        (exec.cons_next, exec.cons_end) =
            unsafe { &mut *exec.heap.cast::<ConsSpace>() }.allocation_range();
        let mut prefix = [0; 4];
        let status = if closing {
            1
        } else {
            unsafe { super::egcl_enter(exec, callable, 0, [0; 6].as_ptr(), prefix.as_mut_ptr()) }
        };
        // A native worker cannot leave while its child stacks can still
        // return to it. Keep the primary result live over the drain.
        if exec.fiber.is_null() {
            while team
                .state
                .lock()
                .unwrap()
                .threads
                .values()
                .any(|r| r.carrier == Some(id) && r.result.is_none())
            {
                let n = usize::from(status == 0 && prefix[0] != 0);
                unsafe {
                    switch(exec, &mut prefix[1..1 + n]);
                }
            }
        }
        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.advance(exec.cons_next);
        drop(inline_data);
        let mut state = team.state.lock().unwrap();
        state.threads.get_mut(&id).unwrap().result = Some(if status != 0 {
            Err(())
        } else {
            Ok(if prefix[0] == 0 { exec.nil } else { prefix[1] })
        });
        if !exec.fiber.is_null() {
            return;
        }
        state.select();
        team.workers.fetch_sub(1, Ordering::Relaxed);
        team.wake.notify_all();
    }
}

unsafe extern "C" fn checkpoint(exec: *mut Execution, fp: usize, pc: usize) -> usize {
    if fp & 1 != 0 {
        0
    } else {
        unsafe { super::poll(exec, fp, pc) }
    }
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        exec.pending = 3;
        return exec.nil;
    };
    let mut state = team.state.lock().unwrap();
    state.threads.entry(0).or_insert_with(|| Record {
        name: exec.nil,
        ..Record::default()
    });
    match args {
        [0] => state.threads[&exec.thread_id]
            .carrier
            .unwrap_or(exec.thread_id),
        [28] => {
            let record = &state.threads[&exec.thread_id];
            if record.carrier.is_some() {
                record.name
            } else {
                exec.nil
            }
        }
        // A sleeping fiber gives its stack back to the carrier at the
        // poll immediately following this operation. A sticky cancellation
        // closes the race between the Lisp check and publishing the timer.
        &[34, delay] if delay & 1 == 0 => {
            let record = state.threads.get_mut(&exec.thread_id).unwrap();
            if record.carrier.is_some() {
                if !record.cancelled {
                    record.wake_at = micros().saturating_add((delay >> 1) as u64);
                }
            } else if !team.busy() {
                drop(state);
                thread::sleep(std::time::Duration::from_micros((delay >> 1) as u64));
                return exec.nil;
            }
            exec.yield_now = true;
            exec.poll_requested = true;
            exec.poll = Some(super::poll);
            exec.nil
        }
        &[36, id] => {
            if let Some(record) = state.threads.get_mut(&id).filter(|r| r.carrier.is_some()) {
                record.cancelled = true;
                record.wake_at = 0;
            }
            exec.nil
        }
        &[38, id] => {
            if state.threads.get(&id).is_some_and(|r| r.wake_at != 0) {
                0
            } else {
                exec.nil
            }
        }
        // A handle is an opaque GC object. Internal numeric IDs can be
        // reused after a restore; equality of the handle itself cannot.
        [46, id] | [46, id, _] => {
            let Some(r) = state.threads.get_mut(id).filter(|r| r.carrier.is_none()) else {
                return exec.nil;
            };
            if r.handle.is_none() {
                r.handle = args.get(2).copied();
            }
            r.handle.unwrap_or(exec.nil)
        }
        [48] => {
            if team.busy() {
                0
            } else {
                exec.nil
            }
        }
        &[40, descriptor] => {
            state.fibers.push(descriptor);
            descriptor
        }
        [42] => {
            let objects = &mut unsafe { &mut *exec.heap.cast::<ConsSpace>() }.objects;
            super::allocation_result(
                exec,
                objects.vector(state.fibers.iter().copied()),
                objects.due(),
            )
        }
        &[44, id, count] => {
            let Some(record) = state.threads.get(&id) else {
                return exec.nil;
            };
            if record.result.is_some() || record.carrier.is_none() {
                return exec.nil;
            }
            let ctx = unsafe { &*exec.context.cast::<PollContext>() };
            let mut out = String::new();
            for (i, &pc) in record.frames.iter().take(count >> 1).enumerate() {
                use std::fmt::Write;
                let bodies = ctx
                    .registry
                    .iter()
                    .zip(ctx.bodies)
                    .map(|(r, b)| (r.start, b))
                    .chain(ctx.helpers.iter().flat_map(|a| {
                        a.code
                            .bodies
                            .iter()
                            .map(|b| (a.code.base.as_ptr().addr() + b.start, b))
                    }))
                    .chain(ctx.live.iter().flat_map(|a| {
                        a.installed
                            .iter()
                            .map(|(b, _)| (a.base.as_ptr().addr() + b.start, b))
                    }));
                if let Some((start, b)) = bodies
                    .into_iter()
                    .find(|(start, b)| pc >= *start && pc - *start < b.len)
                {
                    let name = b.name.as_deref().unwrap_or("<lambda>");
                    let _ = writeln!(
                        out,
                        "  {i}: {name} [definition {} +{}]",
                        b.metadata.definition,
                        pc - start
                    );
                }
            }
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            super::allocation_result(exec, heap.string(&out), heap.objects.due())
        }
        [32] => {
            if state
                .threads
                .values()
                .any(|r| r.carrier == Some(exec.thread_id) && r.result.is_none())
            {
                exec.nil
            } else {
                0
            }
        }
        [30] => thread::available_parallelism().map_or(1, usize::from) << 1,
        &[2, callable, name] | &[26, callable, name, _] | &[26, callable, name, _, _]
            if !state.closing =>
        {
            let fiber = args[0] == 26;
            let carrier = args.get(4).copied().unwrap_or_else(|| {
                state.threads[&exec.thread_id]
                    .carrier
                    .unwrap_or(exec.thread_id)
            });
            if !state
                .threads
                .get(&carrier)
                .is_some_and(|r| r.carrier.is_none() && r.result.is_none())
            {
                return exec.nil;
            }
            let ctx = unsafe { &*exec.context.cast::<PollContext>() };
            if ctx.route.is_some()
                || ctx.handoff.is_some()
                || (unsafe { &*exec.heap.cast::<ConsSpace>() }
                    .objects
                    .layout(callable)
                    != Some(crate::abi::CALLABLE_LAYOUT)
                    && !ctx
                        .bodies
                        .iter()
                        .chain(ctx.helpers.iter().flat_map(|a| a.code.bodies.iter()))
                        .any(|b| {
                            std::ptr::from_ref(&*b.callable).addr()
                                | crate::abi::CALLABLE_TAG as usize
                                == callable
                        }))
            {
                exec.pending = 2;
                return exec.nil;
            }
            state.last += 2;
            let id = state.last;
            let worker = Worker(Execution {
                thread_id: id,
                fiber: std::ptr::null_mut(),
                yield_now: false,
                slice_end: 0,
                host_fp: 0,
                inline_entry: 0,
                pending: 0,
                deopts: 0,
                packets: std::ptr::null_mut(),
                scratch: std::ptr::null_mut(),
                capacity: 0,
                poll_requested: true,
                poll: Some(super::poll),
                checkpoint: Some(checkpoint),
                ..*exec
            });
            if fiber {
                #[cfg(target_arch = "x86_64")]
                {
                    if args[3] & 1 != 0 {
                        return exec.nil;
                    }
                    let Some(stack) = stack::Stack::new(worker, args[3] >> 1) else {
                        return exec.nil;
                    };
                    state.stacks.insert(id, stack);
                }
                #[cfg(not(target_arch = "x86_64"))]
                return exec.nil;
            } else {
                // The adapter that installed this pointer waits for the scope
                // before destroying the execution and all borrowed window data.
                let scope = unsafe { &*exec.scope.cast::<Scope<'_, '_>>() };
                if thread::Builder::new()
                    .stack_size(8 << 20)
                    .spawn_scoped(scope, move || worker.run())
                    .is_err()
                {
                    return exec.nil;
                }
            }
            state.threads.insert(
                id,
                Record {
                    carrier: fiber.then_some(carrier),
                    name,
                    start: Some(callable),
                    ..Record::default()
                },
            );
            team.workers.fetch_add(1, Ordering::Relaxed);
            exec.poll_requested = true;
            exec.poll = Some(super::poll);
            id
        }
        &[4, id] => match state.threads.get(&id).map(|r| r.result) {
            None => exec.nil,
            Some(None) => 0,
            Some(Some(Ok(_))) => 2,
            Some(Some(Err(()))) => 4,
        },
        &[6, id] => state.threads.get(&id).map_or(exec.nil, |r| r.name),
        &[8, after] => state
            .threads
            .range(after.saturating_add(1)..)
            .find(|(_, r)| r.carrier.is_none() && r.result.is_none())
            .map_or(exec.nil, |(&id, _)| id),
        &[10, id] if state.threads.get(&id).is_some_and(|r| r.result.is_some()) => {
            let record = state.threads.remove(&id).unwrap();
            if record.carrier.is_some() {
                state.fibers.retain(|&item| item != record.name);
            }
            record.result.unwrap().unwrap_or(exec.nil)
        }
        [12] => {
            if team.busy() {
                exec.yield_now = true;
                exec.poll_requested = true;
                exec.poll = Some(super::poll);
            } else {
                thread::yield_now();
            }
            exec.nil
        }
        [14] => (micros() as usize) << 1,
        // Slots 8..12 are tagged fixnums. Only held locks and registered
        // waiters need native state. Trace their keys instead of hashing
        // moving addresses or serializing pointers into Lisp structures.
        &[16, key, recursive] => {
            if let Some(lock) = state.locks.iter_mut().find(|l| l.key == key) {
                if lock.owner != exec.thread_id {
                    return exec.nil;
                }
                if recursive == exec.nil {
                    return 2; // distinguish invalid recursion from contention
                }
                lock.depth += 1;
            } else {
                state.locks.push(Held {
                    key,
                    owner: exec.thread_id,
                    depth: 1,
                });
            }
            0
        }
        &[18, key] => {
            let Some(i) = state
                .locks
                .iter()
                .position(|l| l.key == key && l.owner == exec.thread_id)
            else {
                return exec.nil;
            };
            state.locks[i].depth -= 1;
            if state.locks[i].depth == 0 {
                state.locks.swap_remove(i);
            }
            0
        }
        &[20, cv, key] => {
            let Some(i) = state
                .locks
                .iter()
                .position(|l| l.key == key && l.owner == exec.thread_id)
            else {
                return exec.nil;
            };
            // Enqueue and unlock under one guard. The caller restores
            // the entire recursive depth, including after a timeout.
            state.waiters.push((cv, exec.thread_id));
            state.locks.swap_remove(i).depth << 1
        }
        &[22, cancel] => {
            match state
                .waiters
                .iter()
                .position(|&(_, id)| id == exec.thread_id)
            {
                None => 2, // notified
                Some(i) if cancel != exec.nil => {
                    state.waiters.remove(i);
                    0 // timed out
                }
                Some(_) => exec.nil,
            }
        }
        &[24, cv, count] => {
            let mut woke = 0;
            state.waiters.retain(|&(key, _)| {
                if key == cv && (count == exec.nil || woke < count) {
                    woke += 2;
                    false
                } else {
                    true
                }
            });
            woke
        }
        _ => {
            exec.pending = exec.type_error;
            exec.nil
        }
    }
}
