// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! WebAssembly services used by the code window.
//!
//! Lisp frames live on a stack in linear memory and keep the shape of the
//! native ports, so walk.rs and every root map apply unchanged:
//!
//! ```text
//! FP + 16   incoming arguments from the seventh
//! FP + 8    return PC
//! FP        caller's FP
//! FP - 8n   home n - 1, then the rest of the frame down to SP
//! ```
//!
//! WebAssembly hides its own return addresses, so a return PC is a number
//! the compiler chooses. The window holds the octets of every body, which
//! nothing executes there. Call sites and polls are offsets in them.
//! The caller stores the return PC and its own FP just below its SP, as a
//! native CALL and prologue would, so the callee's FP is SP - 16.
//! The entry in a callable is an index in the module's function table.
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::*;
use std::ffi::{c_char, c_void};
use std::collections::BTreeMap;
use std::sync::Mutex;

/// A Lisp entry: execution, callable, count and six argument words. The
/// result is the primary value. The body stores its value count and the
/// second and third values in the execution. A transfer sets
/// lisp_status to 1, and the caller tests it after every call.
pub(super) type Entry = unsafe extern "C" fn(*mut Execution, usize, usize, usize, usize, usize, usize, usize, usize) -> usize;

#[link(wasm_import_module = "egcl")]
unsafe extern "C" {
    /// Minutes east of UTC at a Unix time, as Date.getTimezoneOffset
    /// negated, plus 1/4 when daylight saving applies.
    safe fn local_offset_minutes(unix: f64) -> f64;
    /// Block for some milliseconds, or until an interrupt. A page's main
    /// thread cannot, so EGCL runs in a worker, where Atomics.wait can.
    safe fn sleep(ms: f64);
    /// Fill LEN octets at P from the host's cryptographic generator.
    /// Zero if it has none.
    fn random(p: *mut u8, len: usize) -> i32;
    /// Compile the module at P with COUNT functions, and put them in the
    /// function table. Returns the first index, or zero on failure. BASE
    /// is the code window's address.
    fn install(p: *const u8, len: usize, count: usize, base: usize) -> usize;
    /// Whether the user asked to interrupt Lisp. TAKE withdraws the request.
    safe fn interrupted(take: i32) -> i32;
    /// Give EGCL-JS's request to JavaScript, which can call back through
    /// egcl_enter_javascript. Returns the length of the answer, which
    /// JAVASCRIPT_ANSWER then copies.
    fn javascript(request: *const u8, len: usize) -> usize;
    fn javascript_answer(out: *mut u8);
    /// Copy COUNT elements at P to a typed array. CODE is the scalar code of
    /// ffi.rs. Returns EGCL-JS's number for the array.
    fn javascript_elements(p: *const u8, count: usize, code: usize) -> usize;
    /// Copy the elements of the typed array with the number ARRAY to P, which
    /// has room for COUNT of them. Returns how many, or usize::MAX if it
    /// copied nothing: the array is of another type, or too long.
    fn javascript_replace(p: *mut u8, count: usize, code: usize, array: usize) -> usize;
    /// Octets of Lisp stack that the engine's own stack is sure to outlast.
    safe fn lisp_stack() -> usize;
    /// Octets that the memory may grow to.
    pub(crate) safe fn memory_limit() -> usize;
}

pub(super) fn pause(duration: std::time::Duration) {
    sleep(duration.as_secs_f64() * 1000.0);
}

// A page cannot write to a worker's memory, so it asks for an interrupt in
// the host. Compiled loops look for it now and then, and every slow poll.
/// Arm the next poll if the user asked to interrupt Lisp. T1 passes a PC
/// of its body, and calls this after SAMPLE calls and loop trips.
pub(super) unsafe extern "C" fn tick(exec: *mut Execution, pc: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let hot = pc != 0 && {
        exec.lisp_heat = SAMPLE;
        sample(pc)
    };
    if hot {
        // The next entry suspends, and its arguments become roots.
        exec.lisp_limit = isize::MAX as usize;
    }
    super::team::tasks::slice(exec);
    if (hot || interrupted(0) != 0) && !exec.poll_requested {
        exec.poll = Some(super::poll);
        exec.poll_requested = true;
        ARMED.store(true, Ordering::Relaxed);
    }
    0
}

/// A tick armed the poll, and nothing else did.
static ARMED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Undo what TICK did, or every loop would call the runtime until the next
/// collection. False if this poll has other work.
pub(super) fn disarm(exec: &mut Execution) -> bool {
    if !ARMED.swap(false, Ordering::Relaxed) || exec.parallel || exec.requested_gc {
        return false;
    }
    // SAFETY: a poll has its context, and no other reference to the heap.
    let (context, heap) = unsafe { (&*exec.context.cast::<PollContext>(), &*exec.heap.cast::<super::ConsSpace>()) };
    if context.handoff.is_some()
        || context.force
        || context.route.is_some()
        || exec.cons_next >= exec.cons_end
        || heap.objects.due()
        || heap.capture_pending()
    {
        return false;
    }
    exec.poll_requested = false;
    if !context.keep_armed {
        exec.poll = None;
    }
    true
}

// Promotion. A sample names whichever T1 body made the last of SAMPLE
// calls and loop trips. A body with HOT samples is compiled again as T2,
// in Lisp, at the next place where all the roots are known: a mapped poll
// or a suspended call. Every later call then enters the new body.
// SAMPLE is prime. A loop that makes the same few calls on each trip would
// otherwise give every sample to the same body.
pub(super) const SAMPLE: usize = 4093;
const HOT: u32 = 16;

#[derive(Default)]
struct Tiering {
    /// PROMOTE-WASM64, or 0 while promotion is off.
    promoter: usize,
    /// The callable to compile next, or 0.
    due: usize,
    running: bool,
}
static TIERING: Mutex<Tiering> = Mutex::new(Tiering { promoter: 0, due: 0, running: false });

