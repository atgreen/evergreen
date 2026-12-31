// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One native stack per worker. Threads run Lisp in parallel. Rust helpers
//! that touch the shared heap hold `Team::heap`. A collection stops every
//! other thread at a poll, where it parks with copied tagged roots and no
//! outstanding borrows of shared state.
#[cfg(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos"))]
#[cfg_attr(windows, path = "team/windows.rs")]
#[cfg_attr(all(not(target_arch = "x86_64"), not(target_os = "macos")), path = "team/ucontext.rs")]
#[cfg_attr(all(target_arch = "aarch64", target_os = "macos"), path = "team/arm64.rs")]
mod stack;
#[cfg(target_family = "wasm")]
pub(super) mod tasks;
pub(super) mod diagnostics;
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use crate::heap::objects::LocalObjects;
use crate::abi::{self, atomic_op, thread_op};
use super::{
    ConsSpace, Execution, Packets, PollContext,
    control::{Chain, Local},
};
use crate::time::Instant;
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    sync::{
        Arc, Condvar, Mutex, MutexGuard,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    thread::{self, Scope},
};

/// What a thread or fiber is doing, as HotSpot's JavaThreadState. Only
/// `InLisp` can hold unpublished references, so a collection waits for
/// exactly the threads in that state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum ThreadState {
    /// Created but not yet running.
    #[default]
    New,
    /// Running Lisp or a Rust helper called from it.
    InLisp,
    /// Running a deferred native job with its roots published.
    Native,
    /// Waiting at a poll with its roots published.
    Parked,
    /// Finished.
    Exited,
}

#[derive(Default)]
struct Record {
    dump: diagnostics::Slot,
    stack_bytes: usize,
    state: ThreadState,
    carrier: Option<usize>,
    handle: Option<usize>,
    cancelled: bool,
    wake_at: u64,
    frames: Vec<usize>,
    name: usize,
    start: Option<usize>,
    result: Option<Result<usize, ()>>,
    parked: Vec<usize>,
    // The running execution, armed by a collector. Zero when not running.
    exec: usize,
    // The mutex word is a moving Lisp cons, rooted along with its queue.
    mutex: Option<usize>,
    wait: Option<diagnostics::Wait>,
    // The execution this one is parked joining, keyed in JOIN_WAITERS.
    joining: Option<usize>,
    #[cfg(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos"))]
    stack: Option<stack::Stack>,
    // While it neither runs nor waits below another task.
    #[cfg(target_family = "wasm")]
    stack: Option<Box<tasks::Task>>,
    // A blocking native call deferred to this thread's next park, where
    // it runs with roots published, and its raw result.
    native: Option<NativeJob>,
    native_result: Option<Box<dyn std::any::Any + Send>>,
    // Functions other threads asked this one to run at its next poll
    // (INTERRUPT-THREAD), oldest first. Collection roots.
    interrupts: std::collections::VecDeque<usize>,
    // The native thread running this one's Lisp, for the profiler's
    // sampling signal. Meaningful only while EXEC is nonzero.
    pthread: usize,
}

/// Work that touches no managed memory, such as a foreign call whose
/// arguments are already raw words. It runs while the thread is parked,
/// so collections need not wait for it (HotSpot's _thread_in_native).
pub(super) struct NativeJob(Box<dyn FnOnce() -> Box<dyn std::any::Any + Send> + Send>);

struct Held {
    key: usize,
    owner: usize,
    depth: usize,
}

/// Only the owning native thread dispatches these stacks. A mounted
/// stack is in neither queue. The team lock makes publishing its roots,
/// parking and observing a concurrent wakeup one atomic transition.
#[derive(Default)]
struct Carrier {
    ready: VecDeque<usize>,
    timers: BTreeSet<(u64, usize)>,
    live: usize,
        wake: Arc<super::precise::Wake>,
    // Blocked on WAKE. Notifying a running carrier costs a futex call
    // for nothing; it rechecks its queues before it blocks again.
    waiting: bool,
    // The mounted fiber and when its slice began, for the monitor.
    running: Option<(usize, u64)>,
    buffers: Buffers,
    stopping: bool,
    idle_hook: bool,
}

#[derive(Default)]
struct MutexQueue {
    ids: VecDeque<usize>,
    // Last validated owner. Invalidate on release, even if other
    // contenders remain. Never ask a reporter to read a moving cons.
    owner: Option<usize>,
    serial: usize,
}

#[derive(Default)]
struct State {
    symbols: diagnostics::Symbols,
    code_sizes: diagnostics::CodeSizes,
    carriers: BTreeMap<usize, Carrier>,
    event_waiters: BTreeSet<usize>,
    // Target execution -> executions parked until it exits. Go keeps a
    // wait queue on each channel; an exit wakes only its own joiners.
    join_waiters: BTreeMap<usize, Vec<usize>>,
    mutex_waiters: BTreeMap<usize, MutexQueue>,
    queue_serial: usize,
    // Descriptor -> creation order, including fibers not yet submitted.
    fibers: BTreeMap<usize, usize>,
    serial: usize,
    locks: Vec<Held>,
    waiters: Vec<(usize, usize)>,
    last: usize,
    closing: bool,
    threads: BTreeMap<usize, Record>,
    stop: bool,
    // The slice monitor runs while fibers may.
    monitor: bool,
    // Live fiber -> its carrier. The record can go before the count does.
    #[cfg(target_family = "wasm")]
    owners: BTreeMap<usize, usize>,
    // Threads that run others above themselves while they wait, the last on top.
    #[cfg(target_family = "wasm")]
    hosts: Vec<usize>,
}

/// The allocation buffers a carrier's fibers share, as Go's mcache
/// belongs to a P rather than to a goroutine. The mounted fiber borrows
/// them and gives them back when it parks or finishes, under the state
/// lock, so a parked fiber holds no nursery or eden space.
#[derive(Default)]
struct Buffers {
    // Cursor, end and start of a cons grant, and the EPOCH it belongs to.
    cons: Option<(usize, usize, usize, u64)>,
    objects: Box<crate::heap::objects::LocalObjects>,
}

impl Carrier {
    fn notify(&self) {
        if self.waiting {
            self.wake.notify_one();
        }
    }
}

// The collector reads roots, then visits them again in the same order
// with forwarding addresses. Rebuild indexes only when keys actually move.
fn trace_keys<V>(map: &mut BTreeMap<usize, V>, visit: &mut impl FnMut(&mut usize)) {
    let mut moved = Vec::new();
    for &key in map.keys() {
        let mut new = key;
        visit(&mut new);
        if new != key {
            moved.push((key, new));
        }
    }
    // A destination can be another key's old address.
    let values: Vec<_> = moved
        .into_iter()
        .map(|(old, new)| (new, map.remove(&old).unwrap()))
        .collect();
    map.extend(values);
}

impl State {
    fn set(&mut self, id: usize, to: ThreadState) {
        if let Some(record) = self.threads.get_mut(&id) {
            record.state = to;
        }
    }

    /// Threads other than `id` that may hold unpublished references.
    fn in_lisp_except(&self, id: usize) -> impl Iterator<Item = usize> + '_ {
        self.threads
            .iter()
            .filter(move |&(&other, r)| other != id && r.state == ThreadState::InLisp)
            .map(|(&other, _)| other)
    }

    /// A wake can precede the switch back to the carrier. In that
    /// case the zero deadline makes the carrier enqueue the stack when
    /// it gets it back. Otherwise move it out of the timer index once.
    fn wake(&mut self, id: usize) {
        let Some(record) = self.threads.get_mut(&id).filter(|r| r.result.is_none()) else {
            return;
        };
        record.wait = None;
        let deadline = std::mem::take(&mut record.wake_at);
        // Every task on WebAssembly is in one queue (tasks.rs).
        let owner = if cfg!(target_family = "wasm") { (id != 0).then_some(0) } else { record.carrier };
        if let Some(owner) = owner {
            let carrier = self.carriers.entry(owner).or_default();
            if carrier.timers.remove(&(deadline, id)) {
                carrier.ready.push_back(id);
                carrier.notify();
            }
        } else if let Some(carrier) = self.carriers.get(&id) {
            carrier.notify();
        }
    }

    // Only generic waits (joins, condition variables, native locks)
    // use this sequence. Mutex contenders have their own queues.
    fn signal(&mut self) {
        EVENTS.fetch_add(1, Ordering::AcqRel);
        for id in std::mem::take(&mut self.event_waiters) {
            self.wake(id);
        }
    }

    /// Lend carrier `owner`'s buffers to the fiber `exec` about to run on
    /// it. False if its cons grant is gone, from before a collection: the
    /// caller must refill, under the heap lock, after releasing this one.
    fn lend(&mut self, owner: usize, exec: &mut Execution) -> bool {
        let buffers = &mut self.carriers.entry(owner).or_default().buffers;
        exec.local_objects = std::ptr::from_mut(&mut *buffers.objects).cast();
        match buffers.cons.take() {
            Some((next, end, start, epoch)) if epoch == EPOCH.load(Ordering::Acquire) => {
                (exec.cons_next, exec.cons_end, exec.cons_start) = (next, end, start);
                true
            }
            _ => false,
        }
    }

    /// Return the buffers the fiber `exec` borrowed from carrier `owner`.
    /// The fiber is still InLisp, so no collection can intervene.
    fn give_back(&mut self, owner: usize, exec: &mut Execution) {
        let buffers = &mut self.carriers.entry(owner).or_default().buffers;
        let epoch = EPOCH.load(Ordering::Acquire);
        buffers.cons = Some((exec.cons_next, exec.cons_end, exec.cons_start, epoch));
        exec.local_objects = std::ptr::null_mut();
    }

    /// Wake the executions parked joining `id`, which has exited.
    fn wake_joiners(&mut self, id: usize) {
        for waiter in self.join_waiters.remove(&id).unwrap_or_default() {
            if let Some(record) = self.threads.get_mut(&waiter) {
                record.joining = None;
            }
            self.wake(waiter);
        }
    }

    fn release(&mut self, word: usize) {
        if let Some(queue) = self.mutex_waiters.get_mut(&word) {
            queue.owner = None;
            let id = queue.ids.pop_front().unwrap();
            if queue.ids.is_empty() {
                self.mutex_waiters.remove(&word);
            }
            self.threads.get_mut(&id).unwrap().mutex = None;
            self.wake(id);
        }
    }

    fn cancel_wait(&mut self, id: usize) {
        self.event_waiters.remove(&id);
        let record = self.threads.get_mut(&id).unwrap();
        if let Some(target) = record.joining.take()
            && let Some(queue) = self.join_waiters.get_mut(&target)
        {
            queue.retain(|&waiter| waiter != id);
            if queue.is_empty() {
                self.join_waiters.remove(&target);
            }
        }
        let record = self.threads.get_mut(&id).unwrap();
        // Timeout, cancellation or interrupt before the owner released.
        if let Some(word) = record.mutex.take() {
            let queue = self.mutex_waiters.get_mut(&word).unwrap();
            queue.ids.retain(|&waiter| waiter != id);
            if queue.ids.is_empty() {
                self.mutex_waiters.remove(&word);
            }
        }
        record.wait = None;
        record.wake_at = 0;
    }

    fn resume(&mut self, id: usize) -> &mut Record {
        self.cancel_wait(id);
        let record = self.threads.get_mut(&id).unwrap();
        record.state = ThreadState::InLisp;
        record
    }

    fn close(&mut self) {
        self.closing = true;
        for carrier in self.carriers.values_mut() {
            for (_, id) in std::mem::take(&mut carrier.timers) {
                carrier.ready.push_back(id);
            }
            carrier.wake.notify_one();
        }
    }

    // Request a poll from every other running execution. Store the
    // callback before the flag the compiled fast path tests.
    fn arm_others(&self, id: usize) {
        for (&other, record) in &self.threads {
            if other != id && record.exec != 0 {
                let exec = record.exec as *mut Execution;
                unsafe {
                    std::ptr::write_volatile(&raw mut (*exec).poll, Some(super::poll));
                    std::ptr::write_volatile(&raw mut (*exec).poll_requested, true);
                }
            }
        }
    }
}

/// Releases, notifications and exits, for waiters that park, and
/// collections so far. Atomic so hot reads need not take the team mutex.
/// Process-wide: only one team runs threads at a time.
static EVENTS: AtomicU64 = AtomicU64::new(0);
static EPOCH: AtomicU64 = AtomicU64::new(0);

/// Cons cells reserved at a time by each parallel thread.
const CONS_GRANT: usize = 1024;
const WORKER_STACK: usize = 8 << 20;
/// A fiber's first grant. Each refill doubles it up to CONS_GRANT, as
/// HotSpot sizes TLABs: a parked fiber keeps its grant, and thousands of
/// fibers that cons a few cells each would otherwise fill the nursery
/// with reserved space.
const FIBER_GRANT: usize = 64;

