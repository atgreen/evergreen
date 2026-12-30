// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A dump never stops the world. Copy the roster once, then each running
//! execution can publish its own stack at a mapped poll. Only owned Rust
//! data crosses to the reporter, never Lisp objects or borrowed code.
pub(in crate::code) mod report;
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::super::{Body, Window};
use super::*;
use std::fmt::Write;
use std::sync::{OnceLock, Weak};
use std::time::Duration;

pub(super) const DEPTH: usize = 16;
const FIBERS: usize = 8;
const DEADLINE: Duration = Duration::from_millis(150);
static ENABLED: AtomicBool = AtomicBool::new(false);
static TEAMS: Mutex<Vec<Weak<Mutex<State>>>> = Mutex::new(Vec::new());

pub(super) fn register(team: &Arc<Mutex<State>>) {
    if ENABLED.load(Ordering::Relaxed) {
        let mut list = TEAMS.lock().unwrap();
        list.retain(|t| t.strong_count() != 0);
        if !list.iter().any(|t| t.as_ptr() == Arc::as_ptr(team)) {
            list.push(Arc::downgrade(team));
        }
    }
}

fn label(text: &str) -> String {
    text.chars()
        .take(96)
        .map(|c| if c.is_control() { '?' } else { c })
        .collect()
}

#[derive(Clone)]
struct Frame {
    name: String,
    tier: u8,
    definition: u32,
}
type Stack = Arc<[Frame]>;
type Reply = OnceLock<Stack>;

#[derive(Default)]
pub(super) struct Slot {
    name: Option<Arc<str>>,
    pub(super) parked: Vec<usize>,
    reply: Weak<Reply>,
    request: Option<Box<Snapshot>>,
}

impl Slot {
    pub(super) fn new(exec: &Execution, word: usize) -> Self {
        use crate::data::PackedString;
        // MAKE-THREAD holds the heap lock. Save the creation name, never
        // dereference a moving string from the coordinator.
        let name = if word == exec.nil {
            None
        } else {
            let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
            let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
            heap.string_value(word)
                .or_else(|| {
                    literals
                        .iter()
                        .find(|s| s.tagged() == word)
                        .map(PackedString::text)
                })
                .map(|s| Arc::from(label(&s)))
        };
        Self {
            name,
            ..Self::default()
        }
    }
}

impl Frame {
    fn from_body(body: &Body) -> Self {
        Self {
            name: label(body.name.as_deref().unwrap_or("<lambda>")),
            tier: if body.specialized || body.precompiled_t2 {
                2
            } else {
                1
            },
            definition: body.metadata.definition,
        }
    }
}

fn symbolize(ctx: &PollContext<'_>, pcs: &[usize]) -> Stack {
    pcs.iter()
        .take(DEPTH)
        .filter_map(|&pc| super::super::sampler::body_at(ctx, pc))
        .map(|(_, body)| Frame::from_body(body))
        .collect()
}

// Code is indexed by address until retirement. A dump
// may outlive the window, so retain only owned labels and scalar bounds.
// No reporter reads a PollContext, executable memory or moving Lisp data.
type Ranges = BTreeMap<usize, (usize, Frame)>;

#[derive(Clone, Default)]
pub(in crate::code) struct Symbols(Option<Arc<Mutex<Ranges>>>);

impl Symbols {
    pub(in crate::code) fn publish(&self, base: usize, body: &Body) {
        if let Some(index) = &self.0 {
            index
                .lock()
                .unwrap()
                .insert(base + body.start, (body.len, Frame::from_body(body)));
        }
    }

    pub(in crate::code) fn retire(&self, address: usize) {
        if let Some(index) = &self.0 {
            index.lock().unwrap().remove(&address);
        }
    }

    fn resolve(&self, pcs: &[usize]) -> Option<Stack> {
        let ranges = self.0.as_ref()?.lock().unwrap();
        Some(
            pcs.iter()
                .filter_map(|&pc| {
                    let (&start, (len, frame)) = ranges.range(..=pc).next_back()?;
                    // Return PCs can point one byte beyond the last instruction.
                    (pc - start <= *len).then(|| frame.clone())
                })
                .collect(),
        )
    }
}