fn tiering() -> std::sync::MutexGuard<'static, Tiering> {
    TIERING.lock().unwrap_or_else(|e| e.into_inner())
}

fn sample(pc: usize) -> bool {
    let mut tiering = tiering();
    if tiering.promoter == 0 || tiering.running || tiering.due != 0 {
        return false;
    }
    let mut bodies = RESUMABLE.lock().unwrap_or_else(|e| e.into_inner());
    let Some((_, body)) = bodies.range_mut(..=pc).next_back() else {
        return false;
    };
    body.samples = body.samples.saturating_add(1);
    if body.samples != HOT {
        return false;
    }
    tiering.due = body.callable;
    true
}

/// No promotion can happen here. Ask again after one more sample.
fn postpone() {
    let due = std::mem::take(&mut tiering().due);
    for body in RESUMABLE.lock().unwrap_or_else(|e| e.into_inner()).values_mut() {
        if due != 0 && body.callable == due {
            body.samples = HOT - 1;
        }
    }
}

/// Compile the hot function, nested at the poll or suspended call (FP, PC).
/// The compiler handles its own errors, so no transfer can leave it.
pub(super) unsafe fn promote(exec: &mut Execution, fp: usize, pc: usize, at_call: bool) {
    let (promoter, due) = {
        let mut tiering = tiering();
        if tiering.due == 0 || tiering.running {
            return;
        }
        tiering.running = true;
        (tiering.promoter, std::mem::take(&mut tiering.due))
    };
    unsafe { super::run_handshake(exec, fp, pc, promoter, at_call, &[due]) };
    tiering().running = false;
}

/// INSTALL-CODE of two callables: calls of the first enter the second.
/// NIL and a callable: that function compiles hot ones from now on.
pub(super) fn replace(arena: &mut super::helpers::Arena, nil: usize, old: usize, new: usize) -> Result<usize, LoadError> {
    let tagged = |w: usize| w & 15 == CALLABLE_TAG as usize;
    if !tagged(new) || !(old == nil || tagged(old)) {
        return Err(LoadError::Format);
    }
    if old == nil {
        tiering().promoter = new;
        return Ok(new);
    }
    arena.replace(old, new)?;
    Ok(old)
}
pub(super) fn interrupt_waiting() -> bool {
    interrupted(0) != 0
}
/// Run an interrupt the user asked for at the poll (FP, PC). True if it
/// left a transfer pending.
pub(super) unsafe fn take_interrupt(exec: &mut Execution, fp: usize, pc: usize) -> bool {
    // It is for the main thread, which gets its turn while others run.
    if exec.thread_id != 0 {
        return false;
    }
    /// %SIGNAL-RUNTIME-ERROR's kind for a user interrupt.
    const INTERRUPT: usize = 32 << 1;
    let context = unsafe { exec.context.cast::<PollContext>().as_ref() };
    let Some(callable) = context.and_then(|c| c.arity_signaller) else {
        return false;
    };
    interrupted(1) != 0 && unsafe { super::run_handshake(exec, fp, pc, callable, false, &[INTERRUPT, exec.nil]) }
}
pub(super) fn random_bytes(out: &mut [u8]) -> bool {
    // SAFETY: the host writes only this slice.
    unsafe { random(out.as_mut_ptr(), out.len()) != 0 }
}

// The engine keeps its own frames on a stack of about 1 MiB that no page
// can enlarge, and overflowing it is an error Lisp cannot handle. So Lisp
// uses it in segments. A body whose frame passes lisp_limit suspends: it
// saves its arguments, sets lisp_status to SUSPENDED and returns, as does
// every caller, leaving its frame in linear memory. The entry loop below
// then calls that body again on an empty engine stack. When it returns,
// its suspended caller continues in the same way, and so on up the stack.
//
// A body resumes when its count is RESUMING. The next arguments are then
// the primary value and the number of its call site.

/// The Lisp stack. Pages it never touches cost nothing.
const LISP_STACK: usize = 256 << 20;
/// Room for a storage-condition handler after the stack runs out.
const STACK_RESERVE: usize = 256 << 10;
/// What the Rust frames of a nested entry may use, as octets of Lisp stack.
const ENTRY_COST: usize = 1 << 10;
const FAILED: usize = 1;
pub(super) const SUSPENDED: usize = 2;
const RESUMING: usize = usize::MAX;
/// What an entry returns when its thread gave way to another. Compiled code
/// sees SUSPENDED in lisp_status; lisp_call has no callable.
pub(super) const YIELDED: usize = 3;

/// A Lisp stack in linear memory.
#[derive(Clone, Copy)]
pub(super) struct Stack {
    low: usize,
    size: usize,
    /// SP of the outermost entry.
    bottom: usize,
    /// Octets of it that the engine's own stack has room for.
    pub(super) budget: usize,
}
impl Stack {
    pub(super) fn new(size: usize) -> Option<Self> {
        // Lisp reads nothing in a stack that it did not write.
        let mut free = FREE_STACKS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(i) = free.iter().rposition(|stack| stack.size == size) {
            return Some(free.swap_remove(i));
        }
        // SAFETY: a fresh mapping, which only this stack uses.
        let p = unsafe { mmap(std::ptr::null_mut(), size, 0, 0, 0, 0) };
        (p.addr() != usize::MAX).then(|| Stack { low: p.expose_provenance(), size, bottom: 0, budget: lisp_stack() })
    }
    /// Give the memory to the next stack of this size.
    pub(super) fn free(self) {
        FREE_STACKS.lock().unwrap_or_else(|e| e.into_inner()).push(self);
    }
    fn reserve(&self) -> usize {
        STACK_RESERVE.min(self.size / 8)
    }
}

static FREE_STACKS: Mutex<Vec<Stack>> = Mutex::new(Vec::new());

thread_local! {
    /// The stack that Lisp runs on. The first is the main thread's.
    static STACK: std::cell::Cell<Stack> =
        std::cell::Cell::new(Stack::new(LISP_STACK).expect("no memory for the Lisp stack"));
}