#[derive(Default)]
pub(super) struct Team {
    published: crate::heap::PublishedHeap,
    workers: AtomicUsize,
    state: Arc<Mutex<State>>,
    wake: Condvar,
    // Serializes Rust helpers that touch the shared heap and runtime tables.
    pub(super) heap: Mutex<()>,
    stopping: AtomicBool,
    // Heat of each primary-window profile site before parallel mode.
    frozen: Mutex<Vec<(usize, u32)>>,
    // Hot entry counters with a T2 request, by when it was first made.
    requests: Mutex<std::collections::HashMap<usize, Instant>>,
    // Compiled T2 entries waiting for a safepoint to install them.
    installs: Mutex<Vec<super::live::EntryCandidate>>,
    installs_ready: AtomicBool,
}

/// How long a hot entry counter keeps counting while its T2 code is
/// requested, before it freezes as one that cannot be promoted.
const PROMOTION_WAIT: std::time::Duration = std::time::Duration::from_secs(2);

impl Team {
    /// The Lisp handle of thread `id`, if one is installed.
    pub(super) fn thread_handle(&self, id: usize) -> Option<usize> {
        self.state.lock().unwrap().threads.get(&id).and_then(|r| r.handle)
    }

    /// Install `handle` for thread `id` unless it already has one.
    pub(super) fn adopt_thread_handle(&self, id: usize, handle: usize) {
        if let Some(record) = self.state.lock().unwrap().threads.get_mut(&id) {
            record.handle.get_or_insert(handle);
        }
    }

    pub(super) fn reset_code_sizes(&self) {
        self.state.lock().unwrap().code_sizes = Default::default();
    }

    pub fn busy(&self) -> bool {
        self.workers.load(Ordering::Acquire) != 0
    }

    #[track_caller]
    pub(super) fn lock_heap(&self) -> super::lockstat::HeapGuard<'_> {
        self.lock_heap_named(super::lockstat::Site::Caller(std::panic::Location::caller()))
    }

    pub(super) fn lock_heap_named(&self, site: super::lockstat::Site) -> super::lockstat::HeapGuard<'_> {
        super::lockstat::acquire(&self.heap, site)
    }

    pub(super) fn stopping(&self) -> bool {
        self.stopping.load(Ordering::SeqCst)
    }

    pub fn trace(&self, mut visit: impl FnMut(&mut usize)) {
        let mut state = self.state.lock().unwrap();
        trace_keys(&mut state.fibers, &mut visit);
        trace_keys(&mut state.mutex_waiters, &mut visit);
        for lock in &mut state.locks {
            visit(&mut lock.key);
        }
        for (cv, _) in &mut state.waiters {
            visit(cv);
        }
        for record in state.threads.values_mut() {
            visit(&mut record.name);
            if let Some(word) = &mut record.mutex {
                visit(word);
            }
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
            record.interrupts.iter_mut().for_each(&mut visit);
        }
    }

    /// Wait at a poll with `roots` published. A fiber yields to its
    /// carrier, which resumes it only between collections.
    /// A native thread first runs its own runnable fibers, then resumes
    /// once it is due and no collection is in progress.
    /// For a fiber, the third value says whether it resumed with a valid
    /// cons grant from its carrier; native threads keep their own.
    #[cfg_attr(target_family = "wasm", allow(unreachable_code, unused_variables))]
    fn park(&self, exec: &mut Execution, roots: Vec<usize>, frames: Vec<usize>) -> (Vec<usize>, bool, Option<bool>) {
        let id = exec.thread_id;
        let started = super::flight::active().then(Instant::now);
        let mut state = self.state.lock().unwrap();
        let record = state.threads.get_mut(&id).unwrap();
        let wait_kind = started.and(record.wait).map(|w| {
            if record.mutex.is_some() {
                "mutex-wait"
            } else if w.join.is_some() {
                "join-wait"
            } else {
                "condition-wait"
            }
        });
        record.parked = roots;
        // Keep the last published fiber backtrace available even while
        // running. The overwritten buffer is private until the next park.
        let published = if record.carrier.is_none() {
            &mut record.dump.parked
        } else {
            &mut record.frames
        };
        PARK_FRAMES.set(std::mem::replace(published, frames));
        if let Some(job) = record.native.take() {
            // In native code: counted out, roots published, no locks held.
            // A fiber stays mounted on its carrier, as Loom pins a virtual
            // thread during a native call.
            state.set(id, ThreadState::Native);
            self.wake.notify_all();
            drop(state);
            super::flight::emit("native-enter", 0, None);
            let result = (job.0)();
            super::flight::emit(if exec.fiber.is_null() { "native" } else { "carrier-pin" }, 0, started);
            // The job kept every other task waiting.
            #[cfg(target_family = "wasm")]
            tasks::slice(exec);
            state = self.state.lock().unwrap();
            state.threads.get_mut(&id).unwrap().native_result = Some(result);
            state.set(id, ThreadState::Parked);
            state = self.wake.wait_while(state, |s| s.stop).unwrap();
            state.set(id, ThreadState::InLisp);
            let (roots, closing) = self.unpark(state, id);
            return (roots, closing, None);
        }
        #[cfg(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos"))]
        if !exec.fiber.is_null() {
            let owner = state.threads[&id].carrier.unwrap();
            state.give_back(owner, exec);
            state.set(id, ThreadState::Parked);
            if state.stop {
                self.wake.notify_all();
            }
            drop(state);
            if started.is_some() {
                super::flight::emit("suspend", 0, None);
            }
            unsafe { stack::suspend(exec.fiber) };
            if started.is_some() {
                super::flight::emit("resume", 0, started);
                if let Some(kind) = wait_kind {
                    super::flight::emit(kind, 0, started);
                }
            }
            let mut state = self.state.lock().unwrap();
            // The carrier that resumed this stack lends its buffers.
            let owner = state.threads[&id].carrier.unwrap();
            let fresh = state.lend(owner, exec);
            let (roots, closing) = self.unpark(state, id);
            return (roots, closing, Some(fresh));
        }
        #[cfg(target_family = "wasm")]
        {
            let task = !exec.fiber.is_null();
            if task {
                state.give_back(0, exec);
            }
            state.set(id, ThreadState::Parked);
            let mut state = self.take_turns(state, id, super::wasm::room_above(exec));
            if let Some(carrier) = state.carriers.get_mut(&id) {
                carrier.idle_hook = false;
            }
            state.resume(id);
            let fresh = task.then(|| state.lend(0, exec));
            let (roots, closing) = self.unpark(state, id);
            return (roots, closing, fresh);
        }
        state.set(id, ThreadState::Parked);
        if state.stop {
            self.wake.notify_all();
        }
        let observe = super::flight::observing();
        let wake = state.carriers.entry(id).or_default().wake.clone();
        loop {
            state = self.wake.wait_while(state, |s| s.stop).unwrap();
            let now = micros();
            #[cfg(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos"))]
            {
                let carrier = state.carriers.get_mut(&id).unwrap();
                while let Some(&(at, next)) = carrier.timers.first() {
                    if at > now {
                        break;
                    }
                    carrier.timers.pop_first();
                    carrier.ready.push_back(next);
                }
                if let Some(next) = carrier.ready.pop_front() {
                    carrier.running = Some((next, micros()));
                    let stack = state.resume(next).stack.take().unwrap();
                    drop(state);
                    if observe {
                        super::flight::mount(id, next);
                        super::flight::emit("dispatch", 0, None);
                    }
                    unsafe { stack.resume() };
                    if observe {
                        super::flight::mount(id, 0);
                    }
                    state = self.state.lock().unwrap();
                    state.carriers.get_mut(&id).unwrap().running = None;
                    // A joiner can consume the result before the final
                    // switch back. Only this carrier can retire the stack.
                    if let Some(r) = state.threads.get_mut(&next).filter(|r| r.result.is_none()) {
                        r.stack = Some(stack);
                        let at = r.wake_at;
                        let ready = at == 0 || !r.interrupts.is_empty() || state.closing;
                        let carrier = state.carriers.get_mut(&id).unwrap();
                        if ready {
                            carrier.ready.push_back(next);
                        } else {
                            carrier.timers.insert((at, next));
                        }
                    } else {
                        let carrier = state.carriers.get_mut(&id).unwrap();
                        carrier.live -= 1;
                        if carrier.live == 0 && carrier.idle_hook {
                            state.wake(id);
                        }
                        state.signal();
                        if self.workers.fetch_sub(1, Ordering::Relaxed) == 1 {
                            state.arm_others(id);
                        }
                        drop(state);
                        drop(stack);
                        state = self.state.lock().unwrap();
                    }
                    continue;
                }
            }
            let record = &state.threads[&id];
            if state.closing || !record.interrupts.is_empty() || record.wake_at <= now {
                break;
            }
            let deadline = state.carriers[&id].timers.first()
                .map_or(record.wake_at, |&(at, _)| at.min(record.wake_at));
            let timeout = (deadline != u64::MAX).then(|| std::time::Duration::from_micros(deadline - now));
            state.carriers.get_mut(&id).unwrap().waiting = true;
            state = wake.wait(state, &self.state, timeout);
            state.carriers.get_mut(&id).unwrap().waiting = false;
        }
        state.carriers.get_mut(&id).unwrap().idle_hook = false;
        super::flight::emit(wait_kind.unwrap_or("park"), 0, started);
        state.resume(id);
        let (roots, closing) = self.unpark(state, id);
        (roots, closing, None)
    }

    fn unpark(&self, mut state: MutexGuard<'_, State>, id: usize) -> (Vec<usize>, bool) {
        (
            std::mem::take(&mut state.threads.get_mut(&id).unwrap().parked),
            state.closing,
        )
    }

    /// Stop every other thread at a poll. Returns false, without
    /// stopping anything, if another collection is already pending.
    pub(super) fn begin_collection(&self, id: usize) -> bool {
        let mut state = self.state.lock().unwrap();
        if state.stop {
            return false;
        }
        state.stop = true;
        self.stopping.store(true, Ordering::SeqCst);
        state.arm_others(id);
        // EGCL_SAFEPOINT_TRACE reports the time to stop every thread and
        // the last one waited for, as HotSpot's safepoint logging does.
        let started = Instant::now();
        let mut last = None;
        let state = self
            .wake
            .wait_while(state, |s| {
                last = s.in_lisp_except(id).next().or(last);
                s.in_lisp_except(id).next().is_some()
            })
            .unwrap();
        super::flight::emit("safepoint", state.threads.len(), Some(started));
        if std::env::var_os("EGCL_SAFEPOINT_TRACE").is_some() {
            eprintln!(
                "safepoint sync_us={} last_thread={:?} threads={}",
                started.elapsed().as_micros(),
                last,
                state.threads.len()
            );
        }
        true
    }

    /// Expire every allocation buffer granted before a collection. Call
    /// with the heap lock that covered the collection still held. An
    /// exiting carrier is no longer stopped for collections, and returns
    /// its buffer under that lock if the epoch still matches. Were the
    /// lock released first, it could match a cursor into the old nursery.
    fn expire_grants(&self) {
        EPOCH.fetch_add(1, Ordering::AcqRel);
    }

    /// Restart the other threads after a stop that moved no object, so
    /// they keep their allocation buffers.
    fn end_stop(&self) {
        let mut state = self.state.lock().unwrap();
        state.stop = false;
        self.stopping.store(false, Ordering::SeqCst);
        self.wake.notify_all();
    }

    /// Index the private objects of every registered thread. Only while
    /// every other thread is stopped.
    fn adopt_local_objects(&self, heap: &mut ConsSpace) {
        let mut state = self.state.lock().unwrap();
        // Fibers allocate in their carriers' buffers. Visiting those, not
        // every fiber record, keeps this independent of parked fibers.
        for carrier in state.carriers.values_mut() {
            heap.objects.adopt(&mut carrier.buffers.objects);
        }
        for record in state.threads.values() {
            if record.exec == 0 || record.carrier.is_some() {
                continue;
            }
            let exec = record.exec as *mut Execution;
            if let Some(local) = unsafe { (*exec).local_objects.cast::<crate::heap::objects::LocalObjects>().as_mut() } {
                heap.objects.adopt(local);
            }
        }
    }

    fn epoch(&self) -> u64 {
        EPOCH.load(Ordering::Acquire)
    }
}

