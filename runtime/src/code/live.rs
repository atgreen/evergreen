// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Live promotion and OSR while a managed invocation owns the main window's registry.
//! Only its unused suffix is writable. Keep the new frame map separate
//! until the adapter returns and the registry can grow again.
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use super::*;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LiveRequest {
    pub definition: u32,
    pub revision: u32,
    pub operation: Option<u32>,
    pub epoch: u64,
}

/// A copied call profile and relocatable callee Core. No owner pointers.
pub struct LiveCallee {
    pub core: Vec<u8>,
    pub site: usize,
    pub definition: usize,
    pub hits: usize,
    pub total: usize,
}

/// EGCL_TRACE_LIVE=1 reports on standard error why a promoted body was
/// not installed. Every such exit is otherwise silent, and the body just
/// stays in T1.
pub(crate) fn trace_live(reason: std::fmt::Arguments<'_>) {
    static TRACE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    if *TRACE.get_or_init(|| std::env::var_os("EGCL_TRACE_LIVE").is_some()) {
        #[cfg(not(target_family = "wasm"))]
        eprintln!("live: {reason}");
        #[cfg(target_family = "wasm")]
        let _ = reason;
    }
}

pub trait LiveWorker {
    /// A lazy compiler is loading its image and cannot accept entry jobs yet.
    fn restoring(&self) -> bool {
        false
    }
    fn check(&mut self, request: LiveRequest, name: &str) -> Option<Vec<u8>>;
    fn check_loop(&mut self, request: LiveRequest, name: &str, _calls: u32) -> Option<Vec<u8>> {
        self.check(request, name)
    }
    /// SAMPLES reads the operand profile of the running body, once, when
    /// the worker takes the job.
    fn check_helper_loop(
        &mut self,
        _request: LiveRequest,
        _core: &[u8],
        _calls: u32,
        _samples: &dyn Fn() -> Vec<usize>,
    ) -> Option<Vec<u8>> {
        None
    }
    fn check_helper(
        &mut self,
        _retry: super::HelperRetry,
        _request: LiveRequest,
        _core: &[u8],
        _samples: &dyn Fn() -> (Vec<usize>, Vec<usize>, Vec<LiveCallee>),
    ) -> Option<Vec<u8>> {
        None
    }
    fn check_entry(&mut self, request: LiveRequest, name: &str, _heat: u32) -> Option<Vec<u8>> {
        self.check(request, name)
    }
    fn check_sized_entry(
        &mut self,
        request: LiveRequest,
        name: &str,
        heat: u32,
        _bytes: usize,
    ) -> Option<Vec<u8>> {
        self.check_entry(request, name, heat)
    }
    fn declined_entry(&mut self, name: &str, error: LoadError) {
        eprintln!("T2-declined\t{name:?}\t{error:?}");
    }
    fn admitted(&mut self, request: LiveRequest, name: &str);
    fn published(&mut self, candidate: usize, definition: u32, revision: u32, heat: u64);
}

pub(super) struct LiveTicket {
    pub owner_epoch: u64,
    pub guards: Vec<(u32, u64)>,
}

pub(super) struct Live<'a> {
    pub dump_symbols: &'a team::diagnostics::Symbols,
    pub worker: &'a mut dyn LiveWorker,
    pub base: NonNull<u8>,
    pub start: usize,
    pub symbols: usize,
    pub strings: usize,
    pub capacity: usize,
    pub literals: usize,
    pub seen_entries: std::collections::BTreeSet<usize>,
    pub installed: Vec<(Body, LiveTicket)>,
}