/// Run Lisp on STACK from now on. Returns the stack it ran on.
pub(super) fn mount(stack: Stack) -> Stack {
    STACK.replace(stack)
}

/// Whether the current stack has room for the compiler.
fn roomy() -> bool {
    STACK.get().size >= 4 << 20
}

/// What a task may use of the engine's stack above EXEC, which waits. It
/// always gets enough to go on, if slowly.
pub(super) fn room_above(exec: &Execution) -> usize {
    exec.lisp_sp.saturating_sub(exec.lisp_floor + ENTRY_COST).max(8 * ENTRY_COST)
}

/// Make the outermost entry return YIELDED from the poll at (FP, PC). The
/// poll must return 1 at once, and nothing may be nested on this stack.
pub(super) unsafe fn give_way(exec: &mut Execution, fp: usize, pc: usize) {
    debug_assert!(exec.boundary.is_null());
    let sp = exec.lisp_sp;
    let link = std::ptr::with_exposed_provenance_mut::<usize>(sp - 16);
    // The poll looks like a suspended call.
    unsafe {
        link.write(fp);
        link.add(1).write(pc);
    }
    exec.lisp_suspended = sp;
    exec.lisp_call = [0; 8];
    exec.lisp_status = SUSPENDED;
}

/// What resuming a body needs, by the address of its first PC.
struct Resumable {
    index: usize,
    frame: usize,
    /// Every PC it can resume at: after a call, and after a poll.
    sites: Box<[u32]>,
    callable: usize,
    samples: u32,
}
static RESUMABLE: Mutex<BTreeMap<usize, Resumable>> = Mutex::new(BTreeMap::new());

/// The body that a return PC belongs to, its frame size and its call site.
fn call_site(pc: usize) -> (usize, usize, usize) {
    let bodies = RESUMABLE.lock().unwrap_or_else(|e| e.into_inner());
    let (start, body) = bodies.range(..=pc).next_back().expect("a caller is an installed body");
    let site = body.sites.binary_search(&((pc - start) as u32)).expect("a PC to resume at");
    (body.index, body.frame, site)
}

/// Save a call that has no room, for the entry loop to make again.
pub(super) unsafe extern "C" fn suspend(
    exec: *mut Execution,
    callable: usize,
    count: usize,
    a: usize,
    b: usize,
    c: usize,
    d: usize,
    e: usize,
    f: usize,
) -> usize {
    unsafe {
        (*exec).lisp_call = [callable, count, a, b, c, d, e, f];
        // Callers with stack arguments reset SP before they see the status.
        (*exec).lisp_suspended = (*exec).lisp_sp;
        (*exec).lisp_status = SUSPENDED;
    }
    0
}

/// The counterpart of egcl_enter in entry-*.S.
pub(super) unsafe fn egcl_enter_asm(
    exec: *mut Execution,
    callable: usize,
    count: usize,
    args: *const usize,
    prefix: *mut usize,
) -> usize {
    let word = |at: usize| std::ptr::with_exposed_provenance_mut::<usize>(at);
    let stack = STACK.get();
    let (low, reserve) = (stack.low, stack.reserve());
    unsafe {
        let saved = ((*exec).lisp_sp, (*exec).lisp_limit, (*exec).lisp_floor, (*exec).host_fp);
        // A nested entry continues below the suspended segment, with what
        // is left of the engine's stack.
        let nested = saved.0 != 0;
        let top = if nested { saved.0 } else { low + stack.size };
        let budget = if nested {
            top.saturating_sub(saved.2 + ENTRY_COST)
        } else {
            stack.budget
        };
        // A handler for exhaustion may use the reserve.
        let mut hard = low + reserve;
        if nested && saved.1 < hard {
            hard = low + reserve / 4;
        }
        let passed = if count > super::STACK_ARGUMENT_LIMIT as usize { 7 } else { count };
        let words = passed.saturating_sub(6);
        let bottom = top - (words * 8).next_multiple_of(16);
        if bottom < hard || budget < 4 * ENTRY_COST {
            (*exec).pending = (*exec).storage_error;
            return FAILED;
        }
        for i in 0..words {
            word(bottom).add(i).write(args.add(6 + i).read());
        }
        // The walker stops at the frame whose saved FP is host_fp.
        word(bottom - 8).write(0);
        word(bottom - 16).write(top);
        (*exec).host_fp = top;
        (*exec).lisp_sp = bottom;
        let a = |i: usize| args.add(i).read();
        let call = [callable, count, a(0), a(1), a(2), a(3), a(4), a(5)];
        let status = run(exec, Some(call), 0, bottom, budget, hard, prefix);
        if status == YIELDED {
            debug_assert!(!nested);
            STACK.set(Stack { bottom, ..stack });
            return status;
        }
        ((*exec).lisp_sp, (*exec).lisp_limit, (*exec).lisp_floor, (*exec).host_fp) = saved;
        status
    }
}

/// Continue the outermost entry of the current stack, which returned YIELDED.
/// PRIMARY is what its poll returns.
pub(super) unsafe fn resume(exec: *mut Execution, primary: usize, prefix: *mut usize) -> usize {
    let stack = STACK.get();
    unsafe {
        let status = run(exec, None, primary, stack.bottom, stack.budget, stack.low + stack.reserve(), prefix);
        if status != YIELDED {
            ((*exec).lisp_sp, (*exec).lisp_limit, (*exec).lisp_floor, (*exec).host_fp) = (0, 0, 0, 0);
        }
        status
    }
}

