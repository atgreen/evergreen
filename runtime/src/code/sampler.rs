// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The statistical profiler behind EGCL-PROFILE (lisp/profile.lisp),
//! reached through EGCL-PRIM:FOREIGN-OPERATION 23.
//!
//! A Lisp sampler thread wakes every interval and asks each running thread
//! for a sample at its next poll, the way INTERRUPT-THREAD arms an
//! interrupt (team::request_samples). The thread answers in [`take`]: it
//! walks its own Lisp frames from the poll, as a collection does, and
//! records them here. Nothing is allocated on the Lisp heap and every
//! table is reserved when recording starts, so a full table drops the
//! sample instead of growing.
//!
//! A poll is not where the thread was when asked: a leaf function without
//! a poll, or a runtime helper, is charged to the next frame that polls
//! (safepoint bias). On Linux x86-64 the sampler also sends SIGPROF to
//! each thread it asks. The handler notes the interrupted PC, and the
//! sample keeps the function it lies in, or marks it as runtime code.
//! Reports can attribute self time to either.
//!
//! Frames are interned by the code body's definition, revision, tier and
//! name, as copied strings and numbers: a profile keeps no function or
//! code object alive and outlives redefinition.
//!
//! | op | arguments                         | result                        |
//! |----|-----------------------------------|-------------------------------|
//! | 0  | max-samples max-depth observe     | T, or NIL when already active |
//! | 1  | thread id                         | T: sample only selected ones  |
//! | 2  |                                   | threads asked, or NIL if idle |
//! | 3  | microseconds                      | T after sleeping (deferred)   |
//! | 4  |                                   | T: stop recording             |
//! | 5  |                                   | the recording as text, or NIL |
//! | 6  |                                   | T while recording             |
//! | 7  |                                   | this thread's ID              |
use super::{Body, ConsSpace, Execution, PollContext};
use std::cell::Cell;
use std::collections::HashMap;
use std::fmt::Write;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Instant;

/// Frames kept per sample at most, whatever the caller asks.
const DEPTH_LIMIT: usize = 512;
const SAMPLE_LIMIT: usize = 1 << 22;
const FUNCTION_LIMIT: usize = 1 << 14;
const NAME_BYTES: usize = 1 << 20;
const NONE: u32 = u32::MAX;
/// The observed PC was outside every Lisp body: a runtime helper, the
/// collector or foreign code.
const RUNTIME: u32 = u32::MAX - 1;

static ACTIVE: AtomicBool = AtomicBool::new(false);
static TICK: AtomicUsize = AtomicUsize::new(0);
static RECORDER: Mutex<Option<Recorder>> = Mutex::new(None);

thread_local! {
    /// The tick current when SIGPROF arrived, and the PC it interrupted.
    static SIGNALLED: Cell<(usize, usize)> = const { Cell::new((0, 0)) };
}

struct Function {
    name: (u32, u32),
    definition: u32,
    revision: u32,
    tier: u8,
}

struct Sample {
    time: u64,
    thread: u32,
    node: u32,
    observed: u32,
    tier: u8,
    truncated: bool,
}

struct Recorder {
    started: Instant,
    // Requests from before this recording started are stale.
    first_tick: usize,
    elapsed: Option<u64>,
    max_depth: usize,
    observe: bool,
    selected: Vec<usize>,
    names: String,
    functions: Vec<Function>,
    function_keys: HashMap<(u64, u32, u32, u8), u32>,
    // Code ranges already resolved, by start, length and identity.
    bodies: HashMap<(usize, usize, u32, u32), u32>,
    nodes: Vec<(u32, u32)>,
    node_keys: HashMap<(u32, u32), u32>,
    samples: Vec<Sample>,
    requests: usize,
    dropped: usize,
    failed: usize,
}

impl Recorder {
    fn new(max_samples: usize, max_depth: usize, observe: bool) -> Option<Self> {
        let nodes = (max_samples * 4).clamp(1024, 1 << 22);
        let mut r = Recorder {
            started: Instant::now(),
            first_tick: TICK.load(Ordering::Acquire).wrapping_add(1),
            elapsed: None,
            max_depth,
            observe,
            selected: Vec::new(),
            names: String::new(),
            functions: Vec::new(),
            function_keys: HashMap::new(),
            bodies: HashMap::new(),
            nodes: Vec::new(),
            node_keys: HashMap::new(),
            samples: Vec::new(),
            requests: 0,
            dropped: 0,
            failed: 0,
        };
        r.names.try_reserve(NAME_BYTES).ok()?;
        r.functions.try_reserve(FUNCTION_LIMIT).ok()?;
        r.function_keys.try_reserve(FUNCTION_LIMIT).ok()?;
        r.bodies.try_reserve(FUNCTION_LIMIT).ok()?;
        r.nodes.try_reserve(nodes).ok()?;
        r.node_keys.try_reserve(nodes).ok()?;
        r.samples.try_reserve(max_samples).ok()?;
        r.selected.try_reserve(256).ok()?;
        Some(r)
    }