impl Window {
    // Build once, when a native reporter is enabled. Helpers and live
    // promotions add new ranges before publishing their callables.
    pub(in crate::code) fn prepare_dump_symbols(&mut self) {
        if self.dump_symbols.0.is_some() || !ENABLED.load(Ordering::Relaxed) {
            return;
        }
        let mut ranges = Ranges::new();
        let mut add = |window: &Window| {
            let base = window.base.as_ptr().addr();
            for body in window.bodies.iter().filter(|b| b.len != 0) {
                ranges.insert(base + body.start, (body.len, Frame::from_body(body)));
            }
        };
        add(self);
        if let Some(arena) = &self.helpers {
            add(&arena.code);
        }
        self.dump_symbols = Symbols(Some(Arc::new(Mutex::new(ranges))));
        if let Some(arena) = &mut self.helpers {
            arena.code.dump_symbols = self.dump_symbols.clone();
        }
    }
}

pub(in crate::code) unsafe fn answer(exec: &Execution, fp: usize, pc: usize) {
    let Some(team) = (unsafe { exec.team.cast::<Team>().as_ref() }) else {
        return;
    };
    let reply = {
        let mut state = team.state.lock().unwrap();
        let Some(r) = state.threads.get_mut(&exec.thread_id) else {
            return;
        };
        std::mem::take(&mut r.dump.reply).upgrade()
    };
    let Some(reply) = reply else { return };
    let Some(ctx) = (unsafe { exec.context.cast::<PollContext>().as_ref() }) else {
        return;
    };
    let registry = ctx
        .registry
        .iter()
        .copied()
        .chain(ctx.helpers.iter().flat_map(|a| a.ranges()))
        .chain(ctx.live.iter().flat_map(super::super::live::Live::ranges));
    let lookup = |pc| {
        crate::walk::sorted_lookup(&ctx.registry, pc)
            .or_else(|| ctx.helpers.as_deref().and_then(|a| a.lookup(pc)))
            .or_else(|| ctx.live.as_ref().and_then(|l| l.lookup(pc)))
    };
    let mut pcs = Vec::new();
    let walked = unsafe {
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
                if pcs.len() < DEPTH {
                    pcs.push(pc);
                }
            },
            |_| {},
        )
    };
    if walked.is_ok() {
        let _ = reply.set(symbolize(ctx, &pcs));
    }
}

#[derive(Clone, Copy)]
pub(super) struct Wait {
    pub(super) since: u64,
    pub(super) timed: bool,
    pub(super) join: Option<usize>,
}

#[derive(Clone, Copy)]
struct Evidence {
    wait: Wait,
    queue: Option<usize>,
    target: Option<usize>,
}

struct Row {
    id: usize,
    carrier: Option<usize>,
    name: Option<Arc<str>>,
    state: ThreadState,
    wait: &'static str,
    pcs: Vec<usize>,
    current: Option<Arc<Reply>>,
}

impl Row {
    fn stack(
        &self,
        ctx: Option<&PollContext<'_>>,
        symbols: &Symbols,
    ) -> (&'static str, Option<Stack>) {
        if let Some(reply) = &self.current {
            ("current", reply.get().cloned())
        } else {
            (
                "saved",
                symbols
                    .resolve(&self.pcs)
                    .or_else(|| ctx.map(|ctx| symbolize(ctx, &self.pcs))),
            )
        }
    }
}