/// Make CALL, or return PRIMARY to the innermost suspended frame, and go on
/// until the frame whose caller has SP = BOTTOM returns.
unsafe fn run(
    exec: *mut Execution,
    first: Option<[usize; 8]>,
    mut primary: usize,
    bottom: usize,
    budget: usize,
    mut hard: usize,
    prefix: *mut usize,
) -> usize {
    let word = |at: usize| std::ptr::with_exposed_provenance_mut::<usize>(at);
    let stack = STACK.get();
    let (low, reserve) = (stack.low, stack.reserve());
    unsafe {
        // SAFETY: EXEC outlives this entry.
        let limit = move |floor: usize, hard: usize| {
            (*exec).lisp_floor = floor;
            (*exec).lisp_limit = floor.max(hard);
        };
        let mut room = budget;
        limit(bottom.saturating_sub(room), hard);
        let mut calling = first.is_some();
        let mut call = first.unwrap_or_default();
        let mut entry = match first {
            Some([callable, ..]) => word(callable - CALLABLE_TAG as usize + ENTRY_OFFSET as usize).read(),
            None => 0,
        };
        // The SP of the call that suspended last.
        let mut last = 0;
        loop {
            if std::mem::replace(&mut calling, true) {
                let [callable, count, a, b, c, d, e, f] = call;
                // SAFETY: ENTRY is a callable's entry or an installed body.
                primary = std::mem::transmute::<usize, Entry>(entry)(exec, callable, count, a, b, c, d, e, f);
            }
            if (*exec).lisp_status == SUSPENDED
                && let Some((sp, value)) = super::continuation::restore()
            {
                // A continuation put its frames back. Return its value to
                // the innermost of them, as one value.
                (*exec).lisp_status = 0;
                (*exec).lisp_sp = sp;
                (*exec).lisp_count = 1;
                primary = value;
            } else if (*exec).lisp_status == SUSPENDED {
                let sp = (*exec).lisp_suspended;
                (*exec).lisp_sp = sp;
                if (*exec).lisp_call[0] == 0 {
                    (*exec).lisp_status = 0;
                    return YIELDED;
                }
                // Arguments on the stack are not roots until a callee
                // copies them, and the host's own call has no caller here.
                if tiering().due != 0 && roomy() && sp != bottom && (*exec).lisp_call[1] <= 6 {
                    (*exec).lisp_status = 0;
                    limit(sp.saturating_sub(budget), hard);
                    call = (*exec).lisp_call;
                    let count = call[1];
                    let mut held = call.to_vec();
                    held.remove(1);
                    held.truncate(1 + count);
                    let packets = (*exec).packets.cast::<super::packets::Packets>();
                    (*packets).held = held;
                    // The caller's link is just below its SP.
                    (*exec).lisp_sp = sp - 16;
                    promote(&mut *exec, word(sp - 16).read(), word(sp - 8).read(), true);
                    (*exec).lisp_sp = sp;
                    let held = std::mem::take(&mut (*packets).held);
                    call[0] = held[0];
                    call[2..2 + count].copy_from_slice(&held[1..]);
                    limit(sp.saturating_sub(budget), hard);
                    entry = word(call[0] - CALLABLE_TAG as usize + ENTRY_OFFSET as usize).read();
                    continue;
                }
                postpone();
                if sp != last || (*exec).lisp_limit > hard {
                    // A frame larger than the segment needs a larger one.
                    room = if sp == last { room * 2 } else { budget };
                    last = sp;
                    (*exec).lisp_status = 0;
                    call = (*exec).lisp_call;
                    limit(sp.saturating_sub(room), hard);
                    entry = word(call[0] - CALLABLE_TAG as usize + ENTRY_OFFSET as usize).read();
                    continue;
                }
                (*exec).pending = (*exec).storage_error;
                (*exec).lisp_status = FAILED;
                hard = low + reserve / 4;
                primary = 0;
            }
            let sp = (*exec).lisp_sp;
            if sp == bottom {
                break;
            }
            // SP is what the caller set for its call, just above the link.
            if sp > low + 2 * reserve {
                hard = low + reserve;
            }
            last = 0;
            let fp = word(sp - 16).read();
            let (index, frame, site) = call_site(word(sp - 8).read());
            entry = index;
            call = [0, RESUMING, primary, site, 0, 0, 0, 0];
            (*exec).lisp_sp = fp + 16;
            limit((fp - frame).saturating_sub(budget), hard);
        }
        let status = std::mem::take(&mut (*exec).lisp_status);
        if status == 0 {
            let [second, third] = (*exec).lisp_values;
            for (i, word) in [(*exec).lisp_count, primary, second, third].into_iter().enumerate() {
                prefix.add(i).write(word);
            }
        }
        status
    }
}

/// Every closure enters here, so replacing a body's entry reaches the
/// closures over it. The Lisp frame is in linear memory and untouched.
pub(super) unsafe extern "C" fn egcl_closure_entry(
    exec: *mut Execution,
    callable: usize,
    count: usize,
    a: usize,
    b: usize,
    c: usize,
    d: usize,
    e: usize,
    f: usize,
) -> usize {
    let word = |at: usize| unsafe { std::ptr::with_exposed_provenance::<usize>(at).read() };
    let body = word(callable - CALLABLE_TAG as usize + CLOSURE_BODY_OFFSET as usize);
    let entry = word(body - CALLABLE_TAG as usize + ENTRY_OFFSET as usize);
    // SAFETY: a closure's fifth word is always an installed body.
    unsafe { std::mem::transmute::<usize, Entry>(entry)(exec, callable, count, a, b, c, d, e, f) }
}

// Linear memory is always readable and writable.
/// Windows that were unmapped, all of one size. Memory cannot shrink.
static UNMAPPED: Mutex<Vec<(usize, usize)>> = Mutex::new(Vec::new());