impl Live<'_> {
    fn has_osr(&self) -> bool {
        self.installed
            .last()
            .is_some_and(|(b, _)| !b.metadata.osr_entries.is_empty())
    }

    /// The installed body containing `pc`, by binary search: bodies are
    /// installed at increasing offsets.
    pub fn lookup(&self, pc: usize) -> Option<crate::walk::CodeRange<'_>> {
        let offset = pc.checked_sub(self.base.as_ptr().addr())?;
        let i = self.installed.partition_point(|(b, _)| b.start <= offset).checked_sub(1)?;
        let (body, _) = &self.installed[i];
        (offset - body.start <= body.len).then(|| crate::walk::CodeRange {
            start: self.base.as_ptr().addr() + body.start,
            len: body.len,
            metadata: &body.metadata,
        })
    }

    pub fn ranges(&self) -> impl Iterator<Item = crate::walk::CodeRange<'_>> + Clone {
        self.installed.iter().map(|(b, _)| crate::walk::CodeRange {
            start: self.base.as_ptr().addr() + b.start,
            len: b.len,
            metadata: &b.metadata,
        })
    }

    // The worker sees immutable linked Core. Only the window owner
    // resolves its guards to pinned callable identities and epochs.
    fn link(
        &mut self,
        obj: Verified<'_>,
        bindings: &[AtomicUsize],
        bodies: &[Body],
        epochs: &[std::cell::Cell<u64>],
        name: &str,
        epoch: u64,
    ) -> Result<usize, LoadError> {
        let id = obj.metadata.definition as usize - 1;
        let baseline = bodies.get(id).ok_or(LoadError::Stale)?;
        let guards_len = obj.patches.iter()
            .filter(|(_, d)| matches!(d, Destination::Expected(..)))
            .count() * 8;
        let bytes = obj.text.len().next_multiple_of(8) + guards_len;
        let start = self.start + super::entry_padding(bytes, id);
        let mut guards = Vec::new();
        let mut text = obj.text.to_vec();
        let code_len = text.len();
        let slots = bindings.len();
        for (pos, dest) in obj.patches {
            let target = match dest {
                Destination::Local(n) => start + n as usize,
                Destination::Slot(n)
                    if bindings
                        .get(n as usize)
                        .is_some_and(|v| v.load(Ordering::Acquire) != 0) =>
                {
                    n as usize * 8
                }
                Destination::Expected(def, slot) => {
                    let index = slot as usize;
                    let dep = bodies.get(index).ok_or(LoadError::Stale)?;
                    let ptr = std::ptr::from_ref(&*dep.callable).addr() | CALLABLE_TAG as usize;
                    let generation = epochs.get(index).ok_or(LoadError::Stale)?.get();
                    if slot.checked_add(1) != Some(def)
                        || dep.specialized
                        || dep.metadata.definition != def
                        || dep.metadata.revision != 1
                        || generation == u64::MAX
                        || bindings
                            .get(index)
                            .ok_or(LoadError::Stale)?
                            .load(Ordering::Acquire)
                            != ptr
                    {
                        return Err(LoadError::Stale);
                    }
                    guards.push((slot, generation));
                    // Seal the identity with this body, outside its PC range.
                    let offset = text.len().next_multiple_of(8);
                    text.resize(offset, 0);
                    text.extend_from_slice(&ptr.to_le_bytes());
                    start + offset
                }
                Destination::Symbol(n) if (n as usize) < self.symbols => (slots + n as usize) * 8,
                Destination::String(n) if (n as usize) < self.strings => {
                    (slots + self.symbols + n as usize) * 8
                }
                Destination::Literal(n) if (n as usize) < self.literals => {
                    (slots + self.symbols + self.capacity + n as usize) * 8
                }
                Destination::Resume(operation, Phase::Before, Some(bytes)) => {
                    if bytes != baseline.metadata.frame.tagged_end {
                        return Err(LoadError::Resume);
                    }
                    let resume = baseline
                        .metadata
                        .resumes
                        .iter()
                        .find(|r| r.operation == operation && r.phase == Phase::Before)
                        .ok_or(LoadError::Resume)?;
                    baseline.start + resume.pc as usize
                }
                _ => return Err(LoadError::Fixup),
            };
            let p = pos as usize;
            let end = (p + 8).min(code_len);
            relative_field(start + p, target, &mut text[p..end])?;
        }
        let size = text.len().next_multiple_of(protection_granule());
        if start - self.start + text.len() > size || size > WINDOW - self.start {
            return Err(LoadError::Memory);
        }
        // SAFETY: this is the page-aligned unused suffix of the pinned
        // window. No other primary-window installation can run in enter.
        let page = unsafe { self.base.as_ptr().add(self.start) };
        let dest = unsafe { self.base.as_ptr().add(start) };
        // macOS: the pages become RWX once, and only this thread's JIT
        // write protection opens for the copy.
        #[cfg(target_os = "macos")]
        unsafe {
            if mprotect(page.cast(), size, RX) != 0 {
                return Err(LoadError::Memory);
            }
            super::jit_writes(|| dest.copy_from_nonoverlapping(text.as_ptr(), text.len()));
            super::sync_text(dest, dest.add(text.len()));
        }
        #[cfg(not(target_os = "macos"))]
        unsafe {
            if mprotect(page.cast(), size, RW) != 0 {
                return Err(LoadError::Memory);
            }
            dest.copy_from_nonoverlapping(text.as_ptr(), text.len());
            super::sync_text(dest, dest.add(text.len()));
            if mprotect(page.cast(), size, RX) != 0 {
                mprotect(page.cast(), size, NONE);
                return Err(LoadError::Memory);
            }
        }
        #[cfg(windows)]
        let unwind = super::windows::FunctionTable::register(self.base, start, obj.text)?;
        let m = obj.metadata;
        self.start += size;
        let tier = if m.osr_entries.is_empty() {
            "T2"
        } else {
            "OSR"
        };
        self.installed.push((
            Body {
                #[cfg(windows)]
                _unwind: unwind,
                name: Some(name.to_owned()),
                counter: None,
                start,
                len: code_len,
                version: publication::Version::new(
                    Some(id),
                    guards
                        .iter()
                        .map(|&(slot, _)| (slot, Some(slot as usize)))
                        .collect(),
                ),
                precompiled_t2: false,
                specialized: true,
                osr_baseline: Some(id),
                revocation: None,
                callable: Box::new(Callable {
                    header: header(CALLABLE_LAYOUT, 4).unwrap(),
                    entry: AtomicUsize::new(dest.addr()),
                    environment: 0,
                    version: (u64::from(m.definition) << 32) | u64::from(m.revision),
                }),
                metadata: m,
            },
            LiveTicket {
                owner_epoch: epoch,
                guards,
            },
        ));
        self.dump_symbols
            .publish(self.base.as_ptr().addr(), &self.installed.last().unwrap().0);
        // Perf derives the PC range from the slice, so pass the sealed
        // mapping, never the temporary relocation buffer.
        // SAFETY: dest contains text.len() initialized, readable RX bytes.
        perf::publish(tier, name, unsafe {
            std::slice::from_raw_parts(dest, code_len)
        });
        Ok(dest.addr())
    }
}