pub(super) unsafe fn enter(
    session: &mut Team,
    symbols: &diagnostics::Symbols,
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
    diagnostics::register(&team.state);
    let status = thread::scope(|scope| {
        exec.team = std::ptr::from_ref(team).cast();
        exec.scope = std::ptr::from_ref(scope).cast();
        {
            let mut state = team.state.lock().unwrap();
            state.symbols = symbols.clone();
            state.code_sizes = Default::default();
            let main = state.threads.entry(0).or_insert_with(|| Record {
                name: exec.nil,
                ..Record::default()
            });
            main.exec = std::ptr::from_mut(exec).addr();
            main.pthread = native_thread();
            main.state = ThreadState::InLisp;
        }
        let status = unsafe { super::egcl_enter(exec, callable, count, args, prefix) };
        if team.busy() {
            team.state.lock().unwrap().close();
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
                unsafe { switch(exec, &mut values, Vec::new()) };
                output[1..1 + head].copy_from_slice(&values[..head]);
                unsafe { &mut *exec.packets.cast::<Packets>() }.scratch[..tail]
                    .copy_from_slice(&values[head..]);
            }
        }
        {
            let mut state = team.state.lock().unwrap();
            if let Some(main) = state.threads.get_mut(&0) {
                main.dump = diagnostics::Slot::default();
                main.exec = 0;
                main.state = ThreadState::New;
            }
        }
        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.retire(exec.cons_next, exec.cons_end);
        if exec.parallel {
            unsafe { leave_parallel(exec) };
        }
        exec.team = std::ptr::null();
        exec.scope = std::ptr::null();
        status
    });
    if session.state.lock().unwrap().closing {
        // Forced shutdown invalidates the whole session, including the
        // canonical main-thread handle used to validate Lisp descriptors.
        *session = Team::default();
    }
    status
}

/// Every root of EXEC: its homes in SLOTS, saved packets and bindings.
#[cfg(target_family = "wasm")]
fn gather_roots(exec: &mut Execution, slots: &[usize]) -> Vec<usize> {
    let (packets, chain) = unsafe { (&mut *exec.packets.cast::<Packets>(), &mut *exec.chain.cast::<Chain>()) };
    let mut roots = slots.to_vec();
    roots.extend(packets.roots().chain(chain.local_roots()).map(|v| *v));
    roots
}

/// Put back what `gather_roots` returned, after any collections.
#[cfg(target_family = "wasm")]
unsafe fn take_roots(exec: &mut Execution, slots: &mut [usize], roots: &[usize]) {
    let (packets, chain) = unsafe { (&mut *exec.packets.cast::<Packets>(), &mut *exec.chain.cast::<Chain>()) };
    let (homes, private) = roots.split_at(slots.len());
    slots.copy_from_slice(homes);
    for (slot, value) in packets.roots().chain(chain.local_roots()).zip(private) {
        *slot = *value;
    }
}

unsafe fn switch(exec: &mut Execution, slots: &mut [usize], frames: Vec<usize>) -> bool {
    let team = unsafe { &*exec.team.cast::<Team>() };
    let mut roots = slots.to_vec();
    let mut local = Local::default();
    {
        let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
        let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
        roots.extend(packets.roots().chain(chain.local_roots()).map(|v| *v));
        chain.swap_local(&mut local);
        // While threads run, the cursor lies in this thread's own grant,
        // which already moved the shared cursor past it: nothing to
        // publish, and no lock to take on every park.
        if !team.busy() {
            let _heap = team.lock_heap();
            unsafe { &mut *exec.heap.cast::<ConsSpace>() }.advance(exec.cons_next);
        }
    }
    let epoch = team.epoch();
    let (roots, closing, lent) = team.park(exec, roots, frames);
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    chain.swap_local(&mut local);
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let (homes, private) = roots.split_at(slots.len());
    slots.copy_from_slice(homes);
    for (slot, value) in packets.roots().chain(chain.local_roots()).zip(private) {
        *slot = *value;
    }
    // A collection resets the nursery, including every granted buffer.
    // A fiber resumed with its carrier's grant, unless that one expired.
    if lent.map_or(team.epoch() != epoch, |fresh| !fresh) {
        let _heap = team.lock_heap();
        unsafe { refill(exec) };
    }
    exec.slice_end = 0;
    #[cfg(target_family = "wasm")]
    tasks::begin_slice(exec);
    closing
}