/// The code window. New memory is zero and costs nothing until touched, but
/// the allocator would clear all of it.
pub(super) unsafe fn mmap(_: *mut u8, len: usize, _: i32, _: i32, _: i32, _: i64) -> *mut u8 {
    let mut unmapped = UNMAPPED.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(i) = unmapped.iter().position(|&(_, size)| size == len) {
        let p = std::ptr::with_exposed_provenance_mut::<u8>(unmapped.swap_remove(i).0);
        // The owner expects zeros. Most of a mapping was never touched, and
        // clearing it here instead of in munmap keeps the last one cheap.
        // SAFETY: munmap got this whole mapping back.
        for page in unsafe { std::slice::from_raw_parts_mut(p, len) }.chunks_mut(PAGE) {
            // SAFETY: every bit pattern is a valid word.
            let (head, words, tail) = unsafe { page.align_to::<u64>() };
            if words.iter().any(|&word| word != 0) || head.iter().chain(tail).any(|&b| b != 0) {
                page.fill(0);
            }
        }
        return p;
    }
    const UNIT: usize = 64 << 10;
    match std::arch::wasm64::memory_grow(0, len.div_ceil(UNIT)) {
        usize::MAX => usize::MAX as *mut u8,
        page => std::ptr::with_exposed_provenance_mut(page * UNIT),
    }
}
pub(super) unsafe fn mprotect(_: *mut u8, _: usize, prot: i32) -> i32 {
    debug_assert!(prot >= NONE);
    0
}
pub(super) unsafe fn munmap(p: *mut u8, len: usize) -> i32 {
    let range = p.addr()..p.addr() + len;
    RESUMABLE.lock().unwrap_or_else(|e| e.into_inner()).retain(|start, _| !range.contains(start));
    UNMAPPED.lock().unwrap_or_else(|e| e.into_inner()).push((p.expose_provenance(), len));
    0
}

pub(super) mod terminal {
    use super::*;
    pub(in super::super) unsafe fn operation(_: &mut Execution, args: &[usize]) -> usize {
        const TERMINAL: usize = 0;
        const RESIZED: usize = 4 << 1;
        const DEPTH: usize = 7 << 1;
        match *args {
            [TERMINAL, fd] => usize::from(std::io::is_terminal(fd as i64 >> 1)) << 1,
            [RESIZED] | [DEPTH] => 0,
            _ => super::NOT_HERE,
        }
    }
}

pub(super) fn local_offset(unix: i64) -> Option<(i64, bool)> {
    let answer = local_offset_minutes(unix as f64);
    let minutes = answer.floor();
    answer.is_finite().then_some((minutes as i64 * 60, answer != minutes))
}

pub(super) unsafe fn dlopen(_: *const c_char, _: i32) -> *mut c_void {
    std::ptr::null_mut()
}
pub(super) unsafe fn dlclose(_: *mut c_void) -> i32 {
    -1
}
pub(super) unsafe fn dlsym(_: *mut c_void, _: *const c_char) -> *mut c_void {
    std::ptr::null_mut()
}
pub(super) fn loader_error() -> &'static str {
    "Shared libraries are unavailable on WebAssembly"
}

// C allocations for EGCL-FFI. A header keeps the size, which free needs.
const HEADER: usize = 16;
pub(super) unsafe fn malloc(size: usize) -> *mut c_void {
    let Some(layout) = size.checked_add(HEADER).and_then(|n| std::alloc::Layout::from_size_align(n, HEADER).ok()) else {
        return std::ptr::null_mut();
    };
    unsafe {
        let p = std::alloc::alloc(layout);
        if p.is_null() {
            return std::ptr::null_mut();
        }
        p.cast::<usize>().write(layout.size());
        p.add(HEADER).cast()
    }
}
pub(super) unsafe fn free(p: *mut c_void) {
    if !p.is_null() {
        // SAFETY: P came from malloc above, so its header holds the size.
        unsafe {
            let base = p.cast::<u8>().sub(HEADER);
            let size = base.cast::<usize>().read();
            std::alloc::dealloc(base, std::alloc::Layout::from_size_align_unchecked(size, HEADER));
        }
    }
}

pub(crate) mod embedded {
    pub(crate) static STARTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    pub(crate) fn describe(_: &[u8]) -> Result<String, String> {
        Err(super::loader_error().into())
    }
    pub(crate) fn load(_: &str, _: &[u8]) -> Result<(), String> {
        Err(super::loader_error().into())
    }
    pub(crate) fn address(_: &str, _: &str) -> Option<usize> {
        None
    }
}
pub(crate) mod perf {
    pub(crate) fn enabled() -> bool {
        false
    }
    pub(crate) fn publish(_: &str, _: &str, _: &[u8]) {}
}