struct Snapshot {
    symbols: Symbols,
    scheduler: [usize; 4],
    deadline: Instant,
    rows: Vec<Row>,
    waits: BTreeMap<usize, Evidence>,
    at: u64,
    groups: BTreeMap<(usize, &'static str), usize>,
}

impl Snapshot {
    fn begin(state: &mut State, deadline: Instant) -> Self {
        let mut snapshot = Self {
            symbols: state.symbols.clone(),
            deadline,
            rows: Vec::new(),
            scheduler: [
                0,
                0,
                state.carriers.values().map(|c| c.ready.len()).sum(),
                state.carriers.values().map(|c| c.timers.len()).sum(),
            ],
            groups: BTreeMap::new(),
            waits: BTreeMap::new(),
            at: micros(),
        };
        let mut examples = 0;
        for (&id, r) in &mut state.threads {
            if r.state == ThreadState::Exited {
                continue;
            }
            snapshot.scheduler[usize::from(r.carrier.is_some())] += 1;
            // Take all graph edges in the same locked roster, even for
            // fibers beyond the example limit. Never combine poll replies
            // from different times to infer a cycle.
            let wait = if let Some(w) = r.wait.filter(|_| {
                r.state == ThreadState::Parked
                    && !state.closing
                    && r.wake_at > snapshot.at
                    && r.interrupts.is_empty()
            }) {
                let queue = r.mutex.and_then(|word| state.mutex_waiters.get(&word));
                let target = queue.and_then(|q| q.owner).or(w.join);
                snapshot.waits.insert(
                    id,
                    Evidence {
                        wait: w,
                        queue: queue.map(|q| q.serial),
                        target,
                    },
                );
                if queue.is_some() {
                    "mutex"
                } else if w.join.is_some() {
                    "join"
                } else {
                    "condition"
                }
            } else if r.mutex.is_some() {
                "mutex"
            } else if state.event_waiters.contains(&id) {
                "event"
            } else if r.wake_at != 0 {
                "timer"
            } else if r.state == ThreadState::Native {
                "native"
            } else {
                "-"
            };
            if let Some(carrier) = r.carrier {
                let status = match r.state {
                    ThreadState::InLisp => "running",
                    ThreadState::Native => "pinned",
                    ThreadState::New => "new",
                    _ if wait != "-" => "waiting",
                    _ => "parked",
                };
                *snapshot.groups.entry((carrier, status)).or_default() += 1;
                if examples >= FIBERS {
                    continue;
                }
                examples += 1;
            }
            let mut row = Row {
                id,
                carrier: r.carrier,
                name: r.dump.name.clone(),
                state: r.state,
                wait,
                pcs: Vec::new(),
                current: None,
            };
            if r.state == ThreadState::InLisp && r.exec != 0 {
                let reply = r.dump.reply.upgrade().unwrap_or_default();
                r.dump.reply = Arc::downgrade(&reply);
                row.current = Some(reply);
                // As in State::arm_others, the state lock pins EXEC until
                // the request is armed. Never follow it after unlocking.
                let target = r.exec as *mut Execution;
                unsafe {
                    (*target).stack_request.dump();
                    std::ptr::write_volatile(&raw mut (*target).poll, Some(super::super::poll));
                    std::ptr::write_volatile(&raw mut (*target).poll_requested, true);
                }
            } else if matches!(r.state, ThreadState::Native | ThreadState::Parked) {
                // Resumption takes this same lock. Detach only the PCs
                // we will report, then resolve them after releasing it.
                let frames = if r.carrier.is_some() {
                    &r.frames
                } else {
                    &r.dump.parked
                };
                row.pcs.extend(frames.iter().take(DEPTH));
            }
            snapshot.rows.push(row);
        }
        snapshot
    }

    fn chains(&self, out: &mut String) {
        // One outgoing edge per waiter. An unbounded wait can still
        // be interrupted, so qualify even a closed, fully observed cycle.
        let mut visited = BTreeSet::new();
        let mut shown = 0;
        for &start in self.waits.keys() {
            if visited.contains(&start) {
                continue;
            }
            let mut path = Vec::new();
            let mut id = start;
            while let Some(edge) = self.waits.get(&id) {
                let Some(target) = edge.target else { break };
                if !visited.insert(id) {
                    break;
                }
                path.push(id);
                id = target;
            }
            if path.is_empty() {
                continue;
            }
            let cycle = path
                .iter()
                .position(|&node| node == id)
                .filter(|&i| path[i..].iter().all(|node| !self.waits[node].wait.timed));
            if shown >= 16 && cycle.is_none() {
                continue;
            }
            if shown >= 32 {
                out.push_str("Additional chains omitted\n");
                break;
            }
            shown += 1;
            if let Some(i) = cycle {
                out.push_str("Probable wait cycle ");
                path.drain(..i);
            } else {
                out.push_str("Wait chain ");
            }
            for node in path.iter().take(32) {
                let _ = write!(out, "#{} -> ", node >> 1);
            }
            if path.len() > 32 {
                out.push_str("...\n");
            } else {
                let _ = writeln!(out, "#{}", id >> 1);
            }
        }
    }