/// Reload the inline cons cursor: the whole free nursery for a lone
/// thread, otherwise a private grant. Callers hold the heap lock when
/// other threads run.
pub(super) unsafe fn refill(exec: &mut Execution) {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let parallel = unsafe { exec.team.cast::<Team>().as_ref() }.is_some_and(Team::busy);
    let cells = if exec.fiber.is_null() {
        CONS_GRANT
    } else {
        let last = (exec.cons_end - exec.cons_start) / size_of::<[usize; 2]>();
        (last * 2).clamp(FIBER_GRANT, CONS_GRANT)
    };
    (exec.cons_next, exec.cons_end) = if parallel {
        heap.grant(cells).unwrap_or_else(|| {
            let (next, _) = heap.allocation_range();
            (next, next)
        })
    } else {
        heap.allocation_range()
    };
    exec.cons_start = exec.cons_next;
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

// One spare PC buffer per native thread, shared by all its fibers.
// Return the displaced vector before switching stacks. No TLS borrow
// survives the switch, and no reader can still see the spare.
thread_local! {
    static PARK_FRAMES: std::cell::Cell<Vec<usize>> = const { std::cell::Cell::new(Vec::new()) };
}

/// Storage a finished fiber leaves on its carrier for the next one, as
/// Go's gFree list keeps dead goroutines' descriptors: each fiber would
/// otherwise allocate and grow these from empty.
struct Kit {
    inline_data: Vec<usize>,
    spare: Option<super::control::Spare>,
}

/// Kits kept per carrier thread. Fibers on one carrier run one at a time.
const KEPT_KITS: usize = 64;

thread_local! {
    static KITS: std::cell::RefCell<Vec<Kit>> = const { std::cell::RefCell::new(Vec::new()) };
}

/// A fiber runs this long before the monitor asks it to yield.
const SLICE_MICROS: u64 = 500;

impl Team {
    /// Preempt fibers that overran their slice, as Go's sysmon does, so
    /// that a running fiber need not check the clock at its polls. Runs
    /// on its own thread while any worker exists. Cost is per carrier.
    fn monitor(&self) {
        loop {
            thread::sleep(std::time::Duration::from_micros(SLICE_MICROS));
            let mut state = self.state.lock().unwrap();
            if self.workers.load(Ordering::Relaxed) == 0 {
                state.monitor = false;
                return;
            }
            let now = micros();
            let due: Vec<usize> = state
                .carriers
                .values_mut()
                .filter_map(|carrier| {
                    let (id, since) = carrier.running?;
                    // One request per slice. The fiber yields at its next poll.
                    (now.saturating_sub(since) >= SLICE_MICROS).then(|| {
                        carrier.running = Some((id, now));
                        id
                    })
                })
                .collect();
            for id in due {
                let Some(record) = state.threads.get(&id) else { continue };
                if record.exec == 0 || record.state != ThreadState::InLisp {
                    continue;
                }
                // As arm_others: the mounted fiber's execution stays valid
                // while the state lock keeps it from finishing.
                let exec = record.exec as *mut Execution;
                unsafe {
                    std::ptr::write_volatile(&raw mut (*exec).yield_now, true);
                    std::ptr::write_volatile(&raw mut (*exec).poll, Some(super::poll));
                    std::ptr::write_volatile(&raw mut (*exec).poll_requested, true);
                }
            }
        }
    }
}

#[inline(never)]
unsafe extern "C" fn schedule_busy(
    exec: &mut Execution,
    fp: usize,
    pc: usize,
    team: &Team,
) -> usize {
    // Threads run in parallel. Only fibers keep 500 µs slices, so that
    // other fibers on the same carrier make progress. Park when asked to
    // yield or sleep, and for any pending collection.
    let fiber = !exec.fiber.is_null();
    {
        // A sender may enqueue after POLL drained the last callback.
        // Serialize disarming with enqueue so that either we see the
        // pending work or the sender arms the next poll after us. A
        // fiber's slice ends when the monitor arms its poll.
        let state = team.state.lock().unwrap();
        let pending = state
            .threads
            .get(&exec.thread_id)
            .is_some_and(|r| !r.interrupts.is_empty())
            || exec.stack_request.pending();
        exec.poll = Some(super::poll);
        exec.poll_requested = pending;
    }
    if !(exec.yield_now || team.stopping()) {
        // The owner cleared its flag above. Re-arm if a collector stored
        // its request between that clear and this check.
        if team.stopping() {
            exec.poll_requested = true;
        }
        return 0;
    }
    exec.yield_now = false;
    // Walk this stack without holding up the other carriers. Publish
    // the validated PCs with the roots when the execution parks.
    let mut frames = PARK_FRAMES.take();
    frames.clear();
    let homes = unsafe {
        homes(exec, fp, pc, |pc| {
            if fiber || frames.len() < diagnostics::DEPTH {
                frames.push(pc);
            }
        })
    };
    let Ok(homes) = homes else {
        exec.pending = 5;
        return 1;
    };
    #[cfg(target_family = "wasm")]
    if tasks::can_return(team, exec) {
        homes.visit(|slots| {
            let roots = gather_roots(exec, slots);
            unsafe { tasks::leave(team, exec, fp, pc, roots, frames) };
        });
        return 1;
    }
    let mut closing = false;
    homes.visit(|slots| closing = unsafe { switch(exec, slots, frames) });
    if closing && exec.thread_id != 0 {
        exec.pending = 5;
        return 1;
    }
    0
}

/// The homes of every Lisp frame below the poll at (FP, PC), whose PCs go to
/// FRAME.
unsafe fn homes(exec: &Execution, fp: usize, pc: usize, frame: impl FnMut(usize)) -> Result<crate::walk::Homes, ()> {
    let ctx = unsafe { &*exec.context.cast::<PollContext>() };
    let registry = ctx
        .registry
        .iter()
        .copied()
        .chain(ctx.helpers.iter().flat_map(|a| a.ranges()))
        .chain(ctx.live.iter().flat_map(super::live::Live::ranges));
    let lookup = |pc| {
        crate::walk::sorted_lookup(&ctx.registry, pc)
            .or_else(|| ctx.helpers.as_deref().and_then(|a| a.lookup(pc)))
            .or_else(|| ctx.live.as_ref().and_then(|l| l.lookup(pc)))
    };
    unsafe { crate::walk::suspend(fp, pc, exec.host_fp, exec.boundary, registry, lookup, frame) }
}

// The stack queue erases the window lifetime. The worker owns its chain
// from creation, including while it waits to run for the first time.
struct Worker(Execution, Box<Chain<'static>>);
// SAFETY: enter joins all workers and drains fiber stacks before the
// window tables can move or expire. Each worker has private control
// records, packets and allocation cursors. Only immutable and atomic
// session tables are shared by the chains.
unsafe impl Send for Worker {}

impl Worker {
    fn run(mut self) {
        let exec = &mut self.0;
        let team = unsafe { &*exec.team.cast::<Team>() };
        let id = exec.thread_id;
        let fiber = !exec.fiber.is_null();
        if !fiber {
            super::flight::mount(id, 0);
        }
        super::flight::emit("start", 0, None);
        let (callable, closing, fresh) = {
            let mut state = team.state.lock().unwrap();
            // A carrier marked its fiber InLisp when resuming it. A native
            // thread starts running Lisp only between collections.
            if !fiber {
                state = team.wake.wait_while(state, |s| s.stop).unwrap();
            }
            let record = state.threads.get_mut(&id).unwrap();
            record.state = ThreadState::InLisp;
            record.exec = std::ptr::from_mut(exec).addr();
            record.pthread = native_thread();
            if !record.interrupts.is_empty() {
                exec.interrupted.store(true, Ordering::Release);
                exec.poll = Some(super::poll);
                exec.poll_requested = true;
            }
            let callable = record.start.take().unwrap();
            let carrier = record.carrier;
            // A fiber allocates in its carrier's buffers.
            let fresh = carrier.is_some_and(|owner| state.lend(owner, exec));
            (callable, state.closing, fresh)
        };
        let mut packets = Packets::default();
        exec.packets = std::ptr::from_mut(&mut packets).cast();
        exec.scratch = packets.scratch.as_mut_ptr();
        let chain = &mut *self.1;
        // Inline deoptimization stages at most HOME_LIMIT words per exit.
        let kit = if fiber { KITS.with(|k| k.borrow_mut().pop()) } else { None };
        let mut inline_data = match kit {
            Some(Kit { mut inline_data, spare }) => {
                if let Some(spare) = spare {
                    chain.reuse(spare);
                }
                inline_data.fill(0);
                inline_data
            }
            None => vec![0usize; crate::abi::HOME_LIMIT as usize],
        };
        exec.chain = std::ptr::from_mut(chain).cast();
        exec.inline_data = inline_data.as_mut_ptr();
        let mut local = crate::heap::objects::LocalObjects::default();
        if !fiber {
            exec.local_objects = std::ptr::from_mut(&mut local).cast();
        }
        if !fresh {
            let _heap = team.lock_heap();
            // The cursor fields came from the spawner: start from an empty
            // grant so a carrier's first one is FIBER_GRANT.
            exec.cons_start = exec.cons_end;
            unsafe { refill(exec) };
        }
        let mut prefix = [0; 4];
        let status = if closing {
            1
        } else {
            unsafe { super::egcl_enter(exec, callable, 0, [0; 6].as_ptr(), prefix.as_mut_ptr()) }
        };
        // A native worker cannot leave while its child stacks can still
        // return to it. Keep the primary result live over the drain.
        if exec.fiber.is_null() {
            while team.state.lock().unwrap().carriers.get(&id).is_some_and(|c| c.live != 0) {
                let n = usize::from(status == 0 && prefix[0] != 0);
                unsafe {
                    switch(exec, &mut prefix[1..1 + n], Vec::new());
                }
            }
        }
        if !fiber {
            let _heap = team.lock_heap();
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            heap.retire(exec.cons_next, exec.cons_end);
            heap.objects.adopt(&mut local);
            exec.local_objects = std::ptr::null_mut();
        }
        if fiber {
            let spare = chain.take_spare();
            KITS.with(|k| {
                let mut kits = k.borrow_mut();
                if kits.len() < KEPT_KITS {
                    kits.push(Kit { inline_data, spare });
                }
            });
        } else {
            drop(inline_data);
        }
        super::flight::emit("exit", 0, None);
        let mut state = team.state.lock().unwrap();
        if fiber {
            // The next fiber on this carrier allocates where this one stopped.
            let owner = state.threads[&id].carrier.unwrap();
            state.give_back(owner, exec);
        }
        state.cancel_wait(id);
        let record = state.threads.get_mut(&id).unwrap();
        record.exec = 0;
        record.dump = diagnostics::Slot::default();
        record.state = ThreadState::Exited;
        record.result = Some(if status != 0 {
            Err(())
        } else {
            Ok(if prefix[0] == 0 { exec.nil } else { prefix[1] })
        });
        state.wake_joiners(id);
        if state.stop {
            team.wake.notify_all();
        }
        if fiber {
            // The carrier counts the worker out once the stack is free.
            return;
        }
        drop(state);
        // Its fibers have finished: return the buffers they shared while
        // still counted as a worker. Once the count is zero, the last
        // thread allocates and collects without the heap lock. Until then
        // the carrier stays listed, so a collection indexes its objects.
        // The collector takes these locks in the same order.
        let _heap = team.lock_heap();
        let mut state = team.state.lock().unwrap();
        if let Some(mut carrier) = state.carriers.remove(&id) {
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            if let Some((next, end, _, epoch)) = carrier.buffers.cons.take()
                && epoch == EPOCH.load(Ordering::Acquire)
            {
                heap.retire(next, end);
            }
            heap.objects.adopt(&mut carrier.buffers.objects);
        }
        state.signal();
        // Pairs with BUSY, so a thread that sees no workers sees the heap
        // as they left it.
        if team.workers.fetch_sub(1, Ordering::Release) == 1 {
            // Let the survivors leave parallel mode at their next poll.
            state.arm_others(id);
        }
    }
}

lisp_entry! {
unsafe fn checkpoint(exec: *mut Execution, fp: usize, pc: usize) -> usize {
    if fp & 1 != 0 {
        // A hot entry counter, every 16K calls: request T2 code for it.
        // Freeze one that cannot be promoted while other threads may run
        // the same code; thaw restores this heat.
        if let Some(team) = unsafe { parallel(&*exec) } {
            if unsafe { team.request_entry(&mut *exec, fp - 1, pc) } {
                return 0;
            }
            let heat = std::ptr::with_exposed_provenance_mut::<u32>(fp - 1);
            let mut frozen = team.frozen.lock().unwrap();
            let value = unsafe { heat.read() };
            if value != u32::MAX {
                frozen.push((fp - 1, value));
                unsafe { heat.write(u32::MAX) };
            }
        }
        0
    } else {
        unsafe { super::poll(exec, fp, pc) }
    }
}
}

impl Team {
    /// Request T2 code for a hot entry counter from any thread, as a lone
    /// thread's checkpoint does, and queue code that is ready for the next
    /// safepoint. False once promotion is out of reach.
    unsafe fn request_entry(&self, exec: &mut Execution, counter: usize, definition: usize) -> bool {
        if unsafe { exec.context.cast::<PollContext>().as_ref() }.is_none_or(|c| c.live.is_none()) {
            return false;
        }
        if exec.pending != 0
            || unsafe { (*exec.chain.cast::<super::control::Chain>()).suspended_transfer() }
        {
            return true;
        }
        // Every thread shares the poll context. Its live state changes
        // only under the heap lock, or with the other threads stopped.
        let candidate = {
            let _heap = self.lock_heap();
            let ctx = unsafe { &mut *exec.context.cast::<PollContext>() };
            // On a busy host the initial image restore alone can take
            // longer than PROMOTION_WAIT. Keep sampling until the worker
            // can accept the entry, then give it the usual compile window.
            if ctx.live.as_ref().is_some_and(|live| live.worker.restoring()) {
                self.requests.lock().unwrap().remove(&counter);
            } else {
                let first = *self.requests.lock().unwrap().entry(counter).or_insert_with(Instant::now);
                if first.elapsed() > PROMOTION_WAIT {
                    return false;
                }
            }
            super::live::entry_candidate(ctx, counter, definition)
        };
        if let Some(candidate) = candidate {
            self.installs.lock().unwrap().push(candidate);
            self.installs_ready.store(true, Ordering::Release);
            exec.poll = Some(super::poll);
            exec.poll_requested = true;
        }
        true
    }

    /// Install queued T2 entries with every other thread stopped, so no
    /// thread walks the code registry while it grows. Called at a poll.
    /// False when another thread holds a stop; the caller parks for it.
    unsafe fn install_entries(&self, exec: &mut Execution) -> bool {
        if !self.begin_collection(exec.thread_id) {
            return false;
        }
        {
            let _heap = self.lock_heap();
            unsafe { self.install_now(exec) };
        }
        self.end_stop();
        true
    }

    /// Install queued T2 entries. Only with no other thread running Lisp.
    unsafe fn install_now(&self, exec: &mut Execution) {
        let ctx = unsafe { &mut *exec.context.cast::<PollContext>() };
        let mut installs = self.installs.lock().unwrap();
        self.installs_ready.store(false, Ordering::Release);
        for candidate in installs.drain(..) {
            super::live::install_entry(ctx, candidate);
        }
    }
}

/// Queue CALLABLE to run in thread ID at its next poll, nested below
/// whatever it is doing (a per-thread handshake). A parked thread wakes to
/// run it. Returns NIL when queued, 0 when the thread has finished.
unsafe fn interrupt(exec: &mut Execution, id: usize, callable: usize) -> usize {
    if callable & crate::abi::TAG_MASK as usize != crate::abi::CALLABLE_TAG as usize
        || !super::INTERRUPTS_SUPPORTED
    {
        exec.pending = exec.type_error;
        return exec.nil;
    }
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        // A lone execution has only itself.
        return if id == exec.thread_id {
            unsafe { super::threads::handshake(exec, &[thread_op::HANDSHAKE, callable]) }
        } else {
            0
        };
    };
    let mut state = team.state.lock().unwrap();
    let Some(record) = state.threads.get_mut(&id).filter(|r| r.result.is_none()) else {
        return 0;
    };
    if record.interrupts.try_reserve(1).is_err() {
        exec.pending = exec.storage_error;
        return exec.nil;
    }
    record.interrupts.push_back(callable);
    // Queue before the flag; the target clears the flag before draining.
    if record.exec != 0 {
        let target = record.exec as *mut Execution;
        unsafe {
            (*target).interrupted.store(true, Ordering::Release);
            std::ptr::write_volatile(&raw mut (*target).poll, Some(super::poll));
            std::ptr::write_volatile(&raw mut (*target).poll_requested, true);
        }
    }
    state.wake(id);
    exec.nil
}

// Named inlining records the original callable identity, including
// the helper arena bit. A local object number alone is not unique.
fn inline_body<'a>(ctx: &'a PollContext<'_>, definition: u32) -> Option<&'a super::Body> {
    use crate::abi::HELPER_DEFINITION_BIT;
    let index = (definition & !HELPER_DEFINITION_BIT).checked_sub(1)? as usize;
    let body = if definition & HELPER_DEFINITION_BIT != 0 {
        ctx.helpers.as_deref()?.code.bodies.get(index)?
    } else {
        ctx.bodies.get(index)?
    };
    (!body.specialized && body.callable.version >> 32 == u64::from(definition)).then_some(body)
}

fn format_frames(ctx: &PollContext<'_>, frames: &[usize], count: usize) -> String {
    let mut out = String::new();
    for (i, &pc) in frames.iter().take(count).enumerate() {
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
            let offset = pc - start;
            let sites = &b.metadata.inline_polls;
            let begin = sites.partition_point(|s| (s.pc as usize) < offset);
            let end = sites.partition_point(|s| s.pc as usize <= offset);
            let chain = &sites[begin..end];
            // Keep physical numbering stable for the binding snapshot.
            // The debugger assigns consecutive display indices after parsing.
            for (depth, site) in chain.iter().enumerate().skip(1).rev() {
                if let Some(child) = inline_body(ctx, site.definition) {
                    let name = child.name.as_deref().unwrap_or("<lambda>");
                    let _ = writeln!(
                        out,
                        "  {i}.{depth}: {name} [definition {}] [T2] [inline op {} body {}]",
                        child.metadata.definition, site.operation, site.definition
                    );
                }
            }
            let name = b.name.as_deref().unwrap_or("<lambda>");
            let tier = if b.specialized || b.precompiled_t2 {
                2
            } else {
                1
            };
            let _ = write!(
                out,
                "  {i}: {name} [definition {} +{offset}] [T{tier}]",
                b.metadata.definition
            );
            if let Some(root) = chain.first() {
                let mut definition = (b.callable.version >> 32) as u32;
                if definition & crate::abi::HELPER_DEFINITION_BIT != 0
                    && let Some(owner) = b.version.baseline
                {
                    definition = crate::abi::HELPER_DEFINITION_BIT | (owner as u32 + 1);
                }
                let _ = write!(out, " [op {} body {definition}]", root.operation);
            }
            out.push('\n');
        }
    }
    out
}

/// Inside an interrupt, record the code it interrupted: the PCs of the
/// suspended Lisp frames, innermost first, for PRINT-THREAD-BACKTRACE.
/// Return the count, or a Lisp vector of frame-local bindings when the
/// terminal debugger requests them. The latter runs under the heap lock.
unsafe fn record_suspended_frames(exec: &mut Execution, debug_count: Option<usize>) -> usize {
    let Some(boundary) = (unsafe { exec.boundary.as_ref() }) else {
        exec.pending = exec.type_error;
        return exec.nil;
    };
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        return exec.nil;
    };
    let ctx = unsafe { &*exec.context.cast::<PollContext>() };
    let registry = ctx
        .registry
        .iter()
        .copied()
        .chain(ctx.helpers.iter().flat_map(|a| a.ranges()))
        .chain(ctx.live.iter().flat_map(super::live::Live::ranges));
    let lookup = |pc| {
        crate::walk::sorted_lookup(&ctx.registry, pc)
            .or_else(|| ctx.helpers.as_deref().and_then(|a| a.lookup(pc)))
            .or_else(|| ctx.live.as_ref().and_then(|l| l.lookup(pc)))
    };
    let mut frames = Vec::new();
    let mut owners = BTreeMap::new();
    // The suspended segments are below this boundary and stay put while
    // this thread runs the interrupt.
    let walked = unsafe {
        crate::walk::frames(
            boundary,
            registry,
            lookup,
            |fp, pc| {
                if debug_count.is_some() {
                    owners.insert(fp, frames.len());
                }
                frames.push(pc);
            },
            |_| {},
        )
    };
    if walked.is_err() {
        return exec.nil;
    }
    if let Some(count) = debug_count {
        // Keep the text and values together. A concurrent request can
        // replace the public backtrace cache as soon as we resume.
        let text = format_frames(ctx, &frames, count);
        // SAFETY: the current execution owns its control chain and holds
        // the heap lock. Neither allocation polls or reenters Lisp.
        let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        let result = heap.string(&text).and_then(|header| {
            let mut words = vec![header];
            chain.debug_bindings(&owners, exec.nil, &mut words);
            heap.objects.vector(words.into_iter())
        });
        return super::allocation_result(exec, result, heap.objects.due());
    }
    let count = frames.len();
    let mut state = team.state.lock().unwrap();
    if let Some(record) = state.threads.get_mut(&exec.thread_id) {
        record.frames = frames;
    }
    count << 1
}

fn native_thread() -> usize {
    #[cfg(unix)]
    // SAFETY: pthread_self has no preconditions.
    return unsafe { libc::pthread_self() } as usize;
    #[cfg(not(unix))]
    0
}