// The binary format, as far as modules of Lisp bodies need it.
fn leb(out: &mut Vec<u8>, mut n: usize) {
    while n >= 0x80 {
        out.push(n as u8 | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
}
fn section(out: &mut Vec<u8>, id: u8, content: &[u8]) {
    out.push(id);
    leb(out, content.len());
    out.extend(content);
}
const I32: u8 = 0x7f;
const I64: u8 = 0x7e;
/// Function types in the order of the +WASM-...+ constants in
/// template-wasm64.lisp.
const TYPES: [(&[u8], bool); 10] = [
    (&[I64; 9], true),
    (&[I64], true),
    (&[I64; 2], true),
    (&[I64; 3], true),
    (&[I64; 4], true),
    (&[I64; 5], true),
    (&[I64; 5], false),
    (&[I64, I32, I64, I64], true),
    (&[I64, I64, I32, I64, I64], true),
    (&[I64; 2], false),
];
/// Entries of the import section: memory, table, window base and the
/// first table index. The first two use 64-bit addresses.
const IMPORTS: &[u8] = b"\x04\
    \x04egcl\x06memory\x02\x04\x00\
    \x04egcl\x05table\x01\x70\x04\x00\
    \x04egcl\x06window\x03\x7e\x00\
    \x04egcl\x05first\x03\x7e\x00";

/// A module of BODIES that puts them in the table from index `first`.
fn module<'a>(bodies: impl ExactSizeIterator<Item = &'a [u8]>) -> Vec<u8> {
    let count = bodies.len();
    let mut types = vec![TYPES.len() as u8];
    for (parameters, result) in TYPES {
        types.extend([0x60, parameters.len() as u8]);
        types.extend(parameters);
        types.extend(if result { &[1, I64][..] } else { &[0] });
    }
    let mut functions = Vec::new();
    leb(&mut functions, count);
    functions.resize(functions.len() + count, 0);
    let mut elements = vec![1, 0, 0x23, 1, 0x0b];
    leb(&mut elements, count);
    (0..count).for_each(|i| leb(&mut elements, i));
    let mut code = Vec::new();
    leb(&mut code, count);
    for body in bodies {
        leb(&mut code, body.len());
        code.extend(body);
    }
    let mut out = b"\0asm\x01\0\0\0".to_vec();
    section(&mut out, 1, &types);
    section(&mut out, 2, IMPORTS);
    section(&mut out, 3, &functions);
    section(&mut out, 9, &elements);
    section(&mut out, 10, &code);
    out
}

impl Execution {
    /// Forget the stack of the execution that this one is a copy of.
    pub(super) fn wasm_reset(&mut self) {
        (self.lisp_sp, self.lisp_limit, self.lisp_floor, self.host_fp) = (0, 0, 0, 0);
        (self.lisp_status, self.lisp_count, self.lisp_suspended) = (0, 0, 0);
        (self.lisp_values, self.lisp_call) = ([0; 2], [0; 8]);
    }
}

impl Window {
    /// Compile every body that has no entry yet, as one module.
    pub(super) fn install_module(&mut self) -> Result<(), LoadError> {
        let pending = |b: &Body| b.callable.entry.load(Ordering::Relaxed) == 0;
        let first = self.bodies.iter().rposition(|b| !pending(b)).map_or(0, |i| i + 1);
        let count = self.bodies.len() - first;
        if count == 0 {
            return Ok(());
        }
        let bytes = module((first..self.bodies.len()).map(|id| &self.text(id).unwrap()[crate::object::wasm64::PREFIX..]));
        // SAFETY: the host copies the module before it returns.
        let index = unsafe { install(bytes.as_ptr(), bytes.len(), count, self.base.as_ptr().expose_provenance()) };
        if index == 0 {
            return Err(LoadError::Memory);
        }
        let mut resumable = RESUMABLE.lock().unwrap_or_else(|e| e.into_inner());
        for (i, body) in self.bodies[first..].iter().enumerate() {
            resumable.insert(
                self.base.as_ptr().expose_provenance() + body.start,
                Resumable {
                    index: index + i,
                    frame: body.metadata.frame.size as usize,
                    // The error stubs behind the last site have polls that
                    // nothing resumes at.
                    sites: {
                        let mut sites = [&body.metadata.returns[..], &body.metadata.polls].concat();
                        sites.sort_unstable();
                        sites.into()
                    },
                    callable: (&raw const *body.callable).expose_provenance() + CALLABLE_TAG as usize,
                    samples: 0,
                },
            );
            body.callable.entry.store(index + i, Ordering::Release);
        }
        Ok(())
    }

    /// Install a body whose code is already in the function table, with
    /// LEN virtual PCs. METADATA gives its frame, call sites and polls.
    ///
    /// # Safety
    /// ENTRY must follow the conventions above and match METADATA.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) unsafe fn install_entry(&mut self, metadata: Metadata, entry: Entry, len: usize) -> Result<usize, LoadError> {
        let start = self.next;
        let last = metadata.returns.iter().chain(&metadata.polls).max();
        if last.is_some_and(|&pc| pc as usize > len)
            || !metadata.frame.size.is_multiple_of(16)
            || metadata.frame.tagged_end > metadata.frame.size
        {
            return Err(LoadError::Format);
        }
        // One spare PC keeps the end of a body out of the next one.
        let end = start.checked_add(len + 1).and_then(|n| n.checked_next_multiple_of(16));
        self.next = end.filter(|&n| n <= WINDOW).ok_or(LoadError::Memory)?;
        let callable = Box::new(Callable {
            header: header(CALLABLE_LAYOUT, 4).unwrap(),
            entry: AtomicUsize::new(entry as usize),
            environment: 0,
            version: (u64::from(metadata.definition) << 32) | u64::from(metadata.revision),
        });
        self.push_body(Body {
            name: None,
            counter: None,
            version: publication::Version::new(None, Vec::new()),
            revocation: None,
            start,
            len,
            specialized: false,
            precompiled_t2: false,
            osr_baseline: None,
            callable,
            metadata,
        });
        Ok(self.bodies.len() - 1)
    }
}

/// Sockets, child processes and Unix calls do not exist here. Each answers
/// with a negative ENOSYS, and Lisp signals it.
const ENOSYS: usize = 38;
const NOT_HERE: usize = (-(ENOSYS as isize) as usize) << 1;

/// The text of an errno.
fn error_text(exec: &mut Execution, errno: usize) -> usize {
    let message = match errno >> 1 {
        ENOSYS => "Function not implemented".to_string(),
        n => format!("Unknown error {n}"),
    };
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    allocation_result(exec, heap.string(&message), heap.objects.due())
}
pub(super) mod posix {
    pub(in super::super) unsafe fn operation(exec: &mut super::Execution, args: &[usize]) -> usize {
        match *args {
            [0, errno] => super::error_text(exec, errno),
            _ => super::NOT_HERE,
        }
    }
}
pub(crate) mod sockets {
    pub(in super::super) type Handle = i32;
    pub(in super::super) unsafe fn operation(
        exec: &mut super::Execution,
        args: &[usize],
        _: Option<&super::super::team::Team>,
    ) -> usize {
        const TEXT: usize = 10 << 1;
        const KIND: usize = 12 << 1;
        match *args {
            [TEXT, errno] => super::error_text(exec, errno),
            // An unclassified error.
            [KIND, _] => 0,
            _ => super::NOT_HERE,
        }
    }
}
pub(crate) mod process {
    pub(in super::super) enum Program {
        Argv(Vec<String>),
        Shell(String),
    }
    /// Starting any command fails here, so its arguments do not matter.
    pub(in super::super) fn command(program: &Program) -> std::process::Command {
        std::process::Command::new(match program {
            Program::Argv(words) => words.first().map_or("", String::as_str),
            Program::Shell(text) => text,
        })
    }
    pub(in super::super) unsafe fn operation(_: &mut super::Execution, _: &[usize]) -> usize {
        super::NOT_HERE
    }
}