// Bound the suffix per invocation. Frequent internal lookups must
// leave room for applications that become hot later in the same run.
fn room_for_entry(installed: usize, name: &str) -> bool {
    const SHARED: usize = 16;
    const RESERVED: usize = 8;
    installed < SHARED || (installed < SHARED + RESERVED && !name.starts_with("EGCL-"))
}

#[test]
fn reserve_final_entries_for_application_code() {
    assert!(room_for_entry(15, "EGCL-SEQUENCE::SCAN"));
    assert!(!room_for_entry(16, "EGCL-SEQUENCE::SCAN"));
    assert!(room_for_entry(16, "APP::SCAN"));
    assert!(room_for_entry(23, "APP::SCAN"));
    assert!(!room_for_entry(24, "APP::SCAN"));
}

// A sampled entry is a non-collecting callback. It may originate in a
// helper with an overlapping definition number, so match the pinned
// counter address as well as the definition and binding.
pub(super) fn entry(ctx: &mut PollContext<'_>, heap: &ConsSpace, counter: usize, definition: usize) -> Option<()> {
    let live = ctx.live.as_mut()?;
    if live.has_osr() {
        static TOLD: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
        if !TOLD.swap(true, Ordering::Relaxed) {
            trace_live(format_args!("entry promotion is blocked while the newest body has OSR entries"));
        }
        return None;
    }
    if counter.wrapping_sub(live.base.as_ptr().addr()) >= WINDOW {
        return ctx
            .helpers
            .as_deref_mut()?
            .live_entry(live.worker, heap, counter, definition, ctx.bodies, ctx.bindings);
    }
    let candidate = entry_candidate(ctx, counter, definition)?;
    install_entry(ctx, candidate)
}