/// Ask every running native thread but this one (or only those in
/// SELECTED, when it is not empty) for a profiler sample at its next poll,
/// as INTERRUPT-THREAD arms an interrupt. TICK marks the request.
/// SIGNAL, when given, is sent to each thread newly asked, so that it can
/// note the PC it was running. Threads parked, running a deferred native
/// job, or carried as fibers are not sampled. Returns how many threads
/// were asked, including those still to answer an earlier request.
pub(super) unsafe fn request_samples(
    exec: &Execution,
    tick: usize,
    selected: &[usize],
    signal: Option<i32>,
) -> usize {
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        return 0;
    };
    let state = team.state.lock().unwrap();
    let mut asked = 0;
    for (&id, record) in &state.threads {
        if id == exec.thread_id
            || record.exec == 0
            || record.carrier.is_some()
            || record.state != ThreadState::InLisp
            || !(selected.is_empty() || selected.contains(&id))
        {
            continue;
        }
        let target = record.exec as *mut Execution;
        // A thread that has not answered keeps its earlier request; arm
        // its poll again in case a scheduler cleared it meanwhile.
        let fresh = unsafe { &(*target).stack_request }.sample(tick);
        #[cfg(unix)]
        if let (true, Some(signal), true) = (fresh, signal, record.pthread != 0) {
            // SAFETY: the record's thread runs Lisp and cannot exit
            // while this holds the state mutex.
            unsafe { libc::pthread_kill(record.pthread as libc::pthread_t, signal) };
        }
        #[cfg(not(unix))]
        let _ = (fresh, signal);
        unsafe {
            std::ptr::write_volatile(&raw mut (*target).poll, Some(super::poll));
            std::ptr::write_volatile(&raw mut (*target).poll_requested, true);
        }
        asked += 1;
    }
    asked
}