    /// The function a body stands for, interned within reserved room.
    fn function(&mut self, start: usize, body: &Body) -> Option<u32> {
        let meta = &body.metadata;
        let key = (start, body.len, meta.definition, meta.revision);
        if let Some(&id) = self.bodies.get(&key) {
            return Some(id);
        }
        let name = body.name.as_deref().unwrap_or("");
        let tier = if body.specialized || body.precompiled_t2 { 2 } else { 1 };
        let hash = {
            use std::hash::Hasher;
            // Fixed keys: equal names hash alike throughout the run.
            let mut h = std::collections::hash_map::DefaultHasher::new();
            h.write(name.as_bytes());
            h.finish()
        };
        let fkey = (hash, meta.definition, meta.revision, tier);
        let id = match self.function_keys.get(&fkey) {
            Some(&id) => id,
            None => {
                if self.functions.len() == self.functions.capacity()
                    || self.names.len() + name.len() > self.names.capacity()
                {
                    return None;
                }
                let offset = self.names.len() as u32;
                self.names.push_str(name);
                let id = self.functions.len() as u32;
                self.functions.push(Function {
                    name: (offset, name.len() as u32),
                    definition: meta.definition,
                    revision: meta.revision,
                    tier,
                });
                self.function_keys.insert(fkey, id);
                id
            }
        };
        if self.bodies.len() < self.bodies.capacity() {
            self.bodies.insert(key, id);
        }
        Some(id)
    }

    fn node(&mut self, parent: u32, function: u32) -> Option<u32> {
        if let Some(&id) = self.node_keys.get(&(parent, function)) {
            return Some(id);
        }
        if self.nodes.len() == self.nodes.capacity() {
            return None;
        }
        let id = self.nodes.len() as u32;
        self.nodes.push((parent, function));
        self.node_keys.insert((parent, function), id);
        Some(id)
    }
}

/// The body whose code contains PC, with its start address.
pub(super) fn body_at<'a>(ctx: &'a PollContext<'_>, pc: usize) -> Option<(usize, &'a Body)> {
    let registry = &ctx.registry;
    let within = |start: usize, len: usize| pc >= start && pc - start <= len;
    if let Some(i) = registry.partition_point(|r| r.start <= pc).checked_sub(1)
        && within(registry[i].start, registry[i].len)
        && let Some(body) = ctx.bodies.get(i)
    {
        return Some((registry[i].start, body));
    }
    if let Some(found) = registry
        .iter()
        .zip(ctx.bodies)
        .find(|(r, _)| within(r.start, r.len))
    {
        return Some((found.0.start, found.1));
    }
    if let Some(arena) = ctx.helpers.as_deref() {
        let base = arena.code.base.as_ptr().addr();
        let bodies = &arena.code.bodies;
        if let Some(offset) = pc.checked_sub(base)
            && let Some(i) = bodies.partition_point(|b| b.start <= offset).checked_sub(1)
            && within(base + bodies[i].start, bodies[i].len)
        {
            return Some((base + bodies[i].start, &bodies[i]));
        }
    }
    if let Some(live) = ctx.live.as_ref() {
        let base = live.base.as_ptr().addr();
        let installed = &live.installed;
        if let Some(offset) = pc.checked_sub(base)
            && let Some(i) = installed.partition_point(|(b, _)| b.start <= offset).checked_sub(1)
            && within(base + installed[i].0.start, installed[i].0.len)
        {
            return Some((base + installed[i].0.start, &installed[i].0));
        }
    }
    None
}