/// Foreign operation 28 (ffi.rs): JavaScript's answer to a request.
pub(super) fn run_javascript(request: &str) -> String {
    // SAFETY: the host reads the request, then writes as many octets of
    // UTF-8 as it announced. Nothing runs in between.
    unsafe {
        let len = javascript(request.as_ptr(), request.len());
        let mut out = vec![0; len];
        javascript_answer(out.as_mut_ptr());
        String::from_utf8_lossy(&out).into_owned()
    }
}

/// Foreign operation 29 (ffi.rs).
pub(super) fn share_elements(address: usize, count: usize, code: usize) -> usize {
    // SAFETY: the caller checked the range, and the host only reads it.
    unsafe { javascript_elements(std::ptr::with_exposed_provenance(address), count, code) }
}

/// Foreign operation 30 (ffi.rs).
pub(super) fn take_elements(address: usize, room: usize, code: usize, array: usize) -> Option<usize> {
    // SAFETY: the caller found ROOM elements of a Lisp vector here, and the
    // host writes no more than that.
    let count = unsafe { javascript_replace(std::ptr::with_exposed_provenance_mut(address), room, code, array) };
    (count != usize::MAX).then_some(count)
}

#[cfg(test)]
mod tests {
    //! Bodies written as the compiler would emit them: every value that
    //! lives across a call or poll has a home, and is read back from it.
    use super::*;
    use crate::verify::Frame;

    static SLOT: AtomicUsize = AtomicUsize::new(0);
    static BASE: AtomicUsize = AtomicUsize::new(0);
    static UNIT: AtomicUsize = AtomicUsize::new(2);

    #[derive(Clone, Copy)]
    struct Activation(*mut Execution, usize);

    impl Activation {
        unsafe fn push(exec: *mut Execution, homes: usize) -> Option<Self> {
            unsafe {
                let fp = (*exec).lisp_sp - 16;
                let sp = fp - (homes * 8).next_multiple_of(16);
                if sp < (*exec).lisp_limit {
                    (*exec).pending = (*exec).storage_error;
                    (*exec).lisp_status = 1;
                    return None;
                }
                (*exec).lisp_sp = sp;
                let frame = Self(exec, fp);
                for i in 0..homes {
                    frame.set(i, 0);
                }
                Some(frame)
            }
        }
        fn home(self, i: usize) -> *mut usize {
            std::ptr::with_exposed_provenance_mut(self.1 - 8 * (i + 1))
        }
        unsafe fn get(self, i: usize) -> usize {
            unsafe { self.home(i).read() }
        }
        unsafe fn set(self, i: usize, v: usize) {
            unsafe { self.home(i).write(v) }
        }
        unsafe fn incoming(self, i: usize) -> usize {
            unsafe { std::ptr::with_exposed_provenance::<usize>(self.1 + 16 + 8 * i).read() }
        }
        unsafe fn pop(self, value: usize) -> usize {
            unsafe {
                (*self.0).lisp_sp = self.1 + 16;
                (*self.0).lisp_count = 1;
            }
            value
        }
        unsafe fn fail(self) -> usize {
            unsafe { (*self.0).lisp_status = 1 };
            unsafe { self.pop(0) }
        }
        /// True when the poll left a transfer pending.
        unsafe fn poll(self, site: usize) -> bool {
            unsafe {
                (*self.0).poll_requested
                    && (*self.0).poll.is_some_and(|poll| poll(self.0, self.1, BASE.load(Ordering::Relaxed) + site) != 0)
            }
        }
        unsafe fn call(self, site: usize, argument: usize) -> Option<usize> {
            unsafe {
                let link = std::ptr::with_exposed_provenance_mut::<usize>((*self.0).lisp_sp);
                link.sub(1).write(BASE.load(Ordering::Relaxed) + site);
                link.sub(2).write(self.1);
                let slot = std::ptr::with_exposed_provenance::<usize>(SLOT.load(Ordering::Relaxed));
                let callable = slot.read();
                let entry = std::ptr::with_exposed_provenance::<usize>(callable - CALLABLE_TAG as usize + ENTRY_OFFSET as usize).read();
                let value = std::mem::transmute::<usize, Entry>(entry)(self.0, callable, 1, argument, 0, 0, 0, 0, 0);
                ((*self.0).lisp_status == 0).then_some(value)
            }
        }
        /// (cons home-a home-b), polling at SITE when the nursery is full.
        unsafe fn cons(self, site: usize, a: usize, b: usize) -> Option<usize> {
            unsafe {
                if (*self.0).cons_next + 16 > (*self.0).cons_end {
                    (*self.0).poll_requested = true;
                    if self.poll(site) || (*self.0).cons_next + 16 > (*self.0).cons_end {
                        return None;
                    }
                }
                let at = (*self.0).cons_next;
                (*self.0).cons_next = at + 16;
                let cell = std::ptr::with_exposed_provenance_mut::<usize>(at);
                cell.write(self.get(a));
                cell.add(1).write(self.get(b));
                Some(at + LIST_TAG as usize)
            }
        }
    }

    // (defun countdown (n) (if (< n 1) nil (let ((c (cons n nil))) (let ((r (countdown (- n 1)))) (cons (car c) r)))))
    unsafe extern "C" fn countdown(exec: *mut Execution, _: usize, _: usize, n: usize, _: usize, _: usize, _: usize, _: usize, _: usize) -> usize {
        unsafe {
            let Some(f) = Activation::push(exec, 4) else { return 0 };
            f.set(0, n);
            f.set(1, (*exec).nil);
            if f.poll(1) {
                return f.fail();
            }
            if f.get(0) == 0 {
                return f.pop((*exec).nil);
            }
            let Some(cell) = f.cons(2, 0, 1) else { return f.fail() };
            f.set(2, cell);
            let Some(rest) = f.call(3, f.get(0) - 2) else { return f.fail() };
            f.set(3, rest);
            if f.poll(4) {
                return f.fail();
            }
            let car = std::ptr::with_exposed_provenance::<usize>(f.get(2) - LIST_TAG as usize).read();
            f.set(0, car);
            let Some(cell) = f.cons(5, 0, 3) else { return f.fail() };
            f.pop(cell)
        }
    }