/// The next function another thread queued for this one, if any.
pub(super) fn next_interrupt(exec: &Execution) -> Option<usize> {
    let team = unsafe { exec.team.cast::<Team>().as_ref() }?;
    let mut state = team.state.lock().unwrap();
    let callback = state.threads.get_mut(&exec.thread_id)?.interrupts.pop_front()?;
    // A callback may itself wait or leave the interrupted operation
    // before its first park. Never leave a stale mutex registration.
    state.cancel_wait(exec.thread_id);
    Some(callback)
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    if matches!(args, [thread_op::HANDSHAKE, _]) {
        return unsafe { super::threads::handshake(exec, args) };
    }
    if let &[thread_op::INTERRUPT, id, callable] = args {
        return unsafe { interrupt(exec, id, callable) };
    }
    if let &[thread_op::ARITY_SIGNALLER, callable] = args {
        return super::threads::set_arity_signaller(exec, callable);
    }
    if let &[thread_op::CALLBACK_DISPATCHER, callable] = args {
        return super::threads::set_callback_dispatcher(exec, callable);
    }
    if args == [thread_op::RECORD_FRAMES] {
        return unsafe { record_suspended_frames(exec, None) };
    }
    // Stack capture works without a team and refuses with one running.
    if args == [thread_op::FRAME_MARK] {
        return unsafe { super::continuation::mark(exec) };
    }
    if let &[thread_op::FRAME_MARK, _] = args {
        return unsafe { super::continuation::packet_depth(exec) };
    }
    if let &[thread_op::CAPTURE_FRAMES, limit, below] = args {
        return unsafe { super::continuation::capture(exec, limit, below) };
    }
    if let &[thread_op::REINSTATE_FRAMES, segments, limit, value] = args {
        return unsafe { super::continuation::reinstate(exec, segments, limit, value) };
    }
    // A nested Lisp entry already has a suspended segment. Polls
    // inside it defer further interrupts until this entry returns.
    if let &[thread_op::NESTED, key] = args {
        return if key == exec.thread_id && !exec.boundary.is_null() {
            0
        } else {
            exec.nil
        };
    }
    if let &[thread_op::BINDINGS, count] = args {
        return unsafe { record_suspended_frames(exec, Some(count >> 1)) };
    }
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        // An execution without a team, such as a synchronous worker,
        // has no other threads. Locking code asks; answer it.
        if args == [thread_op::BUSY] {
            return exec.nil;
        }
        // A lone execution's mutex owner token.
        if args == [thread_op::MUTEX_TOKEN] {
            return mutex_token(exec);
        }
        // A synchronous worker runs for its parked caller, as that thread:
        // CURRENT-THREAD answers the caller's ID and handle, it alone is
        // alive, and it has no other threads to list.
        let ctx = unsafe { exec.context.cast::<PollContext>().as_mut() };
        if let Some(slot) = ctx.and_then(|ctx| Some(&mut ctx.external[ctx.thread_handle?])) {
            match *args {
                [thread_op::CURRENT] => return exec.thread_id,
                [thread_op::STATUS, id] if id == exec.thread_id => return 0,
                [thread_op::NEXT, _] => return exec.nil,
                [thread_op::HANDLE, id] | [thread_op::HANDLE, id, _] if id == exec.thread_id => {
                    if *slot == exec.nil
                        && let Some(&handle) = args.get(2)
                    {
                        *slot = handle;
                    }
                    return *slot;
                }
                _ => {}
            }
        }
        exec.pending = 3;
        return exec.nil;
    };
    if matches!(args, [thread_op::RETENTION, _, _] | [thread_op::RETENTION, _, _, _]) {
        return diagnostics::retention(team, exec, args);
    }
    if let &[thread_op::MEMORY, histogram] = args {
        return diagnostics::memory(team, exec, histogram != exec.nil);
    }
    if args == [thread_op::CANCEL_DUMP] {
        diagnostics::cancel(team, exec.thread_id);
        return exec.nil;
    }
    if matches!(args, [thread_op::START_DUMP] | [thread_op::READ_DUMP] | [thread_op::READ_JSON, _, _]) {
        return diagnostics::operation(team, exec, args);
    }
    // A mutex owner token: this execution's ID, a fixnum unique among
    // running threads and fibers. Lisp mutexes compare-and-swap it into
    // their lock word, so it must not take the state mutex.
    if args == [thread_op::MUTEX_TOKEN] {
        return mutex_token(exec);
    }
    if args == [thread_op::YIELD] {
        if team.busy() {
            exec.yield_now = true;
            super::request_poll(exec);
        } else {
            thread::yield_now();
        }
        return exec.nil;
    }
    if args == [thread_op::MICROS] {
        return (micros() as usize) << 1;
    }
    // Waiters read the event count before every attempt.
    if args == [thread_op::EVENTS] {
        return ((EVENTS.load(Ordering::Acquire) & ((1 << 60) - 1)) as usize) << 1;
    }
    // Synchronized tables and the package lock ask this on every access.
    // Answer from the atomic worker count without the state mutex.
    if args == [thread_op::BUSY] {
        return if team.busy() { 0 } else { exec.nil };
    }
    let mut state = team.state.lock().unwrap();
    state.threads.entry(0).or_insert_with(|| Record {
        name: exec.nil,
        ..Record::default()
    });
    match args {
        [thread_op::CURRENT] => state.threads[&exec.thread_id]
            .carrier
            .unwrap_or(exec.thread_id),
        [thread_op::CURRENT_FIBER] => {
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
        // A thread sleeping while others run parks there too, as HotSpot's
        // sleeping threads are blocked: safe for a collection and holding
        // no lock. SLEEP loops, since an interrupt can wake it early.
        &[thread_op::SLEEP, delay] if delay & 1 == 0 => {
            let busy = team.busy();
            let record = state.threads.get_mut(&exec.thread_id).unwrap();
            if record.carrier.is_some() {
                if !record.cancelled {
                    record.wake_at = micros().saturating_add((delay >> 1) as u64);
                }
            } else if busy {
                record.wake_at = micros().saturating_add((delay >> 1) as u64);
            } else {
                drop(state);
                let start = super::flight::active().then(Instant::now);
                super::precise::sleep(std::time::Duration::from_micros((delay >> 1) as u64));
                super::flight::emit("sleep", 0,start);
                #[cfg(target_family = "wasm")]
                unsafe {
                    super::wasm::tick(exec, 0)
                };
                return exec.nil;
            }
            exec.yield_now = true;
            exec.poll_requested = true;
            exec.poll = Some(super::poll);
            exec.nil
        }
        &[thread_op::CANCEL_FIBER, id] => {
            if let Some(record) = state.threads.get_mut(&id).filter(|r| r.carrier.is_some()) {
                record.cancelled = true;
                state.wake(id);
            }
            exec.nil
        }
        &[thread_op::SUSPENDED, id] => {
            // A sleep request precedes its poll. Expose :SUSPENDED
            // only once that poll has also published the saved frames.
            if state.threads.get(&id).is_some_and(|r| {
                r.state == ThreadState::Parked && r.wake_at != 0
            }) {
                0
            } else {
                exec.nil
            }
        }
        // A handle is an opaque GC object. Internal numeric IDs can be
        // reused after a restore; equality of the handle itself cannot.
        [thread_op::HANDLE, id] | [thread_op::HANDLE, id, _] => {
            let Some(r) = state.threads.get_mut(id).filter(|r| r.carrier.is_none()) else {
                return exec.nil;
            };
            if r.handle.is_none() {
                r.handle = args.get(2).copied();
            }
            r.handle.unwrap_or(exec.nil)
        }
        [thread_op::BUSY] => {
            if team.busy() {
                0
            } else {
                exec.nil
            }
        }
        &[thread_op::REGISTER_FIBER, descriptor] => {
            state.serial += 1;
            let serial = state.serial;
            state.fibers.insert(descriptor, serial);
            descriptor
        }
        [thread_op::FIBERS] => {
            let objects = &mut unsafe { &mut *exec.heap.cast::<ConsSpace>() }.objects;
            let mut descriptors: Vec<_> = state.fibers.iter().collect();
            descriptors.sort_unstable_by_key(|&(_, order)| *order);
            super::allocation_result(
                exec,
                objects.vector(descriptors.into_iter().map(|(&fiber, _)| fiber)),
                objects.due(),
            )
        }
        &[thread_op::BACKTRACE, id, count] => {
            let Some(record) = state.threads.get(&id) else {
                return exec.nil;
            };
            // A fiber's frames are those it parked with; a thread's, those
            // it recorded for PRINT-THREAD-BACKTRACE.
            if record.result.is_some() || (record.carrier.is_none() && record.frames.is_empty()) {
                return exec.nil;
            }
            let ctx = unsafe { &*exec.context.cast::<PollContext>() };
            let out = format_frames(ctx, &record.frames, count >> 1);
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            super::allocation_result(exec, heap.string(&out), heap.objects.due())
        }
        [thread_op::IDLE] => {
            if state.carriers.get(&exec.thread_id).is_some_and(|c| c.live != 0) {
                exec.nil
            } else {
                0
            }
        }
        [thread_op::PARALLELISM] => thread::available_parallelism().map_or(1, usize::from) << 1,
        &[thread_op::SPAWN, callable, name]
        | &[thread_op::SPAWN_FIBER, callable, name, _]
        | &[thread_op::SPAWN_FIBER, callable, name, _, _]
        | &[thread_op::SPAWN_FIBER, callable, name, _, _, _]
            if !state.closing =>
        {
            let fiber = args[0] == thread_op::SPAWN_FIBER;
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
            if !team.busy() {
                unsafe { enter_parallel(exec) };
            }
            state.last += 2;
            let id = state.last;
            // SAFETY: the spawner still owns its chain here. child copies
            // references only to the window tables, valid until enter has
            // joined every worker. A nested spawner may exit immediately.
            let chain = unsafe { &*exec.chain.cast::<Chain<'static>>() }.child();
            let worker = Worker(Execution {
                chain: std::ptr::null_mut(),
                local_objects: std::ptr::null_mut(),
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
                // A new stack has no suspended segments.
                boundary: std::ptr::null(),
                interrupted: AtomicBool::new(false),
                stack_request: Default::default(),
                foreign_errno: 0,
                ..*exec
            }, Box::new(chain));
            #[cfg_attr(not(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos")), allow(unused_mut))]
            let mut record = Record {
                stack_bytes: if fiber { args[3] >> 1 } else { WORKER_STACK },
                dump: diagnostics::Slot::new(exec, if fiber {
                    args.get(5).copied().unwrap_or(exec.nil)
                } else { name }),
                carrier: fiber.then_some(carrier),
                name,
                start: Some(callable),
                ..Record::default()
            };
            #[cfg(target_family = "wasm")]
            {
                let size = if fiber { args[3] >> 1 } else { WORKER_STACK };
                if fiber && args[3] & 1 != 0 {
                    return exec.nil;
                }
                let Some(task) = tasks::Task::new(worker, size) else {
                    return exec.nil;
                };
                record.stack = Some(task);
                state.carriers.entry(0).or_default().ready.push_back(id);
                if fiber {
                    state.carriers.entry(carrier).or_default().live += 1;
                    state.owners.insert(id, carrier);
                }
            }
            #[cfg(not(target_family = "wasm"))]
            if fiber {
                #[cfg(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos"))]
                {
                    if args[3] & 1 != 0 {
                        return exec.nil;
                    }
                    let Some(stack) = stack::Stack::new(worker, args[3] >> 1) else {
                        return exec.nil;
                    };
                    record.stack = Some(stack);
                    let owner = state.carriers.entry(carrier).or_default();
                    owner.live += 1;
                    owner.ready.push_back(id);
                    owner.notify();
                }
                #[cfg(not(any(target_arch = "x86_64", all(target_os = "linux", target_env = "gnu"), target_os = "macos")))]
                return exec.nil;
            } else {
                // The adapter that installed this pointer waits for the scope
                // before destroying the execution and all borrowed window data.
                let scope = unsafe { &*exec.scope.cast::<Scope<'_, '_>>() };
                if thread::Builder::new()
                    .stack_size(WORKER_STACK)
                    .spawn_scoped(scope, move || worker.run())
                    .is_err()
                {
                    return exec.nil;
                }
            }
            // Fibers rely on the monitor to end their slices. It leaves
            // once no worker remains, so the scope can finish.
            #[cfg(not(target_family = "wasm"))]
            if fiber && !state.monitor {
                let scope = unsafe { &*exec.scope.cast::<Scope<'_, '_>>() };
                let team = std::ptr::from_ref(team).addr();
                state.monitor = thread::Builder::new()
                    .name("egcl-fiber-monitor".into())
                    .spawn_scoped(scope, move || unsafe { &*std::ptr::with_exposed_provenance::<Team>(team) }.monitor())
                    .is_ok();
            }
            state.threads.insert(id, record);
            team.workers.fetch_add(1, Ordering::Relaxed);
            exec.poll_requested = true;
            exec.poll = Some(super::poll);
            id
        }
        &[thread_op::STATUS, id] => match state.threads.get(&id).map(|r| r.result) {
            None => exec.nil,
            Some(None) => 0,
            Some(Some(Ok(_))) => 2,
            Some(Some(Err(()))) => 4,
        },
        &[thread_op::NAME, id] => state.threads.get(&id).map_or(exec.nil, |r| r.name),
        &[thread_op::NEXT, after] => state
            .threads
            .range(after.saturating_add(1)..)
            .find(|(_, r)| r.carrier.is_none() && r.result.is_none())
            .map_or(exec.nil, |(&id, _)| id),
        &[thread_op::TAKE_RESULT, id] if state.threads.get(&id).is_some_and(|r| r.result.is_some()) => {
            let record = state.threads.remove(&id).unwrap();
            if record.carrier.is_some() {
                state.fibers.remove(&record.name);
            }
            record.result.unwrap().unwrap_or(exec.nil)
        }
        // Park until another thread releases, notifies or exits, unless
        // that already happened after the caller read `seen`. Recheck
        // Lisp timeouts at least every 50 ms.
        &[thread_op::WAIT, seen] | &[thread_op::WAIT, seen, _, _, _] => {
            if !team.busy() {
                thread::yield_now();
            } else if (seen >> 1) as u64 == EVENTS.load(Ordering::Acquire) & ((1 << 60) - 1) {
                state.event_waiters.insert(exec.thread_id);
                let record = state.threads.get_mut(&exec.thread_id).unwrap();
                if let &[_, _, target, timeout, since] = args {
                    record.wait = Some(diagnostics::Wait {
                        since: (since >> 1) as u64,
                        timed: timeout != exec.nil,
                        join: (target != exec.nil).then_some(target),
                    });
                }
                record.wake_at = micros() + 50_000;
                exec.yield_now = true;
                super::request_poll(exec);
            }
            exec.nil
        }
        // Park until execution `id` exits. Registration and the exit
        // check share the state lock, so the exit cannot be missed. With
        // a Lisp timeout, recheck it at least every 50 ms.
        &[thread_op::JOIN, id, timeout] => {
            if !team.busy() {
                thread::yield_now();
            } else if state.threads.get(&id).is_some_and(|r| r.result.is_none()) {
                state.join_waiters.entry(id).or_default().push(exec.thread_id);
                let record = state.threads.get_mut(&exec.thread_id).unwrap();
                record.joining = Some(id);
                record.wake_at = if timeout == exec.nil { u64::MAX } else { micros() + 50_000 };
                exec.yield_now = true;
                super::request_poll(exec);
            }
            exec.nil
        }
        // The waiter already incremented the cons's waiter count. Recheck
        // the owner under the same lock used by release, so even a release
        // between the failed CAS and registration cannot be missed.
        &[thread_op::WAIT, word, timeout] | &[thread_op::WAIT, word, timeout, _] => {
            if team.busy()
                && let Some(owner) = unsafe { team.published.view() }.compare_exchange(word, false, exec.nil, exec.nil)
                && owner != exec.nil
            {
                let state = &mut *state;
                let queue = state.mutex_waiters.entry(word).or_insert_with(|| {
                    state.queue_serial += 1;
                    MutexQueue { serial: state.queue_serial, ..Default::default() }
                });
                queue.owner = (owner >> 32 == mutex_token(exec) >> 32)
                    .then_some(owner & 0xffff_ffff);
                queue.ids.push_back(exec.thread_id);
                let record = state.threads.get_mut(&exec.thread_id).unwrap();
                record.mutex = Some(word);
                record.wait = Some(diagnostics::Wait {
                    since: args.get(3).map_or_else(micros, |s| (s >> 1) as u64),
                    timed: timeout != exec.nil,
                    join: None,
                });
                record.wake_at = if timeout == exec.nil { u64::MAX } else { micros() + 50_000 };
                exec.yield_now = true;
                super::request_poll(exec);
            }
            exec.nil
        }
        &[thread_op::WAKE_LOCK, word] => {
            state.release(word);
            exec.nil
        }
        // Scheduler-group shutdown is sticky: it can race the carrier
        // between its Lisp stop check and the following park.
        &[thread_op::STOP_CARRIER, id] => {
            if state.threads.get(&id).is_some_and(|r| r.result.is_none()) {
                state.carriers.entry(id).or_default().stopping = true;
                state.wake(id);
            }
            exec.nil
        }
        // Queue this thread as a condition waiter. The caller releases
        // its mutex itself, then polls operation 22.
        &[thread_op::ENQUEUE_WAITER, cv] => {
            state.waiters.push((cv, exec.thread_id));
            state.signal();
            exec.nil
        }
        // A scheduler carrier can block indefinitely between submissions.
        // Only an idle hook needs periodic callbacks with no live fibers.
        &[thread_op::YIELD, hook] => {
            let carrier = state.carriers.entry(exec.thread_id).or_default();
            carrier.idle_hook = hook != exec.nil;
            let deadline = if carrier.stopping {
                0
            } else if carrier.idle_hook && carrier.live == 0 {
                micros() + 1000
            } else {
                u64::MAX
            };
            state.threads.get_mut(&exec.thread_id).unwrap().wake_at = deadline;
            exec.yield_now = true;
            super::request_poll(exec);
            exec.nil
        }
        // Slots 8..12 are tagged fixnums. Only held locks and registered
        // waiters need native state. Trace their keys instead of hashing
        // moving addresses or serializing pointers into Lisp structures.
        &[thread_op::TRY_LOCK, key, recursive] => {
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
        &[thread_op::UNLOCK, key] => {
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
                state.signal();
            }
            0
        }
        &[thread_op::WAIT_CONDITION, cv, key] => {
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
            state.signal();
            state.locks.swap_remove(i).depth << 1
        }
        &[thread_op::WAIT_STATUS, cancel] => {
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
        &[thread_op::NOTIFY, cv, count] => {
            let mut woke = 0;
            state.waiters.retain(|&(key, _)| {
                if key == cv && (count == exec.nil || woke < count) {
                    woke += 2;
                    false
                } else {
                    true
                }
            });
            if woke != 0 {
                state.signal();
            }
            woke
        }
        _ => {
            exec.pending = exec.type_error;
            exec.nil
        }
    }
}

// Generated code reaches Rust helpers through the execution's function
// table. While workers exist, every execution calls these wrappers,
// which hold the heap lock for the duration of one helper call. Helpers
// never re-enter Lisp or wait for a collection, so the lock is not
// reentrant and is never held at a poll.
macro_rules! locked {
    ($($name:ident = $target:path : ($($arg:ident : $ty:ty),*) -> $ret:ty;)*) => {
        $(
            lisp_entry! {
            unsafe fn $name(exec: *mut Execution, $($arg: $ty),*) -> $ret {
                let team = unsafe { &*(*exec).team.cast::<Team>() };
                let _heap = team.lock_heap_named(super::lockstat::Site::Named(stringify!($name)));
                unsafe { $target(exec, $($arg),*) }
            }
            }
        )*
    };
}

locked! {
    locked_format = super::text::text_op: (a: usize, b: *const usize, c: usize) -> usize;
}

lisp_entry! {
/// INSTALL-CODE's bounded string leaves (4 copy, 5 compare, 6 hash
/// characters) touch only the payloads of their live arguments: no
/// allocation, no object index, no barrier (characters are immediates).
/// Installing code and the octet copy, which reads the index, stay locked.
unsafe fn locked_install(exec: *mut Execution, mode: u32, args: *const usize, len: usize) -> usize {
    if matches!(mode, 4..=6 | 9) {
        return unsafe { super::helpers::install(exec, mode, args, len) };
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Access(1000 + mode, 0));
    unsafe { super::helpers::install(exec, mode, args, len) }
}
}

lisp_entry! {
/// Reads use local bindings or a symbol's value word. Pinned writes
/// update local bindings or atomic globals. Heap writes still need the
/// lock for object tables and the generational barrier.
unsafe fn locked_symbol_cell(exec: *mut Execution, mode: u32, args: *const usize, len: usize) -> usize {
    let pinned_write = matches!(mode, 1 | 2)
        && len > 0
        && unsafe { (&*(*exec).chain.cast::<Chain>()).pinned(*args) };
    if matches!(mode, 0 | 8) || pinned_write {
        return unsafe { super::control::symbol_cell(exec, mode, args, len) };
    }
    // READ-FUNCTION (9, or 13 after a missed inline probe) of an image
    // symbol's ordinary function, from its static slot.
    let ordinary_read = match mode {
        9 => len == 2 && unsafe { *args.add(1) } == unsafe { (*exec).nil },
        13 => len == 1,
        _ => false,
    };
    if ordinary_read
        && let Some(value) = unsafe { Chain::read_function_unlocked(&*exec, *args) }
    {
        return value;
    }
    // RPLACA and RPLACD of a nursery cons need no barrier.
    if matches!(mode, 6 | 7)
        && len == 2
        && unsafe { cons_view(&*exec) }.store_in_nursery(unsafe { *args }, mode == 7, unsafe { *args.add(1) })
    {
        return unsafe { *args.add(1) };
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Symbol(mode));
    unsafe { super::control::symbol_cell(exec, mode, args, len) }
}
}

lisp_entry! {
/// Identity hashes (mode 0) take their own reader-writer lock and EQL
/// (mode 1) is pure, so neither needs the heap lock. A wrong argument
/// count (mode 4) signals in nested Lisp, which must not hold it. Integer
/// operations allocate and stay locked.
unsafe fn locked_key(exec: *mut Execution, mode: u32, args: *const usize, len: usize) -> usize {
    if matches!(mode, 0 | 1 | 4 | 5) {
        return unsafe { super::key_operation(exec, mode, args, len) };
    }
    // Fixnum division is pure: only its result pair needs a buffer.
    // Refill a low buffer first, or every later division takes the lock.
    if mode == 2
        && let Some(local) = unsafe { (*exec).local_objects.cast::<LocalObjects>().as_mut() }
    {
        unsafe { refill_if_low(exec, local) };
        if let Some(value) = unsafe { super::local_divide(exec, local, std::slice::from_raw_parts(args, len)) } {
            return value;
        }
    }
    // Other integer kernels (2) and a bignum's printed digits (3) read
    // their operands raw; their results fit this thread's buffer.
    if matches!(mode, 2 | 3)
        && let Some(local) = unsafe { (*exec).local_objects.cast::<LocalObjects>().as_mut() }
    {
        unsafe { refill_if_low(exec, local) };
        let words = unsafe { std::slice::from_raw_parts(args, len) };
        let operation = match (mode, words) {
            (2, &[op, x, ref rest @ ..]) => Some((op, x, rest)),
            (3, &[x, ref radix @ ..]) => Some((20, x, radix)),
            _ => None,
        };
        if let Some((op, x, rest)) = operation
            && let Some(value) = unsafe { super::local_integer(&mut *exec, local, op, x, rest) }
        {
            return value;
        }
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Named("locked_key"));
    unsafe { super::key_operation(exec, mode, args, len) }
}
}

lisp_entry! {
/// Boxing a double or making a closure needs no index or lock: the
/// object goes on this thread's private list or pages. Other instances
/// allocate into the shared tables.
unsafe fn locked_instance(exec: *mut Execution, layout: u32, args: *const usize, len: usize) -> usize {
    let local = unsafe { (*exec).local_objects.cast::<LocalObjects>() };
    if !local.is_null() {
        if matches!(layout, crate::abi::DOUBLE_LAYOUT | crate::abi::CALLABLE_LAYOUT) {
            unsafe { refill_if_low(exec, &mut *local) };
            return unsafe { super::instance(exec, layout, args, len) };
        }
        // Ordinary instances bump this thread's buffer, as HotSpot's TLABs do.
        if let Some(value) = unsafe { super::local_instance(exec, &mut *local, layout, args, len) } {
            return value;
        }
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap();
    let objects = unsafe { &mut (*(*exec).heap.cast::<ConsSpace>()).objects };
    if let Some(local) = unsafe { local.as_mut() } {
        unsafe { refill_buffer(exec, objects, local) };
    }
    let value = unsafe { super::instance(exec, layout, args, len) };
    if let Some(local) = unsafe { local.as_mut() } {
        local.learn(objects, layout);
    }
    value
}
}

lisp_entry! {
/// A store into a nursery cons, or one into an instance slot or vector
/// element that needs no barrier (a young owner, or an immediate value),
/// takes no heap lock. Strings and other stores take the locked path.
unsafe fn locked_store_slot(exec: *mut Execution, index: u32, args: *const usize, len: usize) -> usize {
    let nil = unsafe { (*exec).nil };
    let stored = match *unsafe { std::slice::from_raw_parts(args, len) } {
        [cell, value] if index == 0 && cell & crate::abi::TAG_MASK as usize == crate::abi::LIST_TAG as usize => {
            unsafe { cons_view(&*exec) }.store_in_nursery(cell, false, value)
        }
        [object, value] if object & crate::abi::TAG_MASK as usize == crate::abi::INSTANCE_TAG as usize => {
            let team = unsafe { &*(*exec).team.cast::<Team>() };
            unsafe { team.published.exchange_slot(object, index as usize, None, value, nil) }.is_some()
        }
        [vector, subscript, value]
            if index == 0
                && subscript & 1 == 0
                && vector & crate::abi::TAG_MASK as usize == crate::abi::HEAP_TAG as usize =>
        {
            let team = unsafe { &*(*exec).team.cast::<Team>() };
            unsafe { team.published.exchange_slot(vector, subscript >> 1, None, value, nil) }.is_some()
        }
        _ => false,
    };
    if stored {
        return 1;
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Named("locked_store_slot"));
    unsafe { super::store_slot(exec, index, args, len) }
}
}

/// Paths that allocate without the heap lock box privately once the
/// buffer is dry. Refill it first, briefly under the lock, when it is low.
unsafe fn refill_if_low(exec: *mut Execution, local: &mut LocalObjects) {
    if local.needs_refill() {
        let team = unsafe { &*(*exec).team.cast::<Team>() };
        let _heap = team.lock_heap();
        unsafe { refill_buffer(exec, &mut (*(*exec).heap.cast::<ConsSpace>()).objects, local) };
    }
}

/// Refill a thread's buffer under the heap lock. If eden cannot grant
/// one, arm the next poll so this thread stops the world to collect.
unsafe fn refill_buffer(exec: *mut Execution, objects: &mut crate::heap::objects::Objects, local: &mut LocalObjects) {
    objects.refill(local);
    if local.due() {
        unsafe { super::request_poll(&mut *exec) };
    }
}

lisp_entry! {
unsafe fn locked_packed(exec: *mut Execution, v: usize, index: usize, value: usize) -> usize {
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap();
    unsafe { super::packed::access(exec, v, index, value) }
}
}

lisp_entry! {
/// Simple vectors and strings bump this thread's buffer without the heap
/// lock. The locked path refills the buffer.
unsafe fn locked_vector(exec: *mut Execution, mode: u32, args: *const usize, len: usize) -> usize {
    let local = unsafe { (*exec).local_objects.cast::<LocalObjects>() };
    if let Some(local) = unsafe { local.as_mut() }
        && let Some(value) = unsafe { super::local_vector(exec, local, mode, args, len) }
    {
        return value;
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap();
    if let Some(local) = unsafe { local.as_mut() } {
        unsafe { refill_buffer(exec, &mut (*(*exec).heap.cast::<ConsSpace>()).objects, local) };
    }
    unsafe { super::allocate_vector(exec, mode, args, len) }
}
}

lisp_entry! {
/// Exact operations on fixnums that cannot allocate need no heap lock.
/// Floating-point arithmetic with a float operand and no exact rational
/// one reads its operands raw. A double result is boxed in this thread's
/// private list and a single-float result is immediate, so it needs no
/// heap lock. Everything else may allocate bignums or touch the shared
/// ratio arena and stays locked.
unsafe fn locked_arithmetic(exec: *mut Execution, l: usize, r: usize, operation: usize) -> usize {
    let double = |v: usize| unsafe { crate::data::double_bits(v) }.is_some();
    let single = |v: usize| v & crate::abi::TAG_MASK as usize == crate::abi::SINGLE_TAG as usize;
    let float_or_fixnum = |v: usize| v & 1 == 0 || single(v) || double(v);
    // Exact operations on fixnums that cannot allocate: NUMERATOR (3),
    // DENOMINATOR (4), comparison (6) and an exact division (2) by
    // anything but -1, whose quotient may need a bignum.
    let fixnum = |v: usize| crate::data::fixnum_value(v).map(|n| n as isize);
    let pure = match (operation, fixnum(l), fixnum(r)) {
        (3 | 4, Some(_), _) | (6, Some(_), Some(_)) => true,
        (2, Some(a), Some(b)) => b != 0 && b != -1 && a % b == 0,
        _ => false,
    };
    // SAFETY: each running worker owns its execution and allocation
    // buffer. Adoption waits for it to stop. Pass only that buffer to
    // arithmetic, even for a result expected to be immediate.
    if let Some(local) = unsafe { (*exec).local_objects.cast::<LocalObjects>().as_mut() } {
        if !pure {
            unsafe { refill_if_low(exec, local) };
        }
        let ctx = unsafe { &mut *exec };
        if pure || (matches!(operation, 0..=2 | 5 | 6)
            && (double(l) || double(r) || single(l) || single(r))
            && float_or_fixnum(l)
            && float_or_fixnum(r))
        {
            let out = super::ArithmeticStorage::Worker(local);
            if let Some(value) = unsafe { super::try_arithmetic(ctx, out, l, r, operation) } {
                return value;
            }
        } else if let Some(value) = unsafe { super::local_exact(ctx, local, l, r, operation) } {
            return value;
        }
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Named("locked_arithmetic"));
    unsafe { super::arithmetic(exec, l, r, operation) }
}
}

lisp_entry! {
/// Dynamic bindings, catch and unwind records live in the thread's own
/// chain, and global values are atomic words, so control operations
/// need no lock. Only vector PROGV packets use the shared object table.
/// Short lists use fixed cons bounds and immutable symbol headers.
unsafe fn locked_control(
    exec: *mut Execution,
    owner: usize,
    op: u32,
    landing: usize,
    key: usize,
) -> usize {
    let vector = op == crate::abi::CTRL_PROGV
        || (op == crate::abi::CTRL_PROGV_LISTS
            && key & crate::abi::TAG_MASK as usize != crate::abi::LIST_TAG as usize);
    if !vector {
        return unsafe { super::control::control(exec, owner, op, landing, key) };
    }
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let _heap = team.lock_heap_named(super::lockstat::Site::Named("locked_control"));
    unsafe { super::control::control(exec, owner, op, landing, key) }
}
}

lisp_entry! {
/// Environment access under the heap lock, except thread operations that
/// only touch team state, and a compare-and-swap on a cons. Its card mark
/// is atomic, old space grows only while the world is stopped, and SATB
/// logging is off while threads run in parallel,
/// so it needs no lock. A vector or slot exchange needs none when it needs
/// no barrier; others update the object table's dirty set and stay locked.
unsafe fn locked_access(exec: *mut Execution, mode: u32, args: *const usize, len: usize) -> usize {
    let team = unsafe { &*(*exec).team.cast::<Team>() };
    let first = (len > 0).then(|| unsafe { *args });
    if mode == abi::ENV_ATOMIC_OPERATION && first == Some(atomic_op::FENCE) && len == 2 {
        return unsafe { super::environment::access(exec, mode, args, len) };
    }
    if mode == abi::ENV_ATOMIC_OPERATION
        && let &[kind @ (atomic_op::CAR | atomic_op::CDR), cell, _, expected, new] = unsafe { std::slice::from_raw_parts(args, len) }
    {
        // The running worker cannot be stopped until its next poll.
        let view = unsafe { team.published.view() };
        return view.compare_exchange(cell, kind == atomic_op::CDR, expected, new).unwrap_or_else(|| {
            let ctx = unsafe { &mut *exec };
            ctx.pending = ctx.type_error;
            ctx.nil
        });
    }
    // A compare-and-swap on a vector element or instance slot that needs
    // no barrier: [4 object index expected new].
    if mode == abi::ENV_ATOMIC_OPERATION
        && let &[atomic_op::SLOT, object, index, expected, new] = unsafe { std::slice::from_raw_parts(args, len) }
        && index & 1 == 0
        && let Some(observed) = unsafe {
            team.published.exchange_slot(object, index >> 1, Some(expected), new, (*exec).nil)
        }
    {
        return observed;
    }
    // Keep the outer lock policy in the same contract as the Lisp
    // selector. Diagnostic operations that lock internally must not nest it.
    if mode == abi::ENV_THREAD && !first.is_some_and(thread_op::needs_heap) {
        return unsafe { super::environment::access(exec, mode, args, len) };
    }
    // Socket operations lock the heap only around their own heap accesses,
    // never across a system call that can block (sockets::Heap).
    if mode == abi::ENV_SOCKET_OPERATION {
        let args = unsafe { std::slice::from_raw_parts(args, len) };
        return unsafe { super::sockets::operation(&mut *exec, args, Some(team)) };
    }
    let _heap = team.lock_heap_named(super::lockstat::Site::Access(mode, first.unwrap_or(0)));
    unsafe { super::environment::access(exec, mode, args, len) }
}
}

/// Switch the spawning execution to parallel mode before its first
/// worker copies it. Called with no other thread running.
unsafe fn enter_parallel(exec: &mut Execution) {
    exec.parallel = true;
    // Workers copy this execution. None may bump the shared run.
    exec.double_chunk = super::NO_DOUBLE_CHUNK.as_ptr().cast_mut();
    unsafe { &mut *exec.heap.cast::<ConsSpace>() }.objects.prepare_threads();
    exec.local_objects = Box::into_raw(Box::<crate::heap::objects::LocalObjects>::default()).cast();
    exec.arithmetic = locked_arithmetic;
    exec.control = locked_control;
    exec.format = locked_format;
    exec.extend_values = super::packets::extend_values_unlocked;
    exec.instance = locked_instance;
    exec.store_slot = locked_store_slot;
    exec.vector = locked_vector;
    exec.packed = locked_packed;
    exec.key = locked_key;
    exec.symbol_cell = locked_symbol_cell;
    exec.install_code = locked_install;
    exec.process_env = locked_access;
    // Live promotion installs code into shared tables. Workers already
    // decline it; the spawner does too while other threads run.
    if exec.checkpoint.is_some() {
        exec.checkpoint = Some(checkpoint);
    }
    // Saturated counters are only read. Every thread running the same
    // hot code would otherwise write the same cache lines.
    if let Some(ctx) = unsafe { exec.context.cast::<PollContext>().as_ref() } {
        let team = unsafe { &*exec.team.cast::<Team>() };
        let mut frozen = team.frozen.lock().unwrap();
        // Freeze once per parallel phase. A second entry would save
        // already frozen values.
        let fresh = frozen.is_empty();
        // Code loaded at run time lives in the helper arena's window.
        let windows = std::iter::once((ctx.profiles, ctx.profile_base, ctx.bodies)).chain(
            ctx.helpers
                .as_deref()
                .map(|arena| (&arena.code.profiles, arena.code.base.as_ptr(), &arena.code.bodies[..])),
        );
        // Entry counters keep counting until their checkpoint finds them
        // hot and requests T2 code. Other sites sit in loops and freeze at
        // once, as do the entries of functions with a rest list: T1 has no
        // checkpoint there, so every call from every thread would write
        // the counter (a generic * through %* did, 6x slower on 4 threads).
        for (profiles, base, bodies) in windows.filter(|_| fresh) {
            let rest: std::collections::HashSet<(u32, u32)> = bodies
                .iter()
                .filter(|b| b.metadata.rest_start.is_some())
                .map(|b| (b.metadata.definition, b.metadata.revision))
                .collect();
            let looping = profiles.iter().filter(|(site, _)| {
                site.kind != crate::abi::PROFILE_ENTRY || rest.contains(&(site.definition, site.revision))
            });
            for (_, &offset) in looping {
                let heat = unsafe { base.add(offset).cast::<u32>() };
                frozen.push((heat.expose_provenance(), unsafe { heat.read() }));
                unsafe { heat.write(u32::MAX) };
            }
        }
    }
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    heap.abandon_concurrent_marking();
    // No worker is running yet. SATB logging stays off until the last
    // worker exits, and grants never resize a semispace.
    unsafe { (*exec.team.cast::<Team>()).published.publish(heap) };
    // Give up the rest of the nursery and keep a private grant.
    heap.advance(exec.cons_next);
    (exec.cons_next, exec.cons_end) = heap.grant(CONS_GRANT).unwrap_or_else(|| {
        let (next, _) = heap.allocation_range();
        (next, next)
    });
    exec.cons_start = exec.cons_next;
}

/// Leave parallel mode at a poll once every worker has finished.
pub(super) unsafe fn leave_parallel_if_idle(exec: &mut Execution) {
    if unsafe { exec.team.cast::<Team>().as_ref() }.is_some_and(|t| !t.busy()) {
        unsafe { leave_parallel(exec) };
    }
}

/// Restore direct helpers and counter heat once no worker remains.
unsafe fn leave_parallel(exec: &mut Execution) {
    exec.parallel = false;
    super::lockstat::report();

    if !exec.local_objects.is_null() {
        let mut local = unsafe { Box::from_raw(exec.local_objects.cast::<crate::heap::objects::LocalObjects>()) };
        exec.local_objects = std::ptr::null_mut();
        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.objects.adopt(&mut local);
    }
    if let Some(team) = unsafe { exec.team.cast::<Team>().as_ref() } {
        // Fibers that ran on this thread left objects in its buffers.
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        for carrier in team.state.lock().unwrap().carriers.values_mut() {
            carrier.buffers.cons = None;
            heap.objects.adopt(&mut carrier.buffers.objects);
        }
        // The last worker has gone: install what it left queued.
        if !exec.context.is_null() {
            unsafe { team.install_now(exec) };
        }
        team.requests.lock().unwrap().clear();
        for (address, heat) in team.frozen.lock().unwrap().drain(..).rev() {
            unsafe { std::ptr::with_exposed_provenance_mut::<u32>(address).write(heat) };
        }
    }
    exec.arithmetic = super::arithmetic;
    exec.double_chunk = unsafe { &raw mut (*exec.heap.cast::<ConsSpace>()).objects.double_chunk };
    exec.control = super::control::control;
    exec.format = super::text::text_op;
    exec.extend_values = super::packets::extend_values;
    exec.instance = super::instance;
    exec.store_slot = super::store_slot;
    exec.vector = super::allocate_vector;
    exec.packed = super::packed::access;
    exec.key = super::key_operation;
    exec.symbol_cell = super::control::symbol_cell;
    exec.install_code = super::helpers::install;
    exec.process_env = super::environment::entry();
    // The entry adapter only runs a team with a poll context, whose
    // executions use the live recovery checkpoint.
    if exec.checkpoint.is_some() {
        exec.checkpoint = Some(super::recovery::checkpoint);
    }
}

/// # Safety
/// The caller is running Lisp and must finish with this view before
/// yielding, collecting or entering or leaving parallel mode.
pub(super) unsafe fn cons_view(exec: &Execution) -> crate::heap::ConsView<'_> {
    if exec.parallel {
        unsafe { (*exec.team.cast::<Team>()).published.view() }
    } else {
        unsafe { &*exec.heap.cast::<ConsSpace>() }.cons_view()
    }
}

/// The team of an execution with workers running, if any.
pub(super) unsafe fn parallel<'a>(exec: &Execution) -> Option<&'a Team> {
    unsafe { exec.team.cast::<Team>().as_ref() }.filter(|t| t.busy())
}

/// Poll service while other threads may run Lisp. Refill the cons
/// buffer, collect with every other thread stopped when the nursery or
/// object budget is exhausted, then schedule.
pub(super) unsafe fn parallel_poll(exec: &mut Execution, team: &Team, fp: usize, pc: usize) -> usize {
    // Compiled code polls when its cons buffer is empty, then raises a
    // storage error if it still is. Never return to it without room: a
    // collection by another thread while this one parked resets its grant,
    // and a full nursery grants nothing. Poll again until it has room or a
    // collection fails.
    loop {
        let status = unsafe { parallel_poll_once(exec, team, fp, pc) };
        if status != 0 || exec.cons_next < exec.cons_end {
            return status;
        }
    }
}

unsafe fn parallel_poll_once(exec: &mut Execution, team: &Team, fp: usize, pc: usize) -> usize {
    loop {
        if !team.stopping() {
            if team.installs_ready.load(Ordering::Acquire) && unsafe { team.install_entries(exec) } {
                continue;
            }
            // A fiber arms every poll to notice the end of its slice, so
            // most of its polls need no service here. Skip the heap lock for
            // them: four carriers took it millions of times a second, and
            // waited on each other for most of that. The shared object
            // budget is seen at this execution's next locked poll or buffer
            // refill, and a thread that exhausts it arms its own poll.
            let forced = unsafe { exec.context.cast::<PollContext>().as_ref() }
                .is_some_and(|ctx| ctx.force);
            if !exec.fiber.is_null()
                && !forced
                && !exec.requested_gc
                && exec.cons_next < exec.cons_end
                && !unsafe { exec.local_objects.cast::<crate::heap::objects::LocalObjects>().as_ref() }
                    .is_some_and(|l| l.due())
            {
                break;
            }
            let needed = {
                let _heap = team.lock_heap();
                let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
                if exec.cons_next >= exec.cons_end {
                    heap.advance(exec.cons_next);
                    unsafe { refill(exec) };
                }
                // Forced mode collects at every poll, as with one thread.
                let forced = unsafe { exec.context.cast::<PollContext>().as_ref() }
                    .is_some_and(|ctx| ctx.force);
                forced
                    || exec.requested_gc
                    || exec.cons_next >= exec.cons_end
                    || heap.objects.due()
                    || unsafe { exec.local_objects.cast::<crate::heap::objects::LocalObjects>().as_ref() }.is_some_and(|l| l.due())
            };
            if !needed {
                break;
            }
            if super::gc_trace() {
                let _heap = team.lock_heap();
                let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
                let local = unsafe { exec.local_objects.cast::<crate::heap::objects::LocalObjects>().as_ref() };
                eprintln!(
                    "gc trigger parallel thread={} req={} cons={} objects={:?} due={} local={:?} local_due={}",
                    exec.thread_id,
                    exec.requested_gc,
                    exec.cons_next >= exec.cons_end,
                    heap.objects.trigger(),
                    heap.objects.due(),
                    local.map(|l| l.trigger()),
                    local.is_some_and(|l| l.due()),
                );
            }
            if team.begin_collection(exec.thread_id) {
                let status = {
                    let _heap = team.lock_heap();
                    // Every thread is stopped. Index their private objects.
                    team.adopt_local_objects(unsafe { &mut *exec.heap.cast::<ConsSpace>() });
                    let status = unsafe { super::collect_at_poll(exec, fp, pc, false) };
                    // Even a failed collection can have moved cells.
                    // Publish the current spans before waking any mutator.
                    unsafe { team.published.publish(&*exec.heap.cast::<ConsSpace>()) };
                    team.expire_grants();
                    status
                };
                team.end_stop();
                if status != 0 {
                    return status;
                }
                break;
            }
        }
        // Another thread is collecting. Park for it, then look again.
        let status = unsafe { schedule(exec, fp, pc) };
        if status != 0 {
            return status;
        }
    }
    unsafe { schedule(exec, fp, pc) }
}

/// Defer a blocking native job to this thread's next park while other
/// threads run. Returns the job when it must run directly instead. The
/// caller yields, then repeats its operation to collect the result.
pub(super) unsafe fn defer_native<T: Send + 'static>(
    exec: &mut Execution,
    job: Box<dyn FnOnce() -> T + Send>,
) -> Option<Box<dyn FnOnce() -> T + Send>> {
    let Some(team) = (unsafe { parallel(exec) }) else {
        return Some(job);
    };
    let mut state = team.state.lock().unwrap();
    let record = state.threads.get_mut(&exec.thread_id).unwrap();
    record.native = Some(NativeJob(Box::new(move || {
        Box::new(job()) as Box<dyn std::any::Any + Send>
    })));
    record.native_result = None;
    exec.yield_now = true;
    exec.poll_requested = true;
    exec.poll = Some(super::poll);
    None
}

/// Prepare a fiber or thread to wait for a descriptor (netpoll.rs), as
/// OpenJDK's Poller.poll prepares a virtual thread to park: arm the
/// deadline, then request the park at the next poll. DELAY is in
/// microseconds; None waits until the poller, a cancellation or an
/// interrupt wakes it. Returns the team and the caller's ID for the
/// poller's wakeup.
///
/// A fiber gives its carrier back. A thread parks as a sleeping thread
/// does, holding no lock, instead of blocking inside a socket helper,
/// which holds the heap lock that every other thread needs. A thread
/// running alone gets None and may block in the helper.
///
/// The caller registers the descriptor only after this returns. An event
/// that arrives before the caller has parked clears the deadline, so it
/// is runnable again at once and no wakeup is lost.
pub(super) unsafe fn io_park(exec: &mut Execution, delay: Option<u64>) -> Option<(usize, usize)> {
    let team = unsafe { exec.team.cast::<Team>().as_ref() }?;
    let busy = team.busy();
    let mut state = team.state.lock().unwrap();
    let record = state.threads.get_mut(&exec.thread_id)?;
    if record.carrier.is_none() && !busy {
        return None;
    }
    // A sticky cancellation leaves the deadline clear, so the park
    // returns at once and Lisp signals FIBER-CANCELLED.
    if !record.cancelled {
        record.wake_at = delay.map_or(u64::MAX, |d| micros().saturating_add(d).max(1));
    }
    drop(state);
    exec.yield_now = true;
    exec.poll_requested = true;
    exec.poll = Some(super::poll);
    Some((std::ptr::from_ref(team).addr(), exec.thread_id))
}

/// Whether the caller would park in `io_park`: a fiber, or a thread
/// while other threads run.
pub(super) unsafe fn can_park(exec: &Execution) -> bool {
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        return false;
    };
    let busy = team.busy();
    let state = team.state.lock().unwrap();
    state.threads.get(&exec.thread_id).is_some_and(|r| r.carrier.is_some() || busy)
}

/// The team and ID `io_park` would answer, without arming anything: for
/// registering more descriptors on a park that is already armed. Arming
/// again could undo a wakeup that has already cleared the deadline.
pub(super) unsafe fn io_waiter(exec: &Execution) -> Option<(usize, usize)> {
    unsafe { can_park(exec) }.then_some((exec.team as usize, exec.thread_id))
}

/// Undo `io_park` when the descriptor could not be registered: the park
/// that follows returns at once.
pub(super) unsafe fn io_unpark(exec: &Execution) {
    if let Some(team) = unsafe { exec.team.cast::<Team>().as_ref() } {
        let mut state = team.state.lock().unwrap();
        if let Some(record) = state.threads.get_mut(&exec.thread_id) {
            record.wake_at = 0;
        }
    }
}

/// Wake fiber ID of TEAM, a pointer from `io_park`, from the poller
/// thread. The poller still holds the registration, which the fiber
/// removes before it can finish, so the team is alive.
pub(super) unsafe fn io_wake(team: usize, id: usize) {
    let team = unsafe { &*(team as *const Team) };
    team.state.lock().unwrap().wake(id);
}

/// The result of this thread's completed deferred job, if it has one of
/// type T. Another type is left in place.
pub(super) unsafe fn take_native_result<T: 'static>(exec: &Execution) -> Option<T> {
    let team = unsafe { exec.team.cast::<Team>().as_ref() }?;
    let mut state = team.state.lock().unwrap();
    let slot = &mut state.threads.get_mut(&exec.thread_id)?.native_result;
    if !slot.as_ref()?.is::<T>() {
        return None;
    }
    slot.take()?.downcast::<T>().ok().map(|b| *b)
}