/// Compiled T2 code for a hot entry, ready to install.
pub(super) struct EntryCandidate {
    id: usize,
    request: LiveRequest,
    bytes: Vec<u8>,
}

/// Validate a sampled entry and ask the worker for its T2 code. The
/// worker compiles in the background, so this returns the code only once
/// a later sample finds the reply ready.
pub(super) fn entry_candidate(
    ctx: &mut PollContext<'_>,
    counter: usize,
    definition: usize,
) -> Option<EntryCandidate> {
    let id = definition.checked_sub(1)?;
    let body = ctx.bodies.get(id)?;
    if body.counter?.as_ptr().addr() != counter || !installable(ctx, id) {
        return None;
    }
    let live = ctx.live.as_mut()?;
    if live.seen_entries.insert(id) {
        return None;
    }
    let meta = &body.metadata;
    let name = body.name.as_deref()?;
    let request = LiveRequest {
        definition: meta.definition,
        revision: meta.revision,
        operation: None,
        epoch: ctx.epochs.get(id)?.get(),
    };
    // SAFETY: the pinned T1 counter was matched above. No reference escapes.
    let heat = unsafe { (*body.counter?.as_ptr()).heat };
    let bytes = live
        .worker
        .check_sized_entry(request, name, heat, body.len)?;
    Some(EntryCandidate { id, request, bytes })
}

/// Whether definition slot ID can still take a live T2 entry: T1 is
/// current, its binding unchanged, and the suffix has room.
fn installable(ctx: &PollContext<'_>, id: usize) -> bool {
    let Some(live) = ctx.live.as_ref() else {
        return false;
    };
    let Some(body) = ctx.bodies.get(id) else {
        return false;
    };
    let Some(name) = body.name.as_deref() else {
        return false;
    };
    let meta = &body.metadata;
    let base = live.base.as_ptr().addr();
    // Bound the suffix per invocation. Frequent internal lookups must
    // not consume the whole budget before application code runs.
    !(live.has_osr()
        || !room_for_entry(live.installed.len(), name)
        || body.specialized
        || meta.definition as usize != id + 1
        // Future callers run the entire T2 prologue, including optional
        // defaults. Only OSR has to enter an existing activation.
        || meta.rest_start.is_some()
        || ctx.epochs.get(id).is_none_or(|e| e.get() == u64::MAX)
        || !body.version.available()
        || ctx.bindings.get(id).is_none_or(|b| {
            b.load(Ordering::Acquire)
                != (std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize)
        })
        || body.callable.entry.load(Ordering::Acquire) != base + body.start)
}

/// Link and publish a candidate. Revalidates first: another thread may
/// have redefined the function since the request. With other threads
/// running, the caller has stopped them.
pub(super) fn install_entry(ctx: &mut PollContext<'_>, candidate: EntryCandidate) -> Option<()> {
    let EntryCandidate { id, request, bytes } = candidate;
    if !installable(ctx, id) || ctx.epochs.get(id)?.get() != request.epoch {
        return None;
    }
    let body = ctx.bodies.get(id)?;
    let meta = &body.metadata;
    let name = body.name.as_deref()?;
    let live = ctx.live.as_mut()?;
    let result = crate::object::verify(&bytes).and_then(|obj| {
        let m = &obj.metadata;
        if Some(obj.target) != super::host_target()
            || m.definition != meta.definition
            || m.revision != meta.revision
            || m.arity != meta.arity
            || m.rest_start != meta.rest_start
            || !m.osr_entries.is_empty()
        {
            return Err(LoadError::Resume);
        }
        live.link(obj, ctx.bindings, ctx.bodies, ctx.epochs, name, request.epoch)
    });
    let entry = match result {
        Ok(entry) => entry,
        Err(error) => {
            live.worker.declined_entry(name, error);
            return None;
        }
    };
    // The owner has validated every dependency and registered the range.
    // Each speculative use still checks the binding in generated code.
    body.version.advance();
    body.callable.entry.store(entry, Ordering::Release);
    live.worker.admitted(request, name);
    events::record("promotion", ctx.bodies.len() + live.installed.len() - 1);
    Some(())
}