/// Answer a sample request at the poll at (FP, PC): walk this thread's
/// Lisp frames and record them. Allocates nothing; drops the sample when
/// a reserved table is full.
pub(super) unsafe fn take(exec: &mut Execution, fp: usize, pc: usize) {
    let tick = exec.sample.swap(0, Ordering::AcqRel);
    let signalled = SIGNALLED.try_with(|s| s.replace((0, 0))).unwrap_or((0, 0));
    if tick == 0 || !ACTIVE.load(Ordering::Acquire) {
        return;
    }
    let Some(ctx) = (unsafe { exec.context.cast::<PollContext>().as_ref() }) else {
        return;
    };
    let Ok(mut guard) = RECORDER.lock() else {
        return;
    };
    let Some(rec) = guard.as_mut().filter(|r| r.elapsed.is_none() && tick >= r.first_tick) else {
        return;
    };
    let mut frames = [0usize; DEPTH_LIMIT];
    let mut kept = 0;
    let mut total = 0usize;
    let limit = rec.max_depth.min(DEPTH_LIMIT);
    let walked = unsafe {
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
        crate::walk::frames(
            &crate::walk::Boundary {
                fp,
                pc,
                host_fp: exec.host_fp,
                prev: exec.boundary,
                at_call: false,
            },
            registry,
            lookup,
            |_, pc| {
                if kept < limit {
                    frames[kept] = pc;
                    kept += 1;
                }
                total += 1;
            },
            |_| {},
        )
    };
    if walked.is_err() || kept == 0 {
        rec.failed += 1;
        return;
    }
    if rec.samples.len() == rec.samples.capacity() {
        rec.dropped += 1;
        return;
    }
    let mut node = NONE;
    let mut leaf_tier = 0;
    for &frame in frames[..kept].iter().rev() {
        let Some((start, body)) = body_at(ctx, frame) else {
            rec.failed += 1;
            return;
        };
        let Some(function) = rec.function(start, body) else {
            rec.dropped += 1;
            return;
        };
        leaf_tier = rec.functions[function as usize].tier;
        let Some(next) = rec.node(node, function) else {
            rec.dropped += 1;
            return;
        };
        node = next;
    }
    let observed = match signalled {
        (t, at) if t == tick && at != 0 => match body_at(ctx, at) {
            Some((start, body)) => rec.function(start, body).unwrap_or(NONE),
            None => RUNTIME,
        },
        _ => NONE,
    };
    let time = rec.started.elapsed().as_micros() as u64;
    rec.samples.push(Sample {
        time,
        thread: exec.thread_id as u32,
        node,
        observed,
        tier: leaf_tier,
        truncated: total > kept,
    });
}

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
mod signal {
    use super::{SIGNALLED, TICK};
    use std::sync::OnceLock;
    use std::sync::atomic::Ordering;

    extern "C" fn on_sample(_: i32, _: *mut libc::siginfo_t, ctx: *mut libc::c_void) {
        // SAFETY: SA_SIGINFO supplies the interrupted context.
        let pc = unsafe { (*ctx.cast::<libc::ucontext_t>()).uc_mcontext.gregs[libc::REG_RIP as usize] };
        let tick = TICK.load(Ordering::Acquire);
        let _ = SIGNALLED.try_with(|s| s.set((tick, pc as usize)));
    }

    /// SIGPROF, with its handler installed.
    pub(super) fn install() -> Option<i32> {
        static INSTALLED: OnceLock<bool> = OnceLock::new();
        // SAFETY: the handler only reads an atomic and the context and
        // writes a thread-local cell. SA_RESTART resumes system calls.
        let ok = *INSTALLED.get_or_init(|| unsafe {
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = on_sample as *const () as usize;
            action.sa_flags = libc::SA_SIGINFO | libc::SA_RESTART;
            libc::sigemptyset(&mut action.sa_mask);
            libc::sigaction(libc::SIGPROF, &action, std::ptr::null_mut()) == 0
        });
        ok.then_some(libc::SIGPROF)
    }
}

#[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
mod signal {
    pub(super) fn install() -> Option<i32> {
        None
    }
}

fn fixnum(word: usize) -> Option<usize> {
    (word & 1 == 0).then_some(word >> 1).filter(|&n| (n as isize) >= 0)
}

/// A finished sleep. With other threads running, the sampler's sleep is
/// deferred to its next park, as blocking POSIX calls are (posix.rs), so
/// collections need not wait for it. The caller yields and asks again.
struct Slept;

fn render(rec: &Recorder) -> String {
    let mut out = String::new();
    let elapsed = rec
        .elapsed
        .unwrap_or_else(|| rec.started.elapsed().as_micros() as u64);
    let signed = |n: u32| if n == NONE { -1 } else if n == RUNTIME { -2 } else { i64::from(n) };
    let _ = write!(
        out,
        "(:version 1 :elapsed {elapsed} :requests {} :dropped {} :failed {} :functions #(",
        rec.requests, rec.dropped, rec.failed
    );
    for f in &rec.functions {
        let (start, len) = (f.name.0 as usize, f.name.1 as usize);
        out.push_str("(\"");
        for c in rec.names[start..start + len].chars() {
            if c == '"' || c == '\\' {
                out.push('\\');
            }
            out.push(c);
        }
        let _ = write!(out, "\" {} {} {})", f.definition, f.revision, f.tier);
    }
    out.push_str(") :nodes #(");
    for &(parent, function) in &rec.nodes {
        let _ = write!(out, "{} {} ", signed(parent), function);
    }
    out.push_str(") :samples #(");
    for s in &rec.samples {
        let _ = write!(
            out,
            "{} {} {} {} {} {} ",
            s.time,
            s.thread,
            signed(s.node),
            signed(s.observed),
            s.tier,
            u8::from(s.truncated)
        );
    }
    out.push_str("))");
    out
}