/// A Lisp mutex owner token: this execution's ID with a tag unique to
/// this process run in the high bits. A lock word saved in an image keeps
/// its owner's token; after restore the tag differs, so Lisp treats the
/// lock as abandoned. Both parts are even, so the word is a fixnum.
fn mutex_token(exec: &Execution) -> usize {
    static TAG: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    let tag = *TAG.get_or_init(|| {
        let nanos = crate::time::SystemTime::now()
            .duration_since(crate::time::UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos() as usize);
        ((crate::process_id() as usize ^ nanos) & 0xff_ffff).max(1)
    });
    (tag << 32) | exec.thread_id
}

#[cfg(test)]
mod operation_contracts {
    use crate::abi::{atomic_op, thread_op};

    #[test]
    fn preserve_tagged_selectors_and_heap_lock_policy() {
        for code in 0..=92 {
            assert_eq!(
                thread_op::needs_heap(code),
                matches!(code, 2 | 26 | 42 | 44 | 74 | 84 | 88 | 96)
            );
        }
        assert_eq!(thread_op::SLEEP, 34);
        assert!(thread_op::accepts(thread_op::SLEEP, 2));
        assert!(!thread_op::accepts(thread_op::SLEEP, 1));
        assert!(!thread_op::accepts(62, 1));
        assert!(thread_op::accepts(thread_op::WAIT, 5));
        assert!(!thread_op::accepts(thread_op::WAIT, 6));
        for code in [atomic_op::CAR, atomic_op::CDR, atomic_op::SLOT] {
            assert!(atomic_op::accepts(code, 5));
            assert!(!atomic_op::accepts(code, 2));
        }
        assert!(atomic_op::accepts(atomic_op::FENCE, 2));
    }
}