// Distance from a loop header to the verified checkpoint return.
// Keep in sync with CHECKPOINT_RETURN in the object verifiers.
const CHECKPOINT_RETURN: usize = if cfg!(target_arch = "aarch64") {
    24
} else if cfg!(target_arch = "powerpc64") {
    44
} else if cfg!(target_arch = "s390x") {
    36
} else {
    31
};

// Only import frames with no local multiple-value packets.
pub(super) fn loop_source(body: &Body, relative: usize) -> Option<&crate::osr::Entry> {
    body.metadata.osr_sources.iter()
        .find(|s| s.depth == 0 && body.start + s.pc as usize + CHECKPOINT_RETURN == relative)
}

pub(super) fn admit(ctx: &mut PollContext<'_>, fp: usize, pc: usize) -> Option<usize> {
    let live = ctx.live.as_mut()?;
    if live.has_osr() {
        return None;
    }
    let base = live.base.as_ptr().addr();
    if pc.wrapping_sub(base) >= WINDOW {
        return ctx.helpers.as_deref_mut()?.live_loop(live.worker, fp, pc);
    }
    let relative = pc.checked_sub(base)?;
    let id = ctx
        .bodies
        .partition_point(|b| b.start < relative)
        .checked_sub(1)?;
    let body = &ctx.bodies[id];
    let meta = &body.metadata;
    let name = body.name.as_deref()?;
    if body.specialized
        || relative >= body.start + body.len
        || meta.definition as usize != id + 1
        || meta.rest_start.is_some()
        || meta.arity.start() != meta.arity.end()
        || ctx.bindings.get(id)?.load(Ordering::Acquire)
            != (std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize)
        || body.callable.entry.load(Ordering::Acquire) != base + body.start
    {
        return None;
    }
    let source = loop_source(body, relative)?;
    let request = LiveRequest {
        definition: meta.definition,
        revision: meta.revision,
        operation: Some(source.operation),
        epoch: ctx.epochs.get(id)?.get(),
    };
    if request.epoch == u64::MAX {
        return None;
    }
    let bytes = if let Some(counter) = body.counter {
        // SAFETY: only the owner runs at this mapped checkpoint.
        let calls = unsafe { (*counter.as_ptr()).heat };
        live.worker.check_loop(request, name, calls)
    } else {
        // Explicit OSR checkpoints need no call profiling.
        live.worker.check(request, name)
    }?;
    let obj = crate::object::verify(&bytes).ok()?;
    let m = &obj.metadata;
    if Some(obj.target) != super::host_target()
        || m.definition != meta.definition
        || m.revision != meta.revision
        || m.arity != meta.arity
        || m.rest_start != meta.rest_start
        || !recovery::import_fits(fp, m.frame.size)
    {
        return None;
    }
    let entry = m.osr_entries.iter().find(|e| {
        e.operation == source.operation && e.depth == source.depth && e.homes == source.homes
    })?;
    let pc = entry.pc as usize;
    let start = match live.link(
        obj,
        ctx.bindings,
        ctx.bodies,
        ctx.epochs,
        name,
        request.epoch,
    ) {
        Ok(start) => start,
        Err(error) => {
            eprintln!("OSR-declined\t{name:?}\t{error:?}");
            return None;
        }
    };
    live.worker.admitted(request, name);
    events::record("osr", id);
    Some(start + pc)
}