    fn ready(&self) -> bool {
        Instant::now() >= self.deadline
            || self
                .rows
                .iter()
                .filter_map(|r| r.current.as_ref())
                .all(|r| r.get().is_some())
    }

    fn render(&self, ctx: Option<&PollContext<'_>>, redacted: bool) -> String {
        let mut out = String::from("EGCL thread dump\n");
        for ((owner, state), count) in &self.groups {
            let _ = writeln!(out, "Fibers carrier=#{} {state}={count}", owner >> 1);
        }
        for row in &self.rows {
            if redacted && out.len() > 56 * 1024 {
                out.push_str("Additional executions omitted\n");
                break;
            }
            let kind = if row.carrier.is_some() {
                "Fiber"
            } else {
                "Thread"
            };
            let name = row.name.as_deref().unwrap_or(if row.id == 0 {
                "main thread"
            } else {
                "<unnamed>"
            });
            let name = if redacted { "<redacted>" } else { name };
            let _ = write!(
                out,
                "{kind} #{} {name} {:?} wait={}",
                row.id >> 1,
                row.state,
                row.wait
            );
            if let Some(edge) = self.waits.get(&row.id) {
                let _ = write!(
                    out,
                    " elapsed-us={} timeout={}",
                    self.at.saturating_sub(edge.wait.since),
                    if edge.wait.timed { "yes" } else { "no" }
                );
                if let Some(queue) = edge.queue {
                    let _ = write!(out, " queue=#{queue}");
                    match edge.target {
                        Some(owner) => {
                            let _ = write!(out, " observed-owner=#{}", owner >> 1);
                        }
                        None => out.push_str(" owner=unknown"),
                    }
                } else if let Some(join) = edge.target {
                    let _ = write!(out, " target=#{}", join >> 1);
                }
            }
            if let Some(carrier) = row.carrier {
                let _ = write!(out, " carrier=#{}", carrier >> 1);
            }
            let (source, frames) = row.stack(ctx, &self.symbols);
            if let Some(stack) = frames.filter(|s| !s.is_empty()) {
                let _ = writeln!(out, " {source}");
                for f in stack.iter() {
                    if redacted {
                        let _ = writeln!(out, "  [T{}] definition #{}", f.tier, f.definition);
                    } else {
                        let _ = writeln!(out, "  [T{}] {}", f.tier, f.name);
                    }
                }
            } else {
                out.push_str(" stack unavailable\n");
            }
        }
        self.chains(&mut out);
        if redacted && out.len() > 64 * 1024 - 64 {
            // The redacted form contains ASCII identifiers and numbers only.
            out.truncate(64 * 1024 - 64);
            out.push_str("\nAdditional chains omitted\n");
        }
        out.push_str("End EGCL thread dump\n");
        out
    }
}

pub(super) fn cancel(team: &Team, id: usize) {
    // A nonlocal Lisp exit must not leave ACTIVE permanently set.
    let request = team
        .state
        .lock()
        .unwrap()
        .threads
        .get_mut(&id)
        .unwrap()
        .dump
        .request
        .take();
    drop(request);
}

pub(super) fn operation(team: &Team, exec: &mut Execution, args: &[usize]) -> usize {
    let mut state = team.state.lock().unwrap();
    let id = exec.thread_id;
    if args[0] == thread_op::START_DUMP {
        let snapshot = Snapshot::begin(&mut state, Instant::now() + DEADLINE);
        state.threads.get_mut(&id).unwrap().dump.request = Some(Box::new(snapshot));
        return exec.nil;
    }
    let slot = &mut state.threads.get_mut(&id).unwrap().dump.request;
    if slot.as_ref().is_some_and(|s| !s.ready()) {
        return exec.nil;
    }
    let request = slot.take();
    drop(state);
    let ctx = unsafe { exec.context.cast::<PollContext>().as_ref() };
    let out = if let &[thread_op::READ_JSON, kind, mut names] = args {
        let (condition, restarts) = {
            let _guard = team.lock_heap();
            let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
            let mut restarts = Vec::new();
            for _ in 0..16 {
                if names == exec.nil {
                    break;
                }
                let Some((name, tail)) = heap.fields_unlocked(names) else {
                    break;
                };
                if let Some(text) = heap.string_value(name) {
                    restarts.push(text);
                }
                names = tail;
            }
            (heap.string_value(kind), restarts)
        };
        report::json(request.as_deref(), ctx, condition.as_deref(), &restarts)
    } else {
        request.map_or_else(|| "Dump interrupted\n".into(), |s| s.render(ctx, false))
    };
    let _guard = team.lock_heap();
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    super::super::allocation_result(exec, heap.string(&out), heap.objects.due())
}

#[cfg(unix)]
fn requests() -> (Vec<Snapshot>, String) {
    let deadline = Instant::now() + DEADLINE;
    let mut requests = Vec::new();
    let mut out = String::new();
    let teams = TEAMS.lock().unwrap().clone();
    for weak in teams {
        let Some(team) = weak.upgrade() else { continue };
        match team.try_lock() {
            Ok(mut state) if state.threads.get(&0).is_some_and(|r| r.exec != 0) => {
                requests.push(Snapshot::begin(&mut state, deadline))
            }
            Err(_) => out.push_str("EGCL thread dump: team busy, stacks unavailable\n"),
            _ => {}
        }
    }
    while !requests.iter().all(Snapshot::ready) {
        thread::sleep(Duration::from_millis(1));
    }
    (requests, out)
}

#[cfg(unix)]
fn collect() -> String {
    let (requests, mut out) = requests();
    for snapshot in requests {
        out.push_str(&snapshot.render(None, false));
    }
    if out.is_empty() {
        out.push_str("EGCL thread dump: no active Lisp team\n");
    }
    out
}

#[cfg(unix)]
static NOTIFY: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(-1);

#[cfg(unix)]
extern "C" fn notify(_: libc::c_int) {
    unsafe {
        #[cfg(target_os = "linux")]
        let errno = libc::__errno_location();
        #[cfg(target_os = "android")]
        let errno = libc::__errno();
        #[cfg(target_os = "macos")]
        let errno = libc::__error();
        let saved = *errno;
        libc::write(NOTIFY.load(Ordering::Relaxed), b"D".as_ptr().cast(), 1);
        *errno = saved;
    }
}

/// Called by the standalone CLI before entering raw terminal mode.
#[cfg(unix)]
pub fn start_diagnostics() -> std::io::Result<()> {
    use super::super::flight;
    use std::io::{Read, Write};
    use std::os::fd::{AsFd, IntoRawFd};
    use std::os::unix::net::UnixStream;
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    report::start()?;
    let timeout = flight::configure();
    let signal = std::env::var_os("EGCL_SIGQUIT").as_deref() == Some("1".as_ref());
    if timeout.is_none() && !signal {
        return Ok(());
    }
    let mut action: libc::sigaction = unsafe { std::mem::zeroed() };
    if unsafe { libc::sigaction(libc::SIGQUIT, std::ptr::null(), &mut action) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    let signal = signal && action.sa_sigaction == libc::SIG_DFL;
    if timeout.is_none() && !signal {
        return Ok(());
    }

    // A full stderr pipe can occupy exactly one writer. No runtime lock
    // is held and no further reports accumulate behind that writer.
    let mut output = std::fs::File::from(std::io::stderr().as_fd().try_clone_to_owned()?);
    let (tx, rx) = std::sync::mpsc::sync_channel::<String>(1);
    thread::Builder::new()
        .name("egcl-dump-writer".into())
        .spawn(move || {
            for report in rx {
                let _ = output.write_all(report.as_bytes());
            }
        })?;
    ENABLED.store(true, Ordering::Release);
    if let Some(interval) = timeout {
        let writer = tx.clone();
        thread::Builder::new()
            .name("egcl-watchdog".into())
            .spawn(move || {
                let interval =
                    interval.clamp(Duration::from_millis(10), Duration::from_millis(250));
                loop {
                    thread::sleep(interval);
                    if flight::expired() {
                        let _ = writer.try_send(format!("EGCL watchdog expired\n{}", collect()));
                    }
                }
            })?;
    }
    if !signal {
        return Ok(());
    }
    let (mut receiver, sender) = UnixStream::pair()?;
    sender.set_nonblocking(true)?;
    thread::Builder::new()
        .name("egcl-dump".into())
        .spawn(move || {
            let mut buf = [0; 4096];
            loop {
                match receiver.read(&mut buf) {
                    Ok(0) => break,
                    Ok(_) => {
                        let _ = tx.try_send(collect());
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                    Err(_) => break,
                }
            }
        })?;
    // Process lifetime, like the handler. Both descriptors are CLOEXEC.
    NOTIFY.store(sender.into_raw_fd(), Ordering::Release);
    action.sa_sigaction = notify as *const () as usize;
    action.sa_flags = libc::SA_RESTART;
    unsafe { libc::sigemptyset(&mut action.sa_mask) };
    if unsafe { libc::sigaction(libc::SIGQUIT, &action, std::ptr::null_mut()) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

/// MEMORY-SNAPSHOT. The caller holds the heap lock in a parallel window.
/// No collection or Lisp call is needed to take the measurements.
pub(super) fn memory(team: &Team, exec: &mut Execution, histogram: bool) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    if !exec.parallel {
        heap.advance(exec.cons_next);
    }
    let mut values = Vec::from(heap.memory_summary());
    // Reset at host entry and on code retirement. Account each new
    // body once between resets.
    let mut sizes = team.state.lock().unwrap().code_sizes;
    if let Some(ctx) = unsafe { exec.context.cast::<PollContext>().as_ref() } {
        sizes.add(0, ctx.bodies.iter());
        if let Some(helpers) = ctx.helpers.as_ref() {
            sizes.add(1, helpers.code.bodies.iter());
        }
        if let Some(live) = ctx.live.as_ref() {
            sizes.add(2, live.installed.iter().map(|(b, _)| b));
        }
    }
    values.extend([sizes.text, sizes.metadata, sizes.counts.iter().sum()]);
    let mut stacks = [0; 4];
    {
        let mut state = team.state.lock().unwrap();
        state.code_sizes = sizes;
        for r in state.threads.values() {
            if r.stack_bytes != 0 && r.state != ThreadState::Exited {
                let i = usize::from(r.carrier.is_some());
                stacks[i] += r.stack_bytes;
                stacks[i + 2] += 1;
            }
        }
    }
    values.extend(stacks);
    if histogram {
        values.extend(heap.old_histogram());
    }
    let result = heap.objects.vector(values.into_iter().map(|v| v << 1));
    super::super::allocation_result(exec, result, heap.objects.due())
}

#[derive(Clone, Copy, Default)]
pub(super) struct CodeSizes {
    counts: [usize; 3],
    scanned: [usize; 3],
    text: usize,
    metadata: usize,
}

impl CodeSizes {
    fn add<'a>(
        &mut self,
        index: usize,
        bodies: impl ExactSizeIterator<Item = &'a super::super::Body>,
    ) {
        let previous = std::mem::replace(&mut self.scanned[index], bodies.len());
        for b in bodies.skip(previous) {
            // Retain the cost of vacant descriptors in the metadata total.
            self.counts[index] += usize::from(b.len != 0);
            let m = &b.metadata;
            self.text += b.len;
            self.metadata += size_of_val(b)
                + size_of_val(&*b.callable)
                + b.name.as_ref().map_or(0, String::len)
                + size_of_val(&*m.inline_polls)
                + size_of_val(&*m.checkpoints)
                + size_of_val(&*m.osr_entries)
                + size_of_val(&*m.osr_sources)
                + size_of_val(&*m.returns)
                + size_of_val(&*m.return_masks)
                + size_of_val(&*m.polls)
                + size_of_val(&*m.poll_masks)
                + size_of_val(&*m.resumes);
        }
    }
}

pub(super) fn retention(team: &Team, exec: &mut Execution, args: &[usize]) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let result = if std::env::var("EGCL_RETAINING_PATHS").as_deref() != Ok("1") {
        "Disabled (set EGCL_RETAINING_PATHS=1)".to_string()
    } else if team.busy() || exec.parallel || !exec.boundary.is_null() || exec.context.is_null() {
        "Inspection requires a quiescent single-threaded window".to_string()
    } else {
        heap.advance(exec.cons_next);
        let target = args[1];
        let limit = (args[2] >> 1).min(250_000);
        if args.len() == 4 {
            heap.retaining_path(target, std::iter::once(("special", 0, args[3])), limit)
        } else {
            // Deliberately exclude the inspector's stack, packet and
            // argument slots. They include the very object being queried.
            let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
            let ctx = unsafe { &*exec.context.cast::<PollContext>() };
            let globals = chain.inspection_roots();
            let closures = ctx
                .closure_bindings
                .iter()
                .filter(|(slot, entry)| ctx.epochs[**slot as usize].get() == entry.epoch)
                .flat_map(|(&slot, entry)| {
                    [
                        (
                            "function",
                            slot as usize,
                            ctx.bindings[slot as usize].load(Ordering::Acquire),
                        ),
                        ("closure-cache", slot as usize, entry.original),
                    ]
                });
            let literals = unsafe { &*ctx.literal_roots }
                .iter()
                .enumerate()
                .map(|(i, &v)| ("literal", i, v));
            let helpers = ctx
                .helpers
                .iter()
                .flat_map(|a| a.gc_roots())
                .enumerate()
                .map(|(i, v)| ("helper-cache", i, v.load(Ordering::Relaxed)));
            let external = ctx
                .external
                .iter()
                .enumerate()
                .map(|(i, &v)| ("external", i, v));
            heap.retaining_path(
                target,
                globals
                    .chain(closures)
                    .chain(literals)
                    .chain(helpers)
                    .chain(external),
                limit,
            )
        }
    };
    super::super::allocation_result(exec, heap.string(&result), heap.objects.due())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parked_pcs_survive_resumption_and_window_teardown() {
        let mut state = State::default();
        let record = Record {
            state: ThreadState::Parked,
            carrier: Some(0),
            frames: vec![0x108, 0x110, 0x111],
            ..Record::default()
        };
        state.threads.insert(2, record);
        let mut ranges = Ranges::new();
        ranges.insert(
            0x100,
            (
                16,
                Frame {
                    name: "old".into(),
                    definition: 7,
                    tier: 1,
                },
            ),
        );
        // A new version of the same definition at a different address.
        ranges.insert(
            0x200,
            (
                16,
                Frame {
                    name: "new".into(),
                    definition: 7,
                    tier: 2,
                },
            ),
        );
        state.symbols = Symbols(Some(Arc::new(Mutex::new(ranges))));

        let snapshot = Snapshot::begin(&mut state, Instant::now());
        state.resume(2).frames = vec![0x208];
        drop(state);
        let text = snapshot.render(None, false);
        assert_eq!(text.matches("[T1] old").count(), 2, "{text}");
        assert!(!text.contains("[T2]"));
        let redacted = snapshot.render(None, true);
        assert_eq!(redacted.matches("[T1] definition #7").count(), 2);
        assert!(!redacted.contains("old"));
    }
}