    // (defun factorial (n) (if (< n 1) unit (* n (factorial (- n 1)))))
    unsafe extern "C" fn factorial(exec: *mut Execution, _: usize, _: usize, n: usize, _: usize, _: usize, _: usize, _: usize, _: usize) -> usize {
        unsafe {
            let Some(f) = Activation::push(exec, 2) else { return 0 };
            f.set(0, n);
            if n == 0 {
                return f.pop(UNIT.load(Ordering::Relaxed));
            }
            let Some(rest) = f.call(3, n.wrapping_sub(2)) else { return f.fail() };
            f.set(1, rest);
            // The bignum REST moves here, before the helper reads it.
            if f.poll(4) {
                return f.fail();
            }
            let product = ((*exec).arithmetic)(exec, f.get(0), f.get(1), 11);
            if (*exec).pending != 0 {
                return f.fail();
            }
            f.pop(product)
        }
    }

    // Eight arguments, of which the last two arrive on the Lisp stack.
    unsafe extern "C" fn eighth(exec: *mut Execution, _: usize, count: usize, _: usize, _: usize, _: usize, _: usize, _: usize, sixth: usize) -> usize {
        unsafe {
            assert_eq!(count, 8);
            let Some(f) = Activation::push(exec, 3) else { return 0 };
            f.set(0, sixth);
            f.set(1, f.incoming(0));
            f.set(2, f.incoming(1));
            if f.poll(1) {
                return f.fail();
            }
            (*exec).lisp_values = [f.get(1), f.get(0)];
            let primary = f.get(2);
            f.pop(primary);
            (*exec).lisp_count = 3;
            primary
        }
    }

    fn window(entry: Entry, homes: u32, arity: u32) -> (Window, usize) {
        let mut window = Window::reserve(1).unwrap();
        let size = (homes * 8).next_multiple_of(16);
        let metadata = Metadata {
            inline_polls: Vec::new(),
            osr_sources: Vec::new(),
            osr_entries: Vec::new(),
            checkpoints: Vec::new(),
            definition: 1,
            revision: 1,
            arity: arity..=arity,
            rest_start: None,
            frame: Frame {
                tagged_end: homes * 8,
                scalar_end: size,
                control_end: size,
                outgoing_bytes: 0,
                size,
                incoming_words: arity.saturating_sub(6),
            },
            returns: vec![3],
            return_masks: Vec::new(),
            poll_masks: Vec::new(),
            polls: vec![1, 2, 4, 5],
            resumes: Vec::new(),
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            saved_resumes: None,
        };
        let id = unsafe { window.install_entry(metadata, entry, 5) }.unwrap();
        window.bind(0, id).unwrap();
        SLOT.store(window.base.as_ptr().addr(), Ordering::Relaxed);
        BASE.store(window.base.as_ptr().addr() + window.bodies[id].start, Ordering::Relaxed);
        (window, id)
    }

    #[test]
    fn collection_relocates_homes_under_live_calls() {
        let (mut w, id) = window(countdown, 4, 1);
        // Collect at every poll, up to 300 frames deep.
        let values = unsafe { w.invoke_with_gc(id, &[600], Some(&mut [])) }.unwrap();
        assert_eq!(values[0], 1);
        let mut list = values[1];
        for n in (1..=300).rev() {
            let (car, cdr) = w.conses.fields(list).expect("live cell");
            assert_eq!(car, n * 2);
            list = cdr;
        }
        assert_eq!(list, w.conses.nil());
    }

    #[test]
    fn a_full_nursery_collects_at_the_allocation() {
        let (mut w, id) = window(countdown, 4, 1);
        for _ in 0..40 {
            let values = unsafe { w.invoke_allocating(id, &[2000]) }.unwrap();
            assert_eq!(w.conses.fields(values[0]).unwrap().0, 2000);
        }
        assert!(w.conses.gc_pause > std::time::Duration::ZERO);
    }

    #[test]
    fn helpers_take_and_return_moving_bignums() {
        let (mut w, id) = window(factorial, 2, 1);
        let values = unsafe { w.invoke_with_gc(id, &[60], Some(&mut [])) }.unwrap();
        let product = (1..=30).fold(Int::from_i128(1), |p, n| p.mul(&Int::from_i128(n)));
        assert_eq!(unsafe { crate::data::integer(values[1]) }, Some(product));
    }

    #[test]
    fn errors_and_exhaustion_unwind_every_frame() {
        let (mut w, id) = window(factorial, 2, 1);
        // The innermost multiplication gets NIL and signals.
        UNIT.store(w.conses.nil(), Ordering::Relaxed);
        assert_eq!(unsafe { w.invoke_with_gc(id, &[60], Some(&mut [])) }, Err(2));
        let (mut w, id) = window(countdown, 4, 1);
        assert_eq!(unsafe { w.invoke_allocating(id, &[2 << 30]) }, Err(3));
        // The window is usable again, from the top of its stack.
        assert!(unsafe { w.invoke_with_gc(id, &[20], Some(&mut [])) }.is_ok());
    }

    #[test]
    fn overflow_arguments_and_extra_values() {
        let (mut w, id) = window(eighth, 3, 8);
        let args = [2, 4, 6, 8, 10, 12, 14, 16];
        assert_eq!(unsafe { w.invoke_with_gc(id, &args, Some(&mut [])) }, Ok([3, 16, 14, 12]));
    }
}