/// EGCL-PRIM:FOREIGN-OPERATION 23. See the table above.
pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let truth = |exec: &Execution, b: bool| if b { 2 } else { exec.nil };
    let Some((&op, args)) = args.split_first() else {
        exec.pending = exec.type_error;
        return 0;
    };
    match (fixnum(op), args) {
        (Some(0), &[samples, depth, observe]) => {
            let (Some(samples), Some(depth)) = (fixnum(samples), fixnum(depth)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let mut guard = RECORDER.lock().unwrap_or_else(|e| e.into_inner());
            if ACTIVE.load(Ordering::Acquire) {
                return exec.nil;
            }
            let samples = samples.clamp(1, SAMPLE_LIMIT);
            let depth = depth.clamp(1, DEPTH_LIMIT);
            let Some(rec) = Recorder::new(samples, depth, observe != exec.nil) else {
                exec.pending = exec.storage_error;
                return 0;
            };
            *guard = Some(rec);
            ACTIVE.store(true, Ordering::Release);
            2
        }
        (Some(1), &[id]) => {
            let Some(id) = fixnum(id) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let mut guard = RECORDER.lock().unwrap_or_else(|e| e.into_inner());
            match guard.as_mut() {
                Some(rec) if rec.selected.len() < rec.selected.capacity() => {
                    rec.selected.push(id);
                    2
                }
                _ => exec.nil,
            }
        }
        (Some(2), &[]) => {
            if !ACTIVE.load(Ordering::Acquire) {
                return exec.nil;
            }
            let (selected, observe) = {
                let guard = RECORDER.lock().unwrap_or_else(|e| e.into_inner());
                let Some(rec) = guard.as_ref() else {
                    return exec.nil;
                };
                let mut selected = [0usize; 256];
                let n = rec.selected.len();
                selected[..n].copy_from_slice(&rec.selected);
                ((selected, n), rec.observe)
            };
            let tick = TICK.fetch_add(1, Ordering::AcqRel).wrapping_add(1).max(1);
            let signal = if observe { signal::install() } else { None };
            let asked = unsafe {
                super::team::request_samples(exec, tick, &selected.0[..selected.1], signal)
            };
            if let Some(rec) = RECORDER.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
                rec.requests += asked;
            }
            asked << 1
        }
        (Some(3), &[micros]) => {
            let Some(micros) = fixnum(micros) else {
                exec.pending = exec.type_error;
                return 0;
            };
            if unsafe { super::team::take_native_result::<Slept>(exec) }.is_some() {
                return 2;
            }
            let sleep = move || {
                std::thread::sleep(std::time::Duration::from_micros(micros as u64));
                Slept
            };
            match unsafe { super::team::defer_native(exec, Box::new(sleep)) } {
                None => (-65538isize << 1) as usize,
                Some(job) => {
                    job();
                    2
                }
            }
        }
        (Some(4), &[]) => {
            let mut guard = RECORDER.lock().unwrap_or_else(|e| e.into_inner());
            let was = ACTIVE.swap(false, Ordering::AcqRel);
            if let Some(rec) = guard.as_mut()
                && rec.elapsed.is_none()
            {
                rec.elapsed = Some(rec.started.elapsed().as_micros() as u64);
            }
            truth(exec, was)
        }
        (Some(5), &[]) => {
            let text = {
                let mut guard = RECORDER.lock().unwrap_or_else(|e| e.into_inner());
                if ACTIVE.load(Ordering::Acquire) {
                    return exec.nil;
                }
                match guard.take() {
                    Some(rec) => render(&rec),
                    None => return exec.nil,
                }
            };
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            let result = heap.string(&text);
            let due = heap.objects.due();
            super::allocation_result(exec, result, due)
        }
        (Some(6), &[]) => truth(exec, ACTIVE.load(Ordering::Acquire)),
        (Some(7), &[]) => exec.thread_id << 1,
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// lisp/profile.lisp reads the rendering with the standard reader.
    #[test]
    fn render_escapes_names_and_marks_missing_references() {
        let mut rec = Recorder::new(4, 4, false).unwrap();
        rec.names.push_str("A\"B\\C");
        rec.functions.push(Function { name: (0, 5), definition: 3, revision: 1, tier: 2 });
        rec.nodes.push((NONE, 0));
        rec.samples.push(Sample { time: 7, thread: 0, node: 0, observed: RUNTIME, tier: 2, truncated: true });
        rec.elapsed = Some(9);
        assert_eq!(
            render(&rec),
            "(:version 1 :elapsed 9 :requests 0 :dropped 0 :failed 0 :functions #((\"A\\\"B\\\\C\" 3 1 2)) \
             :nodes #(-1 0 ) :samples #(7 0 0 -2 2 1 ))"
        );
    }
}
