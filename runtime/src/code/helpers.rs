// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Install target-emitted T1 helpers without mutating the active body's
//! metadata or borrowing the running compiler's Window a second time.
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::*;
use crate::walk::CodeRange;
pub(super) mod trace;

// The worker uses this private import for a second named call. Its
// definition-zero guard is distinct from primary-image reader guards.
const NESTED_HELPER_IMPORT: u32 = 0x8000_0000;

// A FASL preflights and installs its objects in the same order. Keep
// only a bounded prefix. No borrowed text, heap addresses or pool values
// survive an intervening poll. Nested loads may displace the entire queue.
#[derive(Default)]
struct Preflight {
    pending: std::collections::VecDeque<Checked>,
    // Past the snapshot limit keep only offset hints. They confer no
    // validation and cannot retain any part of the source vector.
    spans: std::collections::VecDeque<std::ops::Range<usize>>,
    bytes: usize,
    end: usize,
}

struct Checked {
    start: usize,
    snapshot: Box<[u8]>,
    text_len: usize,
    metadata: Metadata,
    patches: Vec<(u32, Destination)>,
    target: crate::verify::Target,
}

impl Preflight {
    fn check(&mut self, start: usize, bytes: &[u8]) -> bool {
        let Ok(obj) = crate::object::verify(bytes) else {
            *self = Self::default();
            return false;
        };
        if start < self.end || self.end == 0 {
            self.pending.clear();
            self.spans.clear();
            self.bytes = 0;
        }
        self.end = start + bytes.len();
        // Record counts (and thus decoded storage) are bounded by the
        // serialized size. Charge skipped objects too, to keep FIFO order.
        self.bytes = self.bytes.saturating_add(bytes.len());
        if self.bytes <= 3 * 1024 * 1024 {
            if self.pending.len() < 256 {
                self.remember(start, bytes, obj);
            } else if cfg!(all(target_os = "linux", target_arch = "x86_64"))
                && self.spans.len() < 65_536
            {
                self.spans.push_back(start..self.end);
            }
        }
        true
    }

    fn remember(&mut self, start: usize, bytes: &[u8], obj: Verified<'_>) {
        self.pending.push_back(Checked {
            start,
            snapshot: bytes.into(),
            text_len: obj.text.len(),
            metadata: obj.metadata,
            patches: obj.patches,
            target: obj.target,
        });
    }

    fn refill(&mut self, start: usize, data: &[u8]) {
        if !self.pending.is_empty() || self.spans.front().map(|s| s.start) != Some(start) {
            return;
        }
        while self.pending.len() < 256 {
            let Some(span) = self.spans.pop_front() else {
                break;
            };
            let at = span.start;
            let Some((bytes, obj)) = data
                .get(span)
                .and_then(|b| crate::object::verify(b).ok().map(|obj| (b, obj)))
            else {
                // Leave error reporting to the corresponding install.
                self.spans.clear();
                break;
            };
            self.remember(at, bytes, obj);
        }
    }

    fn take<'a>(&mut self, start: usize, bytes: &'a [u8]) -> Option<Verified<'a>> {
        // Load actions can compile unrelated helpers (offset zero).
        // An offset selects a candidate, never authorizes reuse.
        if self.pending.front()?.start != start {
            return None;
        }
        self.end = 0;
        let checked = self.pending.pop_front()?;
        // The octet vector is mutable. Compare header, records and text
        // before reusing anything, even if this is the same Lisp object.
        if checked.snapshot.as_ref() != bytes {
            self.pending.clear();
            self.spans.clear();
            return None;
        }
        Some(Verified {
            text: &bytes[bytes.len() - checked.text_len..],
            metadata: checked.metadata,
            patches: checked.patches,
            target: checked.target,
        })
    }
}

// Fill the unused part of a new text page with subsequent verified
// bodies. Predict only offsets, never pool values or Lisp identities.
// The installer still checks every relocated byte before taking a body.
#[derive(Clone, Copy)]
pub(super) struct Run<'a> {
    upcoming: &'a std::collections::VecDeque<Checked>,
    slots: &'a [u32],
    first: u32,
    step: u32,
}

impl Run<'_> {
    pub(super) fn follows(&self, len: usize) -> bool {
        self.upcoming.front().is_some_and(|obj| obj.text_len == len)
    }

    pub(super) fn fill(
        self,
        page: &mut [u8],
        base: usize,
        len: usize,
        mut counters: std::ops::Range<usize>,
    ) -> usize {
        let stride = len.next_multiple_of(16);
        let mut end = stride;
        for (i, obj) in self.upcoming.iter().enumerate() {
            if obj.target != crate::verify::Target::X64
                || !obj.metadata.osr_entries.is_empty()
                || obj.text_len != len
                || end + stride > page.len()
            {
                break;
            }
            let text = &mut page[end..end + len];
            text.copy_from_slice(&obj.snapshot[obj.snapshot.len() - len..]);
            let mut slots = self.slots.iter();
            let start = base + end;
            // Existing slots often repeat. Fresh slots often advance by
            // the same number per definition. An incorrect guess only
            // costs the unused tail of this page.
            for &(at, ref dest) in &obj.patches {
                let target = match *dest {
                    Destination::Local(off) => start + off as usize,
                    Destination::Profile { .. } => {
                        let counter = counters.start;
                        counters.start += size_of::<profile::Counts>();
                        if counters.start > counters.end {
                            return end;
                        }
                        counter
                    }
                    Destination::Slot(_)
                    | Destination::Symbol(_)
                    | Destination::String(_)
                    | Destination::Literal(_) => {
                        let Some(&slot) = slots.next() else {
                            return end;
                        };
                        let delta = if slot < self.first {
                            0
                        } else {
                            self.step as usize * (i + 1)
                        };
                        let target = (slot as usize + delta) * size_of::<usize>();
                        if target >= POOL_BYTES {
                            return end;
                        }
                        target
                    }
                    _ => return end,
                };
                let at = at as usize;
                if relative_field(start + at, target, &mut text[at..]).is_err() {
                    return end;
                }
            }
            end += stride;
        }
        end
    }
}

type NamedSlots = std::collections::BTreeMap<(usize, bool), u32>;

/// A helper body installed from Lisp, kept so that a saved image can link
/// it again: its object bytes, the pool slot each patch received, and the
/// pool's extent after it. Replaying the plans in order rebuilds the pool,
/// named slots included, exactly.
pub(super) struct Recorded {
    pub(super) id: usize,
    pub(super) bytes: RecordedCode,
    pub(super) slots: Vec<u32>,
    pub(super) used: u32,
}

/// What the T2 compiler needs to promote a helper body or inline it:
/// the Core it was built from. A saved image keeps it with the body, or
/// a restored program could never promote the code it was built with.
pub(super) enum SavedLive {
    /// A lifted leaf, kept only to be inlined into its owner.
    Leaf(Vec<u8>),
    /// A body promoted at its own entry, with the pool slots of its
    /// dispatch profile and state when it has a dispatcher, and the slot
    /// of every entry of its pools: (pool, index, slot).
    Input { bytes: Vec<u8>, dispatch: Option<(u32, u32)>, slots: Vec<(u32, u32, u32)> },
}

/// A recorded body's object bytes: its own, or, for a body restored from
/// an image, its place in that image's helper section, which the arena
/// retains in `saved_code` for later saves.
pub(super) enum RecordedCode {
    Owned(Vec<u8>),
    Saved(std::ops::Range<usize>),
}

/// The mapped helper section of the image this arena was restored from.
pub(super) struct SavedCode {
    pub(super) framed: std::sync::Arc<crate::heap::storage::Storage<u8>>,
    /// Each chunk’s deflated and inflated length. Empty for prelinked text.
    pub(super) table: Vec<(usize, usize)>,
}

const MAX_LIVE_CALLEE_BYTES: usize = 4096;

struct LiveDispatch {
    profile: u32,
    state: u32,
    observed: std::cell::Cell<Option<(usize, usize)>>,
}

impl LiveDispatch {
    // Mirror %OBSERVE-RECEIVER in lisp/mop.lisp. Reload both roots
    // after any collection. Only a bin and generation survive the poll.
    fn primary(&self, code: &Window, heap: &ConsSpace, callable: usize) -> Option<(usize, usize)> {
        let profile = code.slot(self.profile).ok()?.load(Ordering::Acquire);
        let state = code.slot(self.state).ok()?.load(Ordering::Acquire);
        let methods = heap.fields(state)?.0;
        let get = |i| heap.element(profile, i);
        let count = |i| {
            let word = get(i)?;
            (word & 1 == 0 && word as isize >= 0).then_some(word >> 1)
        };
        let total = count(1)?;
        if total < 256 || get(0)? != methods {
            return None;
        }
        for bin in 0..2 {
            if (count(7 + bin)? as u128) * 100 < (total as u128) * 95 {
                continue;
            }
            let line = get(11 + bin)?;
            if heap.element(line, 0)? == get(3 + bin)?
                && heap.element(line, 1)? == callable
                && heap.element(line, 3)? == methods
            {
                return Some((bin, count(13)?));
            }
        }
        None
    }
}

struct LiveInput {
    dispatch: Option<LiveDispatch>,
    leaf_only: bool,
    // Keep both generations on the owner until the caller's reply.
    path: std::cell::Cell<[Option<(usize, u64)>; 2]>,
    bytes: Vec<u8>,
    slots: std::collections::BTreeMap<(usize, u32), u32>,
}

impl LiveInput {
    fn relocate(
        &self,
        patches: &mut [(u32, Destination)],
        tagged_end: u32,
        inlined: bool,
    ) -> Option<()> {
        for (_, patch) in patches {
            let key = match *patch {
                Destination::Inline(ref target)
                    if inlined
                        && target.total as usize <= crate::abi::HOME_LIMIT as usize =>
                {
                    continue;
                }
                Destination::Local(_) => continue,
                Destination::Resume(_, Phase::Before, Some(bytes))
                    if bytes == tagged_end =>
                {
                    continue;
                }
                Destination::Slot(i) => (0, i),
                Destination::Symbol(i) => (1, i),
                Destination::String(i) => (2, i),
                Destination::Literal(i) => (3, i),
                _ => {
                    super::live::trace_live(format_args!("T2 body has a reference that cannot be relocated"));
                    return None;
                }
            };
            let Some(slot) = self.slots.get(&key) else {
                super::live::trace_live(format_args!(
                    "T2 body uses pool {} entry {}, which the T1 body never linked",
                    key.0, key.1
                ));
                return None;
            };
            *patch = Destination::Slot(*slot);
        }
        Some(())
    }
}

pub(super) struct Arena {
    // Keyed by the pinned entry counter, independent of FASL-local IDs.
    live_inputs: std::collections::BTreeMap<usize, (usize, LiveInput)>,
    // Lifted leaves have no standalone promotion request. Their Core
    // is indexed by pinned body, never by a moving closure address.
    live_leaves: std::collections::BTreeMap<usize, Vec<u8>>,
    preflight: Preflight,
    // Pinned image functions can be imported directly, without a symbol
    // vector. Index their identities lazily on the first such promotion.
    originals: std::cell::OnceCell<std::collections::HashMap<usize, u32>>,
    pub(super) code: Window,
    pub(super) recording: Option<Vec<Recorded>>,
    pub(super) saved_code: Option<SavedCode>,
    // The slots the last link assigned, and a plan to follow instead.
    last_plan: Vec<u32>,
    free_slots: Vec<u32>,
    optimized_slots: std::collections::BTreeMap<usize, Vec<u32>>,
    pub(super) replay: Option<Vec<u32>>,
    // The Core a body restored from an image had for the T2 compiler,
    // to register again once the next link gives it a counter.
    pub(super) replay_live: Option<SavedLive>,
    // Keys are pinned symbol identities or stable addresses of the pair
    // for movable symbols. Only immutable native bodies may occupy them.
    // Each cell holds the function, the SETF function and the symbol,
    // which a saved image needs to rebuild the cell; all three are traced.
    pub(super) functions: std::collections::BTreeMap<usize, Box<[AtomicUsize; 3]>>,
    // The first slot holds the current target, the next the resolver
    // used on FMAKUNBOUND. Both participate in ordinary pool tracing.
    pub(super) named_slots: NamedSlots,
    pub(super) used: u32,
    collections: std::cell::Cell<usize>,
    moves: std::cell::Cell<usize>,
}

impl Window {
    /// Enter the trusted compiler with pressure-driven heap collection.
    ///
    /// # Safety
    /// The graph must obey the stack and rooting rules of
    /// [Window::invoke_with_gc]. No live external references may
    /// survive outside the managed roots.
    pub unsafe fn invoke_compiler(
        &mut self,
        id: usize,
        args: &[usize],
    ) -> Result<Vec<usize>, usize> {
        assert!(self.helpers.is_some());
        unsafe { self.invoke_allocating(id, args) }
    }

    /// Installed bodies, collections at helper PCs and rewritten pool slots.
    pub fn helper_stats(&self) -> Option<(usize, usize, usize)> {
        self.helpers
            .as_ref()
            .map(|a| (a.code.bodies.iter().filter(|b| b.len != 0).count(), a.collections.get(), a.moves.get()))
    }

    /// Helper definitions have their own ID space. Ignore transient
    /// evaluation bodies even when their anonymous loops run hot.
    pub fn named_helper_counts(&self) -> impl Iterator<Item = (profile::Site, u32, &str)> {
        self.helpers.iter().flat_map(|arena| {
            arena.code.tiering_counts().filter_map(|(site, heat)| {
                let id = (site.definition as usize).checked_sub(1)?;
                let body = arena.code.bodies.get(id)?;
                if body.specialized
                    || body.callable.entry.load(Ordering::Acquire)
                        != arena.code.base.as_ptr().addr() + body.start
                {
                    return None;
                }
                Some((site, heat, body.name.as_deref()?))
            })
        })
    }

    /// Named helper heat uses arena-local body numbers, independent of
    /// the definition number in the original compilation unit.
    pub fn hot_helpers(&self) -> Vec<(profile::Site, u32, String)> {
        let Some(arena) = &self.helpers else {
            return Vec::new();
        };
        arena
            .code
            .hot_sites()
            .into_iter()
            .filter_map(|(site, heat)| {
                let id = (site.definition as usize).checked_sub(1)?;
                let body = arena.code.bodies.get(id)?;
                if body.specialized {
                    return None;
                }
                Some((site, heat, body.name.clone()?))
            })
            .collect()
    }

    pub fn helper_retry(&self, definition: u32) -> HelperRetry {
        self.helper_version(definition)
            .map_or(HelperRetry::Initial, |v| v.retry)
    }

    fn helper_version(&self, definition: u32) -> Option<&publication::Version> {
        let id = (definition as usize).checked_sub(1)?;
        Some(&self.helpers.as_ref()?.code.bodies.get(id)?.version)
    }

    /// Helper sites use the arena-local body number, even when several
    /// REPL definitions reuse the same object definition and revision.
    pub fn helper_operand_samples(&self, site: profile::Site) -> Vec<usize> {
        self.helpers.as_ref().map_or_else(Vec::new, |arena| {
            arena.code.operand_rows(
                site.definition,
                site.revision,
                self.helper_version(site.definition),
            )
        })
    }

    pub fn begin_helper(&self, definition: u32) -> Result<Compilation, LoadError> {
        let id = (definition as usize)
            .checked_sub(1)
            .ok_or(LoadError::Bounds)?;
        self.helpers
            .as_ref()
            .ok_or(LoadError::Format)?
            .code
            .body_ticket(id)
    }

    /// # Safety
    /// The input function must be the trusted image's HELPER-T2-INPUT.
    /// No unrooted managed values may survive this invocation.
    pub unsafe fn helper_input(
        &mut self,
        input: usize,
        ticket: &mut Compilation,
        export: bool,
    ) -> Result<usize, LoadError> {
        let code = &self.helpers.as_ref().ok_or(LoadError::Format)?.code;
        code.validate_compilation(ticket)?;
        let function = code.callable(ticket.owner)?;
        // NIL requests the pools. A sample count (including zero)
        // requests Core and leaves the eligibility policy in Lisp.
        let nil = self.conses.nil();
        let mut args = [function, if export { 0 } else { nil }, 0, 0, 0, nil];
        if export && let Some(sample) = code.helper_invoke(ticket.owner) {
            args[1] = sample.total << 1;
            args[2] = sample.hits << 1;
            args[3] = sample.site << 1;
            args[4] = sample.definition << 1;
            args[5] = sample.callee;
            // helper_invoke admitted an arena id and checked its version.
            let child = sample.definition - HELPER_DEFINITION_BIT as usize - 1;
            if let Some(inner) = code.helper_invoke(child)
                && inner.callee != function
            {
                let path = [
                    sample.callee,
                    inner.total << 1,
                    inner.hits << 1,
                    inner.site << 1,
                    inner.definition << 1,
                    inner.callee,
                ];
                args[5] = self
                    .conses
                    .objects
                    .vector(path.into_iter())
                    .ok_or(LoadError::Memory)?;
            }
        }
        let result =
            unsafe { self.invoke_allocating(input, &args) }.map_err(|_| LoadError::Format)?;
        match result.as_slice() {
            [value, pins] if export && *value != self.conses.nil() => {
                let mut list = *pins;
                while list != self.conses.nil() {
                    let (pair, rest) = self.conses.fields(list).ok_or(LoadError::Format)?;
                    let (slot, pin) = self.conses.fields(pair).ok_or(LoadError::Format)?;
                    let index = u32::try_from(slot >> 1).map_err(|_| LoadError::Bounds)?;
                    let (reader, nested_slot) = if index == NESTED_HELPER_IMPORT {
                        let (symbol, body) = self.conses.fields(pin).ok_or(LoadError::Format)?;
                        let key = self
                            .conses
                            .objects
                            .symbol_link_key(symbol)
                            .unwrap_or(symbol);
                        let arena = self.helpers.as_ref().ok_or(LoadError::Format)?;
                        let slot = arena.named_slots.get(&(key, false)).ok_or(LoadError::Stale)?;
                        (body, Some(*slot))
                    } else {
                        (pin, None)
                    };
                    // SAFETY: the trusted exporter returns actual Lisp
                    // values. Only pinned bodies outlive this invocation.
                    if slot & 1 != 0 || unsafe { pinned_body_version(reader) }.is_none() {
                        return Err(LoadError::Format);
                    }
                    ticket.readers.insert(index, (reader, nested_slot));
                    list = rest;
                }
                Ok(*value)
            }
            [value] if !export && *value != self.conses.nil() => Ok(*value),
            _ => Err(LoadError::Stale),
        }
    }

    // Only primary binding cells live at stable addresses for the entire
    // image. A pinned symbol can also have a later arena binding. Validate
    // the address against the primary window before using it in code.
    fn primary_import(&self, pools: usize, index: u32) -> Option<usize> {
        let heap = &self.conses;
        let import = heap.element(heap.element(pools, 0)?, index as usize)?;
        if import & TAG_MASK as usize == CALLABLE_TAG as usize {
            return None;
        }
        let symbol = heap.element(import, 0)?;
        let writer = heap.element(import, 1)? != heap.nil();
        let i = control::pinned_index(&self.symbols, symbol)?;
        let address = if writer {
            *self.writers.get(i)?
        } else {
            self.symbols.get(i)?.linkage.load(Ordering::Acquire)
        };
        let delta = address.checked_sub(self.base.as_ptr().addr())?;
        if !delta.is_multiple_of(size_of::<AtomicUsize>()) {
            return None;
        }
        let cell = self
            .slot(u32::try_from(delta / size_of::<AtomicUsize>()).ok()?)
            .ok()?;
        (cell.load(Ordering::Acquire) != 0).then_some(address)
    }

    // Only original linked definitions have matching Core in the worker.
    // The primary callable stays pinned across promotions and collections.
    fn linked_import(&self, pools: usize, index: u32) -> Option<(u32, usize, usize)> {
        let import = self
            .conses
            .element(self.conses.element(pools, 0)?, index as usize)?;
        if import & TAG_MASK as usize == CALLABLE_TAG as usize {
            let id = self.helpers.as_ref()?.original_id(&self.bodies, import)?;
            return self.original_slot(id);
        }
        let cell = self.primary_import(pools, index)?;
        let id = (cell - self.base.as_ptr().addr()) / size_of::<AtomicUsize>();
        self.original_slot(u32::try_from(id).ok()?)
    }

    fn original_slot(&self, slot: u32) -> Option<(u32, usize, usize)> {
        let id = slot as usize;
        let cell = self.slot(slot).ok()?.as_ptr().addr();
        let body = self.bodies.get(id)?;
        let def = body.metadata.definition;
        if body.specialized || body.metadata.revision != 1 || def as usize != id + 1 {
            return None;
        }
        Some((def, cell, self.callable(id).ok()?))
    }

    // Use the same named slot as the mapped fallback. Its address stays
    // fixed when the helper arena grows. A replacement during compilation
    // must never be mistaken for the accessor whose Core was exported.
    fn reader_import(
        &self,
        pools: usize,
        index: u32,
        ticket: &Compilation,
    ) -> Option<(u32, usize, usize)> {
        let (expected, nested_slot) = *ticket.readers.get(&index)?;
        if index == NESTED_HELPER_IMPORT {
            let cell = self.helpers.as_ref()?.code.slot(nested_slot?).ok()?;
            return (cell.load(Ordering::Acquire) == expected).then_some((
                0,
                cell.as_ptr().addr(),
                expected,
            ));
        }
        let heap = &self.conses;
        let import = heap.element(heap.element(pools, 0)?, index as usize)?;
        let symbol = heap.element(import, 0)?;
        let writer = heap.element(import, 1)? != heap.nil();
        let key = heap.objects.symbol_link_key(symbol).unwrap_or(symbol);
        let arena = self.helpers.as_ref()?;
        let slot = *arena.named_slots.get(&(key, writer))?;
        let cell = arena.code.slot(slot).ok()?;
        (cell.load(Ordering::Acquire) == expected).then_some((0, cell.as_ptr().addr(), expected))
    }

    /// Map helper-local imports to image definition numbers. Zero means
    /// unknown. An empty vector lets the worker skip the reader pass.
    pub fn helper_imports(&self, pools: usize) -> Vec<usize> {
        let Some(imports) = self.conses.element(pools, 0) else {
            return Vec::new();
        };
        let mut defs = Vec::new();
        for i in 0..u32::MAX {
            if self.conses.element(imports, i as usize).is_none() {
                break;
            }
            if let Some((def, _, _)) = self.linked_import(pools, i) {
                defs.resize(i as usize + 1, 0);
                defs[i as usize] = def as usize;
            }
        }
        defs
    }

    /// # Safety
    /// As for helper_input. The candidate must come from the trusted
    /// compiler for this ticket. Re-read the binding after the worker
    /// returns, then consume the relocated pools before another GC.
    pub unsafe fn publish_helper(
        &mut self,
        input: usize,
        mut ticket: Compilation,
        mut obj: Verified<'_>,
    ) -> Result<(), LoadError> {
        let pools = unsafe { self.helper_input(input, &mut ticket, false) }?;
        // Patch only verified, padded guards on the owner. The worker
        // never sees addresses. Each guard reads the current binding,
        // including replacements and the unbound-function trampoline.
        let mut linked = None;
        let mut children = Vec::new();
        let staging = obj
            .patches
            .iter()
            .filter_map(|(_, dest)| match dest {
                Destination::Inline(t) => Some(t.total as usize),
                _ => None,
            })
            .max()
            .unwrap_or(0);
        if matches!(obj.target, Target::X64 | Target::LinuxArm64) {
            // The emitter pads the verified load/compare pair for
            // helper code. Re-resolve the local import on the owner. Load
            // the current cell on every call, even after redefinition.
            let mut guards = std::collections::HashSet::new();
            for pair in obj.patches.windows(2) {
                let [
                    (load, Destination::Slot(index)),
                    (cmp, Destination::Expected(def, slot)),
                ] = pair
                else {
                    continue;
                };
                let (original, cell, callable) = if *def == 0 {
                    self.reader_import(pools, *index, &ticket)
                } else if index & 0x8000_0000 != 0 {
                    // The nested reader belongs to the linked wrapper,
                    // not the helper's local import vector.
                    self.original_slot(index & 0x7fff_ffff)
                } else {
                    self.linked_import(pools, *index)
                }
                .ok_or(LoadError::Stale)?;
                if original != *def || index != slot {
                    return Err(LoadError::Stale);
                }
                if staging != 0 && *def == 0 {
                    // The owner just validated both the slot and ticket.
                    // Baseline object numbers are local, so check the full
                    // pinned identity before admitting a recovery target.
                    // SAFETY: reader_import matched a pinned ticket value.
                    let version =
                        unsafe { pinned_body_version(callable) }.ok_or(LoadError::Stale)?;
                    let id = ((version >> 32) as u32)
                        .checked_sub(HELPER_DEFINITION_BIT + 1)
                        .ok_or(LoadError::Stale)? as usize;
                    let code = &self.helpers.as_ref().ok_or(LoadError::Stale)?.code;
                    if id == ticket.owner || code.callable(id)? != callable {
                        return Err(LoadError::Stale);
                    }
                    children.push(id);
                } else if *def == 0 {
                    // A guard can embed a pinned reader identity even
                    // without a recovery frame. Keep it until this caller
                    // is unreachable so a recycled address cannot match.
                    let code = &self.helpers.as_ref().ok_or(LoadError::Stale)?.code;
                    if let Some(id) = (0..code.bodies.len()).find(|&i| code.callable(i) == Ok(callable)) {
                        children.push(id);
                    }
                }
                let text = linked.get_or_insert_with(|| obj.text.to_vec());
                patch_guard(obj.target, text, *load, *cmp, cell, callable)?;
                guards.extend([*load, *cmp]);
            }
            obj.patches.retain(|&(pos, ref dest)| {
                if guards.contains(&pos) {
                    return false;
                }
                let p = pos as usize;
                if obj.target == Target::X64
                    && let Destination::Slot(index) = dest
                    && p >= 11
                    && obj.text[p - 11] == 0xb9
                    && obj.text[..p].ends_with(&[0x0f, 0x1f, 0x00, 0x48, 0x8b, 0x05])
                    && (obj.text[p + 4..].starts_with(&[
                        0xff,
                        0x50,
                        (ENTRY_OFFSET - CALLABLE_TAG) as u8,
                    ]) || [false, true]
                        .iter()
                        .any(|&ranged| crate::object::tail_jump(&obj.text[p + 4..], ranged) != 0))
                    && let Some(cell) = self.primary_import(pools, *index)
                {
                    let text = linked.get_or_insert_with(|| obj.text.to_vec());
                    text[p - 6..p - 4].copy_from_slice(&[0x48, 0xa1]);
                    text[p - 4..p + 4].copy_from_slice(&cell.to_le_bytes());
                    return false;
                }
                true
            });
        }
        let obj = Verified {
            text: linked.as_deref().unwrap_or(obj.text),
            ..obj
        };
        let arena = self.helpers.as_mut().ok_or(LoadError::Format)?;
        let owner = &arena.code.bodies[ticket.owner].metadata;
        if obj.metadata.definition != owner.definition
            || obj.metadata.revision != owner.revision
            || obj.metadata.arity != owner.arity
            || obj.metadata.rest_start != owner.rest_start
        {
            return Err(LoadError::Resume);
        }
        // Helper code executes with the application's Execution record.
        // Reserve its staging area between invocations, before publication.
        if staging > self.inline_data.len() {
            self.inline_data
                .try_reserve(staging - self.inline_data.len())
                .map_err(|_| LoadError::Memory)?;
            self.inline_data.resize(staging, 0);
        }
        let id = arena.link_observed(
            obj,
            Some((&self.conses, pools)),
            Some(ticket.owner),
            &children,
            false,
        )?;
        let owner = ticket.owner;
        arena.code.promote(ticket, id)?;
        arena.published_entry(owner, id);
        Ok(())
    }

    /// Grant a trusted cold compiler the ability to install native code.
    /// Managed callables are traced at quiescent full collections.
    pub fn enable_compiler(&mut self) -> Result<(), LoadError> {
        if self.helpers.is_none() {
            // Helper windows have no symbol or literal arrays after the
            // slots. Leave the rest of the prefix inaccessible until used.
            let mut code = Window::reserve(protection_granule() / size_of::<AtomicUsize>())?;
            code.next = POOL_BYTES;
            code.dump_symbols = self.dump_symbols.clone();
            self.helpers = Some(Box::new(Arena {
                preflight: Preflight::default(),
                live_inputs: Default::default(),
                live_leaves: Default::default(),
                originals: Default::default(),
                code,
                functions: Default::default(),
                named_slots: Default::default(),
                used: 0,
                // Record every helper from the start, so that any session
                // can be saved (SAVE-LISP-AND-DIE, ASDF program-op).
                recording: Some(Vec::new()),
                saved_code: None,
                last_plan: Vec::new(),
                free_slots: Vec::new(),
                optimized_slots: Default::default(),
                replay: None,
                replay_live: None,
                collections: Default::default(),
                moves: Default::default(),
            }));
        }
        Ok(())
    }
}

// Reserve 64 MiB of the existing near-code window for helper roots.
// Published instructions address slots directly, so their base must
// never move. The rest of the window remains available for RX bodies.
pub(super) const POOL_BYTES: usize = 64 << 20;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum HelperRetry {
    #[default]
    Initial,
    Selective,
    Generic,
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) enum Assumption {
    #[default]
    FixnumOrOctets,
    Double,
    SimpleVector,
    Structure,
    U16Vector,
    String,
}

#[derive(Clone, Default)]
pub(super) struct MissLog {
    operations: [(u32, Assumption); 8],
    count: usize,
}

impl MissLog {
    pub(super) fn contains(&self, operation: u32, assumption: Assumption) -> bool {
        self.operations[..self.count].contains(&(operation, assumption))
    }

}

fn patch_guard(
    target: Target,
    text: &mut [u8],
    load: u32,
    cmp: u32,
    cell: usize,
    callable: usize,
) -> Result<(), LoadError> {
    if target == Target::LinuxArm64 {
        // Five NOPs and two verified ADRP/LDR pairs become two full
        // addresses and an acquire load. Leave CMP and B.NE in place.
        let start = (load as usize).checked_sub(20).ok_or(LoadError::Fixup)?;
        if load.checked_add(8) != Some(cmp) || !load.is_multiple_of(4) {
            return Err(LoadError::Fixup);
        }
        let code = text.get_mut(start..start + 36).ok_or(LoadError::Fixup)?;
        if !code[..20].chunks_exact(4).all(|w| w == 0xd503201fu32.to_le_bytes()) {
            return Err(LoadError::Fixup);
        }
        fn address(dst: &mut [u8], reg: u32, value: usize) {
            for (i, word) in dst.chunks_exact_mut(4).enumerate() {
                let op = if i == 0 { 0xd2800000 } else { 0xf2800000 };
                let imm = (value >> (i * 16)) as u32 & 0xffff;
                word.copy_from_slice(&(op | ((i as u32) << 21) | (imm << 5) | reg).to_le_bytes());
            }
        }
        address(&mut code[..16], 9, cell);
        code[16..20].copy_from_slice(&0xc8dffd29u32.to_le_bytes()); // LDAR X9,[X9]
        address(&mut code[20..], 16, callable);
        return Ok(());
    }
    if target != Target::X64 || load.checked_add(7) != Some(cmp) {
        return Err(LoadError::Fixup);
    }
    let end = cmp as usize + 4;
    let start = end.checked_sub(23).ok_or(LoadError::Fixup)?;
    let code = text.get_mut(start..end).ok_or(LoadError::Fixup)?;
    if !code.starts_with(&[0x66, 0x0f, 0x1f, 0x84, 0, 0, 0, 0, 0]) {
        return Err(LoadError::Fixup);
    }
    code[..2].copy_from_slice(&[0x48, 0xa1]); // mov rax, [cell]
    code[2..10].copy_from_slice(&cell.to_le_bytes());
    code[10..12].copy_from_slice(&[0x49, 0xbb]); // mov r11, original
    code[12..20].copy_from_slice(&callable.to_le_bytes());
    code[20..].copy_from_slice(&[0x4c, 0x39, 0xd8]); // cmp rax, r11
    Ok(())
}

impl Arena {
    // A sampled exit may need the same Core and all its relocation slots
    // again before the next REPL boundary. Dispatch retries still require
    // the owner's Lisp pools. Generic code has no further retry.
    fn published_entry(&mut self, owner: usize, candidate: usize) {
        let body = &self.code.bodies[owner];
        if self.code.bodies[candidate].specialized
            && body.version.retry != HelperRetry::Generic
            && let Some(counter) = body.counter
            && let Some((_, input)) = self.live_inputs.get(&counter.as_ptr().addr())
            && input.dispatch.is_none()
        {
            input.path.set([None; 2]);
            return;
        }
        self.retire_input(owner);
    }

    pub(super) fn retire_input(&mut self, owner: usize) {
        let Some(counter) = self.code.bodies[owner].counter else {
            return;
        };
        let key = counter.as_ptr().addr();
        if let Some((_, input)) = self.live_inputs.get_mut(&key) {
            // A promoted wrapper may still be inlined into its caller.
            // Keep only import indices for validating its own call.
            if input.bytes.len() <= MAX_LIVE_CALLEE_BYTES {
                input.leaf_only = true;
                input.slots.retain(|&(pool, _), _| pool == 0);
                input.path.set([None; 2]);
            } else {
                self.live_inputs.remove(&key);
            }
        }
    }

    fn live_source(&self, id: usize) -> Option<&LiveInput> {
        let key = self.code.bodies.get(id)?.counter?.as_ptr().addr();
        let (child, source) = self.live_inputs.get(&key)?;
        (*child == id && source.bytes.len() <= MAX_LIVE_CALLEE_BYTES).then_some(source)
    }

    fn original_id(&self, primary: &[Body], callable: usize) -> Option<u32> {
        let originals = self.originals.get_or_init(|| {
            primary.iter().enumerate().filter_map(|(i, body)| {
                let address = std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize;
                Some((address, u32::try_from(i).ok()?))
            }).collect()
        });
        originals.get(&callable).copied()
    }

    // Mirror helper_imports at an entry checkpoint. The owner retains
    // every address. The worker sees only original definition numbers.
    fn live_definitions(&self, input: &LiveInput, primary: &[Body]) -> Vec<usize> {
        // Bound the dense worker message even for sparse local slot numbers.
        const MAX_IMPORTS: u32 = 1 << 16;
        let mut defs = Vec::new();
        for (&(_, index), &slot) in input.slots.range((0, 0)..(0, MAX_IMPORTS)) {
            let Ok(cell) = self.code.slot(slot) else { continue };
            let Some(id) = self.original_id(primary, cell.load(Ordering::Acquire)) else { continue };
            let Some(body) = primary.get(id as usize) else { continue };
            if !body.specialized && body.metadata.definition == id + 1 && body.metadata.revision == 1 {
                defs.resize(index as usize + 1, 0);
                defs[index as usize] = id as usize + 1;
            }
        }
        defs
    }

    // A worker response can arrive after redefinition. Resolve the exact
    // slot used by the fallback and compare it with the pinned image body.
    fn live_primary_import(
        &self,
        input: &LiveInput,
        primary: &[Body],
        bindings: &[AtomicUsize],
        def: u32,
        index: u32,
    ) -> Option<(usize, usize)> {
        let id = def.checked_sub(1)? as usize;
        let body = primary.get(id)?;
        if body.specialized || body.metadata.definition != def || body.metadata.revision != 1 {
            return None;
        }
        let callable = std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize;
        let cell = if index & NESTED_HELPER_IMPORT != 0 {
            if index != (NESTED_HELPER_IMPORT | id as u32) {
                return None;
            }
            bindings.get(id)?
        } else {
            self.code.slot(*input.slots.get(&(0, index))?).ok()?
        };
        (cell.load(Ordering::Acquire) == callable).then_some((cell.as_ptr().addr(), callable))
    }

    fn live_path(&self, owner: usize, input: &LiveInput) -> Vec<LiveCallee> {
        let mut current = owner;
        let mut path = [None; 2];
        let mut targets = Vec::new();
        for edge in &mut path {
            let Some(sample) = self.code.helper_invoke(current) else {
                break;
            };
            // helper_invoke verifies a distinct helper in this arena.
            let id = sample.definition - HELPER_DEFINITION_BIT as usize - 1;
            if id == owner {
                break;
            }
            let leaf = self.live_leaves.get(&id);
            let Some(bytes) = leaf.or_else(|| self.live_source(id).map(|s| &s.bytes)) else {
                break;
            };
            let Ok(ticket) = self.code.body_ticket(id) else {
                break;
            };
            *edge = Some((id, ticket.generation));
            targets.push(LiveCallee {
                core: bytes.clone(),
                site: sample.site,
                definition: sample.definition,
                hits: sample.hits,
                total: sample.total,
            });
            if leaf.is_some() {
                break;
            }
            current = id;
        }
        input.path.set(path);
        targets
    }

    fn live_import(&self, input: &LiveInput, index: u32) -> Option<(usize, usize, usize)> {
        let [outer, nested] = input.path.get();
        let (source, slot, (child, generation)) = if index & NESTED_HELPER_IMPORT != 0 {
            (
                self.live_source(outer?.0)?,
                index & !NESTED_HELPER_IMPORT,
                nested?,
            )
        } else {
            (input, index, outer?)
        };
        let dep = self.code.body_ticket(child).ok()?;
        if dep.generation != generation || self.code.validate_compilation(&dep).is_err() {
            return None;
        }
        let callable = self.code.callable(child).ok()?;
        let cell = self.code.slot(*source.slots.get(&(0, slot))?).ok()?;
        (cell.load(Ordering::Acquire) == callable).then_some((
            child,
            cell.as_ptr().addr(),
            callable,
        ))
    }

    // The checkpoint has returned from the GC poll. No managed pointer
    // crosses the worker channel. Resolve all pool references against the
    // original helper's stable slots, including current named bindings.
    pub(super) fn live_loop(
        &mut self,
        worker: &mut dyn LiveWorker,
        fp: usize,
        pc: usize,
    ) -> Option<usize> {
        let base = self.code.base.as_ptr().addr();
        let offset = pc.checked_sub(base)?;
        let id = self.code.bodies.partition_point(|b| b.start < offset).checked_sub(1)?;
        let body = &self.code.bodies[id];
        let meta = &body.metadata;
        if body.specialized
            || offset >= body.start + body.len
            || body.callable.entry.load(Ordering::Acquire) != base + body.start
            || body.version.retry != HelperRetry::Initial
            || meta.rest_start.is_some()
            || meta.arity.start() != meta.arity.end()
            || self.code.protection_batch.is_some()
        {
            return None;
        }
        let source = super::live::loop_source(body, offset)?;
        let (owner, input) = self.live_inputs.get(&body.counter?.as_ptr().addr())?;
        if *owner != id || input.leaf_only || input.dispatch.is_some() {
            return None;
        }
        let ticket = self.code.body_ticket(id).ok()?;
        let request = LiveRequest {
            definition: HELPER_DEFINITION_BIT | u32::try_from(id + 1).ok()?,
            revision: meta.revision,
            epoch: ticket.generation,
            operation: Some(source.operation),
        };
        // SAFETY: the sole owner is stopped at the mapped checkpoint.
        // Short calls can accumulate many backedges across invocations.
        let calls = unsafe { (*body.counter?.as_ptr()).heat };
        let local = u32::try_from(id + 1).ok()?;
        let bytes = worker.check_helper_loop(request, &input.bytes, calls, &|| {
            self.code.operand_rows(local, meta.revision, Some(&body.version))
        })?;
        use super::live::trace_live;
        let mut obj = match crate::object::verify(&bytes) {
            Ok(obj) => obj,
            Err(error) => {
                trace_live(format_args!("loop body {id} failed verification: {error:?}"));
                return None;
            }
        };
        let m = &obj.metadata;
        if Some(obj.target) != super::host_target()
            || m.definition != meta.definition
            || m.revision != meta.revision
            || m.arity != meta.arity
            || m.rest_start != meta.rest_start
            || !super::recovery::import_fits(fp, m.frame.size)
        {
            trace_live(format_args!("loop body {id} does not fit the running T1 frame"));
            return None;
        }
        let Some(landing) = m.osr_entries.iter().find(|e| {
            e.operation == source.operation && e.depth == source.depth && e.homes == source.homes
        }) else {
            trace_live(format_args!("loop body {id} has no entry for the running loop"));
            return None;
        };
        let landing = landing.pc as usize;
        input.relocate(&mut obj.patches, meta.frame.tagged_end, false)?;
        if let Err(error) = self.code.validate_compilation(&ticket) {
            trace_live(format_args!("loop body {id} is no longer valid: {error:?}"));
            return None;
        }
        let candidate = match self.code
            .install_body(obj, Some(id), &[], super::LinkMode::Helper(None), 0)
        {
            Ok(candidate) => candidate,
            Err(error) => {
                trace_live(format_args!("loop body {id} install refused: {error:?}"));
                return None;
            }
        };
        if let Err(error) = self.code.promote(ticket, candidate) {
            trace_live(format_args!("loop body {id} promotion refused: {error:?}"));
            return None;
        }
        trace_live(format_args!("entered T2 in the middle of a loop in body {id}"));
        self.retire_input(id);
        super::events::record("osr", id);
        Some(base + self.code.bodies[candidate].start + landing)
    }

    /// Make every later call of OLD enter NEW, the same function compiled
    /// again. A closure enters its body through OLD, so this reaches it.
    #[cfg(target_family = "wasm")]
    pub(super) fn replace(&mut self, old: usize, new: usize) -> Result<(), LoadError> {
        let bodies = &mut self.code.bodies;
        let find = |bodies: &[Body], w: usize| {
            bodies.iter().rposition(|b| (&raw const *b.callable).addr() + CALLABLE_TAG as usize == w)
        };
        let target = find(bodies, new).ok_or(LoadError::Bounds)?;
        let owner = find(bodies, old);
        let entry = bodies[target].callable.entry.load(Ordering::Acquire);
        bodies[target].specialized = true;
        bodies[target].name = owner.and_then(|id| bodies[id].name.clone());
        bodies[target].version.baseline = owner;
        // An image keeps only the T1 body, as on the other targets.
        if let Some(recorded) = &mut self.recording
            && let Some(at) = recorded.iter().rposition(|r| r.id == target)
        {
            recorded.remove(at);
        }
        // SAFETY: OLD is a callable, possibly one of the image's own.
        let word = std::ptr::with_exposed_provenance::<AtomicUsize>(old - CALLABLE_TAG as usize + crate::abi::ENTRY_OFFSET as usize);
        unsafe { &*word }.store(entry, Ordering::Release);
        super::events::record("promotion", target);
        Ok(())
    }

    // At a non-collecting entry the owner can reuse the exact T1 slots,
    // including live named bindings. Only a verified child using the
    // preallocated recovery buffer may extend the logical frame stack.
    pub(super) fn live_entry(
        &mut self,
        worker: &mut dyn LiveWorker,
        heap: &ConsSpace,
        counter: usize,
        definition: usize,
        primary: &[Body],
        bindings: &[AtomicUsize],
    ) -> Option<()> {
        let Some((id, input)) = self.live_inputs.get(&counter) else {
            // Say once per body that it has no Core for the T2 compiler.
            static TOLD: std::sync::Mutex<Vec<usize>> = std::sync::Mutex::new(Vec::new());
            if let Ok(mut told) = TOLD.lock()
                && !told.contains(&counter)
            {
                told.push(counter);
                super::live::trace_live(format_args!(
                    "a hot body was not registered for promotion (counter {counter:#x})"
                ));
            }
            return None;
        };
        let id = *id;
        let body = self.code.bodies.get(id)?;
        let meta = &body.metadata;
        if input.leaf_only || (meta.rest_start.is_some() && input.dispatch.is_none()) {
            static TOLD: std::sync::Mutex<Vec<usize>> = std::sync::Mutex::new(Vec::new());
            if let Ok(mut told) = TOLD.lock()
                && !told.contains(&id)
            {
                told.push(id);
                super::live::trace_live(format_args!(
                    "body {id} is hot but cannot be promoted at an entry: {}",
                    if input.leaf_only { "kept only for inlining" } else { "rest parameter without a dispatcher" }
                ));
            }
        }
        if meta.definition as usize != definition
            || body.counter?.as_ptr().addr() != counter
            || body.callable.entry.load(Ordering::Acquire)
                != self.code.base.as_ptr().addr() + body.start
            || input.leaf_only
            || (meta.rest_start.is_some() && input.dispatch.is_none())
        {
            return None;
        }
        // SAFETY: the sole owner stopped at this pinned entry counter.
        let heat = unsafe { (*body.counter?.as_ptr()).heat };
        // T1 stops here every 16,384 calls. Ask at the first stop: a
        // body that waits for the fourth is still in T1 when a short
        // program has finished.
        if heat < 16384 {
            return None;
        }
        let ticket = self.code.body_ticket(id).ok()?;
        let local = u32::try_from(id + 1).ok()?;
        let request = LiveRequest {
            definition: HELPER_DEFINITION_BIT | local,
            revision: meta.revision,
            epoch: ticket.generation,
            operation: None,
        };
        let bytes = worker.check_helper(body.version.retry, request, &input.bytes, &|| {
            let mut path = self.live_path(id, input);
            if let Some(dispatch) = &input.dispatch {
                let observed = input.path.get()[0].and_then(|(child, _)| {
                    dispatch.primary(&self.code, heap, self.code.callable(child).ok()?)
                });
                dispatch.observed.set(observed);
                if observed.is_none() {
                    path.clear();
                }
            }
            (
                self.code
                    .operand_rows(local, meta.revision, Some(&body.version)),
                self.live_definitions(input, primary),
                path,
            )
        })?;
        if let Some(dispatch) = &input.dispatch {
            let (child, generation) = input.path.get()[0]?;
            let dep = self.code.body_ticket(child).ok()?;
            let current = dispatch.primary(&self.code, heap, self.code.callable(child).ok()?)?;
            if generation != dep.generation || dispatch.observed.get()? != current {
                return None;
            }
            self.code.validate_compilation(&dep).ok()?;
        }
        use super::live::trace_live;
        let mut obj = match crate::object::verify(&bytes) {
            Ok(obj) => obj,
            Err(error) => {
                trace_live(format_args!("T2 body failed verification: {error:?}"));
                return None;
            }
        };
        let m = &obj.metadata;
        if Some(obj.target) != super::host_target()
            || m.definition != meta.definition
            || m.revision != meta.revision
            || m.arity != meta.arity
            || m.rest_start != meta.rest_start
            || !m.osr_entries.is_empty()
        {
            trace_live(format_args!("T2 body does not match the T1 body it replaces"));
            return None;
        }
        let mut text = None;
        let mut children = Vec::new();
        if obj
            .patches
            .iter()
            .any(|(_, p)| matches!(p, Destination::Expected(..)))
        {
            let mut guards = std::collections::HashSet::new();
            for pair in obj.patches.windows(2) {
                let [
                    (load, Destination::Slot(index)),
                    (cmp, Destination::Expected(def, slot)),
                ] = pair
                else {
                    continue;
                };
                if index != slot {
                    return None;
                }
                let (cell, callable) = if *def == 0 {
                    let (child, cell, callable) = self.live_import(input, *index)?;
                    if !children.contains(&child) {
                        children.push(child);
                    }
                    (cell, callable)
                } else {
                    self.live_primary_import(input, primary, bindings, *def, *index)?
                };
                patch_guard(
                    obj.target,
                    text.get_or_insert_with(|| obj.text.to_vec()),
                    *load,
                    *cmp,
                    cell,
                    callable,
                )
                .ok()?;
                guards.extend([*load, *cmp]);
            }
            // Never admit a guard on a private import without also
            // checking the outer binding that owns that import.
            if !children.is_empty() && !children.contains(&input.path.get()[0]?.0) {
                return None;
            }
            obj.patches.retain(|(pos, _)| !guards.contains(pos));
            obj.text = text.as_deref()?;
        }
        if input.relocate(&mut obj.patches, meta.frame.tagged_end, !children.is_empty()).is_none() {
            return None;
        }
        if let Err(error) = self.code.validate_compilation(&ticket) {
            trace_live(format_args!("compilation is no longer valid: {error:?}"));
            return None;
        }
        let candidate = match self
            .code
            .install_body(obj, Some(id), &children, super::LinkMode::Helper(None), 0)
        {
            Ok(candidate) => candidate,
            Err(error) => {
                trace_live(format_args!("install refused: {error:?}"));
                return None;
            }
        };
        if let Err(error) = self.code.promote(ticket, candidate) {
            trace_live(format_args!("promotion refused: {error:?}"));
            return None;
        }
        trace_live(format_args!("promoted body {id} to T2 at heat {heat}"));
        self.published_entry(id, candidate);
        Some(())
    }

    // A live site PC identifies
    // this exact installed candidate, independent of shared Core IDs.
    fn record_miss(&mut self, pc: usize, operation: u32, assumption: Assumption) {
        let Some(offset) = pc.checked_sub(self.code.base.as_ptr().addr()) else {
            return;
        };
        let bodies = &mut self.code.bodies;
        let Some(id) = bodies.partition_point(|b| b.start <= offset).checked_sub(1) else {
            return;
        };
        let body = &mut bodies[id];
        if offset - body.start >= body.len || !body.specialized {
            return;
        }
        let Some(owner) = body.version.baseline else {
            return;
        };
        let misses = body.version.misses.get_or_insert_with(Default::default);
        if misses.count == misses.operations.len() {
            return;
        }
        let definition = (owner + 1) as u32;
        let site = profile::Site {
            definition,
            revision: body.metadata.revision,
            operation,
            kind: PROFILE_TAGS,
        };
        let sampled = self.code.profiles.contains_key(&site)
            || self.code.profiles.contains_key(&profile::Site {
                kind: PROFILE_LAYOUT,
                ..site
            });
        // A fixnum guess at an unsampled site is still repairable: every
        // retry request asks the compiler to guess nowhere unsampled
        // (operand_rows). Zero marks an exit that changing sample policy
        // cannot repair.
        let repair = sampled
            || assumption == Assumption::Structure
            || (operation != 0 && assumption == Assumption::FixnumOrOctets);
        misses.operations[misses.count] = (if repair { operation } else { 0 }, assumption);
        misses.count += 1;
        if misses.count < misses.operations.len() {
            return;
        }
        // A shared layout guard has no single Core site. The next
        // compilation uses local accessor fallbacks for the entire body.
        let repairable = misses
            .operations
            .iter()
            .all(|&(site, kind)| site != 0 || kind == Assumption::Structure);
        // A stale frame must not reset a newer entry's heat or policy.
        if self.code.demote(id).is_err() {
            return;
        }
        super::live::trace_live(format_args!(
            "body {owner} went back to T1 after guesses missed at Core sites {:?}{}",
            self.code.bodies[id]
                .version
                .misses
                .as_ref()
                .map(|m| m.operations.map(|(site, _)| site)),
            if repairable { "" } else { ", for good" }
        ));
        if !repairable {
            self.retire_input(owner);
            return;
        }
        let next = match self.code.bodies[owner].version.retry {
            HelperRetry::Initial => HelperRetry::Selective,
            HelperRetry::Selective => HelperRetry::Generic,
            HelperRetry::Generic => return,
        };
        // Keep the exhausted log on the candidate for late exits. Only the
        // baseline's copy is used to filter the next compilation request.
        let failed = &self.code.bodies[id].version.misses;
        let filter = if next == HelperRetry::Selective {
            failed.clone()
        } else {
            None
        };
        let baseline = &mut self.code.bodies[owner].version;
        baseline.misses = filter;
        baseline.retry = next;
        self.code.retire_helper_heat(definition);
    }

    pub(super) fn grow_pool(&mut self) -> Result<(), LoadError> {
        let code = &mut self.code;
        let limit = POOL_BYTES / size_of::<AtomicUsize>();
        if code.slots >= limit {
            return Err(LoadError::Memory);
        }
        let extra = code.slots.min(limit - code.slots);
        code.epochs
            .try_reserve_exact(extra)
            .map_err(|_| LoadError::Memory)?;
        // Both ends are multiples of the native protection granule.
        code.protect(
            code.slots * size_of::<AtomicUsize>(),
            extra * size_of::<AtomicUsize>(),
            RW,
        )?;
        code.epochs
            .resize_with(code.slots + extra, Default::default);
        code.slots += extra;
        Ok(())
    }

    pub(super) fn update_roots(&self, pc: usize, values: &[usize]) {
        if pc.wrapping_sub(self.code.base.as_ptr().addr()) < self.code.next {
            self.collections.set(self.collections.get() + 1);
        }
        for (slot, value) in self.gc_roots().zip(values) {
            if slot.load(Ordering::Relaxed) != *value {
                slot.store(*value, Ordering::Relaxed);
                self.moves.set(self.moves.get() + 1);
            }
        }
    }

    // Runtime symbol cells live outside the image literal pool. Include
    // both the ordinary function and its SETF writer during relocation.
    pub(super) fn gc_roots(&self) -> impl Iterator<Item = &AtomicUsize> {
        self.roots()
            .chain(self.functions.values().flat_map(|pair| pair.iter()))
    }

    pub(super) fn roots(&self) -> impl Iterator<Item = &AtomicUsize> {
        (0..self.used).map(|i| self.code.slot(i).unwrap())
    }

    /// The body containing `pc`. Bodies are installed at increasing
    /// offsets, so a binary search finds it.
    pub(super) fn lookup(&self, pc: usize) -> Option<CodeRange<'_>> {
        let offset = pc.checked_sub(self.code.base.as_ptr().addr())?;
        let i = self.code.bodies.partition_point(|b| b.start <= offset).checked_sub(1)?;
        let body = &self.code.bodies[i];
        (body.len != 0 && offset - body.start <= body.len).then(|| CodeRange {
            start: self.code.base.as_ptr().addr() + body.start,
            len: body.len,
            metadata: &body.metadata,
        })
    }

    pub(super) fn ranges(&self) -> impl Iterator<Item = CodeRange<'_>> + Clone {
        self.code.bodies.iter().filter(|body| body.len != 0).map(|body| CodeRange {
            start: self.code.base.as_ptr().addr() + body.start,
            len: body.len,
            metadata: &body.metadata,
        })
    }

    fn install(
        &mut self,
        heap: &ConsSpace,
        code: usize,
        pools: usize,
        bounds: &[usize],
    ) -> Result<usize, LoadError> {
        use std::borrow::Cow;
        let bytes = match bounds {
            [start, end] if (start | end) & 1 == 0 => Cow::Borrowed(
                heap.objects
                    .octet_slice(code)
                    .and_then(|v| v.get(start >> 1..end >> 1))
                    .ok_or(LoadError::Bounds)?,
            ),
            [] => Cow::Owned(
                (0..)
                    .map_while(|i| heap.element(code, i))
                    .map(|word| {
                        if word & 1 == 0 {
                            u8::try_from(word >> 1).map_err(|_| LoadError::Format)
                        } else {
                            Err(LoadError::Format)
                        }
                    })
                    .collect::<Result<Vec<_>, _>>()?,
            ),
            _ => return Err(LoadError::Format),
        };
        // FASL preflight checks every body before the first load action.
        // NIL pools request validation without allocating slots or code.
        if pools == heap.nil() {
            self.code.helper_text = None;
            let valid = match bounds {
                [start, _] => self.preflight.check(start >> 1, &bytes),
                _ => crate::object::verify(&bytes).is_ok(),
            };
            return Ok(if valid { code } else { heap.nil() });
        }
        if let [start, _] = bounds
            && !self.preflight.spans.is_empty()
            && let Some(data) = heap.objects.octet_slice(code)
        {
            self.preflight.refill(start >> 1, data);
        }
        let id = if let [start, _] = bounds
            && let Some(obj) = self.preflight.take(start >> 1, &bytes)
        {
            self.link_observed(obj, Some((heap, pools)), None, &[], true)?
        } else {
            self.code.helper_text = None;
            self.link_body(crate::object::verify(&bytes)?, Some((heap, pools)), None)?
        };
        let result = self.code.callable(id)?;
        #[cfg(target_os = "linux")]
        self.code.register_code();
        if let Some(objects) = &mut self.recording {
            objects.push(Recorded {
                id,
                bytes: RecordedCode::Owned(bytes.into_owned()),
                slots: self.last_plan.clone(),
                used: self.used,
            })
        }
        Ok(result)
    }

    /// The Core to save with body ID, if the T2 compiler still has it.
    pub(super) fn saved_live(&self, id: usize) -> Option<SavedLive> {
        if let Some(bytes) = self.live_leaves.get(&id) {
            return Some(SavedLive::Leaf(bytes.clone()));
        }
        let counter = self.code.bodies.get(id)?.counter?;
        let (owner, input) = self.live_inputs.get(&counter.as_ptr().addr())?;
        (*owner == id && !input.leaf_only).then(|| SavedLive::Input {
            bytes: input.bytes.clone(),
            dispatch: input.dispatch.as_ref().map(|d| (d.profile, d.state)),
            slots: input.slots.iter().map(|(&(pool, index), &slot)| (pool as u32, index, slot)).collect(),
        })
    }

    #[cfg(test)]
    pub(super) fn link(
        &mut self,
        bytes: &[u8],
        source: Option<(&ConsSpace, usize)>,
    ) -> Result<usize, LoadError> {
        self.link_verified(crate::object::verify(bytes)?, source)
    }

    pub(super) fn link_verified(
        &mut self,
        obj: Verified<'_>,
        source: Option<(&ConsSpace, usize)>,
    ) -> Result<usize, LoadError> {
        let id = self.link_body(obj, source, None)?;
        self.code.callable(id)
    }

    // Live imports are #(base-symbol writer-p resolver). FASLs carry only
    // symbolic names. Never use the current callable as the key: aliases
    // can be rebound independently. A moving symbol carries the stable
    // address of its pair, while a pinned symbol is its own key.
    fn named_slot(
        &mut self,
        heap: &ConsSpace,
        import: usize,
        resolver: usize,
        pending: &mut NamedSlots,
        next: &mut u32,
    ) -> Result<Option<u32>, LoadError> {
        let symbol = heap.element(import, 0).ok_or(LoadError::Format)?;
        let writer = heap.element(import, 1).ok_or(LoadError::Format)? != heap.nil();
        let key = heap.objects.symbol_link_key(symbol).unwrap_or(symbol);
        let name = (key, writer);
        if let Some(&slot) = self.named_slots.get(&name).or_else(|| pending.get(&name)) {
            return Ok(Some(slot));
        }
        let Some(pair) = self.functions.get(&key) else {
            return Ok(None);
        };
        let bound = pair[usize::from(writer)].load(Ordering::Acquire);
        let target = if bound == 0 { resolver } else { bound };
        let slot = *next;
        if slot as usize + 1 >= self.code.slots {
            self.grow_pool()?;
        }
        // Publish the indices only after the entire body links. A failed
        // install leaves both slots outside the traced prefix for reuse.
        self.code.slot(slot)?.store(target, Ordering::Relaxed);
        self.code.slot(slot + 1)?.store(resolver, Ordering::Relaxed);
        pending.insert(name, slot);
        *next += 2;
        Ok(Some(slot))
    }

    fn link_body(
        &mut self,
        obj: Verified<'_>,
        source: Option<(&ConsSpace, usize)>,
        baseline: Option<usize>,
    ) -> Result<usize, LoadError> {
        self.link_observed(obj, source, baseline, &[], false)
    }

    fn link_observed(
        &mut self,
        mut obj: Verified<'_>,
        source: Option<(&ConsSpace, usize)>,
        baseline: Option<usize>,
        children: &[usize],
        fasl: bool,
    ) -> Result<usize, LoadError> {
        // All four pool references use RIP-relative loads. Keep the actual
        // tagged objects, including uninterned symbols, in traced RW slots.
        // Never reconstruct compiler identities from printed names.
        let mut pending = std::collections::BTreeMap::new();
        let mut next = self.used;
        let mut available = self.free_slots.len();
        let mut reused = Vec::new();
        let mut indices = std::collections::BTreeMap::new();
        let replay = self.replay.take();
        let mut replayed = 0;
        self.last_plan.clear();
        // The T2 compiler starts from the body's Core, and can use an
        // entry of its pools that the T1 body does not. A body that can
        // be promoted links every entry, after the ones T1 names.
        let mut unnamed = Vec::new();
        if replay.is_none()
            && baseline.is_none()
            && let Some((heap, pools)) = source
            && let Some(bytes) = heap.element(pools, 4).and_then(|v| heap.objects.octet_slice(v))
            && bytes.len() <= 64 * 1024
            && heap
                .element(pools, 5)
                .and_then(|v| heap.objects.octet_slice(v))
                .is_none_or(|leaf| leaf.len() > MAX_LIVE_CALLEE_BYTES)
        {
            for pool in 0..4 {
                let Some(table) = heap.element(pools, pool) else { continue };
                let mut index = 0u32;
                while index < 4096 && heap.element(table, index as usize).is_some() {
                    unnamed.push((pool, index));
                    index += 1;
                }
            }
        }
        let named = obj.patches.iter_mut().map(|(_, patch)| Ok(patch));
        for item in named.chain(unnamed.into_iter().map(Err)) {
            let (mut patch, key) = match item {
                Ok(patch) => {
                    let key = match *patch {
                Destination::Local(_) | Destination::Profile { .. } => continue,
                Destination::Inline(_) if baseline.is_some() && !children.is_empty() => continue,
                // A checked increment resumes the original helper before
                // ADD. Match the restored frame to its actual T1 owner.
                Destination::Resume(_, Phase::Before, Some(bytes))
                    if baseline.is_some_and(|id| {
                        self.code.bodies[id].metadata.frame.tagged_end == bytes
                    }) =>
                {
                    continue;
                }
                Destination::Slot(i) => (0, i),
                Destination::Symbol(i) => (1, i),
                Destination::String(i) => (2, i),
                Destination::Literal(i) => (3, i),
                _ => return Err(LoadError::Fixup),
                    };
                    (Some(patch), key)
                }
                Err(key) if indices.contains_key(&key) => continue,
                Err(key) => (None, key),
            };
            // A saved image links each body again with the slots it had.
            // The pool's values come back from the saved roots.
            if let Some(plan) = &replay {
                let slot = *plan.get(replayed).ok_or(LoadError::Format)?;
                replayed += 1;
                while slot as usize + 1 >= self.code.slots {
                    self.grow_pool()?;
                }
                next = next.max(slot + 1);
                // The first patch for a key chose its slot, as below.
                indices.entry(key).or_insert(slot);
                self.last_plan.push(slot);
                if let Some(patch) = patch.as_deref_mut() {
                    *patch = Destination::Slot(slot);
                }
                continue;
            }
            let slot = if let Some(&slot) = indices.get(&key) {
                slot
            } else {
                // Restore links helpers before their pinned identities can be
                // resolved. Fill the pool from relocated roots before entry.
                let value = if let Some((heap, pools)) = source {
                    let value = heap
                        .element(pools, key.0)
                        .and_then(|v| heap.element(v, key.1 as usize))
                        .ok_or(LoadError::Bounds)?;
                    if key.0 != 0 || value & TAG_MASK as usize == CALLABLE_TAG as usize {
                        value
                    } else {
                        let resolver = heap.element(value, 2).ok_or(LoadError::Format)?;
                        if resolver & TAG_MASK as usize != CALLABLE_TAG as usize {
                            return Err(LoadError::Format);
                        }
                        if let Some(slot) =
                            self.named_slot(heap, value, resolver, &mut pending, &mut next)?
                        {
                            indices.insert(key, slot);
                            if let Some(patch) = patch.as_deref_mut() {
                                self.last_plan.push(slot);
                                *patch = Destination::Slot(slot);
                            }
                            continue;
                        }
                        resolver
                    }
                } else {
                    0
                };
                let slot = if available > 0 && (!fasl || self.preflight.pending.is_empty()) {
                    available -= 1;
                    self.free_slots[available]
                } else {
                    if next as usize == self.code.slots {
                        self.grow_pool()?;
                    }
                    next += 1;
                    next - 1
                };
                if slot < self.used {
                    // A failed link must leave holes unrooted.
                    reused.push((slot, value));
                } else {
                    self.code.slot(slot)?.store(value, Ordering::Relaxed);
                }
                indices.insert(key, slot);
                slot
            };
            if let Some(patch) = patch.as_deref_mut() {
                self.last_plan.push(slot);
                *patch = Destination::Slot(slot);
            }
        }
        if replay.as_ref().is_some_and(|plan| plan.len() != replayed) {
            return Err(LoadError::Format);
        }
        // Literal zero is valid. The linker must not interpret it as an
        // unresolved named call. Publish only after verification and W^X.
        let run = (fasl && cfg!(all(target_os = "linux", target_arch = "x86_64"))).then_some(Run {
            upcoming: &self.preflight.pending,
            slots: &self.last_plan,
            first: self.used,
            step: next - self.used,
        });
        let id =
            self.code
                .install_body(obj, baseline, children, super::LinkMode::Helper(run), 0)?;
        if let Some(saved) = self.replay_live.take() {
            match saved {
                SavedLive::Leaf(bytes) => {
                    self.live_leaves.insert(id, bytes);
                }
                SavedLive::Input { bytes, dispatch, slots } => {
                    // The T1 body names only the entries it uses.
                    for (pool, index, slot) in slots {
                        indices.entry((pool as usize, index)).or_insert(slot);
                    }
                    if let Some(counter) = self.code.bodies[id].counter {
                        self.live_inputs.insert(
                            counter.as_ptr().addr(),
                            (
                                id,
                                LiveInput {
                                    leaf_only: false,
                                    dispatch: dispatch.map(|(profile, state)| LiveDispatch {
                                        profile,
                                        state,
                                        observed: Default::default(),
                                    }),
                                    path: Default::default(),
                                    bytes,
                                    slots: indices,
                                },
                            ),
                        );
                    }
                }
            }
        } else if baseline.is_none()
            && let Some((heap, pools)) = source
            && let Some(data) = heap.element(pools, 5)
            && let Some(bytes) = heap.objects.octet_slice(data)
            && bytes.len() <= MAX_LIVE_CALLEE_BYTES
        {
            self.live_leaves.insert(id, bytes.to_vec());
        } else if baseline.is_none()
            && let Some(counter) = self.code.bodies[id].counter
            && let Some((heap, pools)) = source
            && let Some(data) = heap.element(pools, 4)
            && let Some(bytes) = heap.objects.octet_slice(data)
            && bytes.len() <= 64 * 1024
        {
            let literal = |i| {
                let word = heap.element(pools, i)?;
                let index = u32::try_from(word >> 1).ok()?;
                indices.get(&(3, index)).copied()
            };
            let dispatch = literal(6).zip(literal(7)).map(|(profile, state)| LiveDispatch {
                profile,
                state,
                observed: Default::default(),
            });
            self.live_inputs.insert(
                counter.as_ptr().addr(),
                (
                    id,
                    LiveInput {
                        leaf_only: false,
                        dispatch,
                        path: Default::default(),
                        bytes: bytes.to_vec(),
                        slots: indices,
                    },
                ),
            );
        }
        self.named_slots.extend(pending);
        for (slot, value) in reused {
            self.code.slot(slot).unwrap().store(value, Ordering::Relaxed);
        }
        if baseline.is_some() && !self.last_plan.is_empty() {
            self.optimized_slots.insert(id, self.last_plan.clone());
        }
        self.free_slots.truncate(available);
        self.used = next;
        Ok(id)
    }
}

// EQUALP can compare whole blocks only when both logical elements are
// octets. Views and mixed representations need ordinary Lisp comparison.
fn equal_octets(heap: &ConsSpace, args: &[usize]) -> Option<usize> {
    // A mask selects the significant bits of two independent regions.
    // The FASL reader uses this to match previously validated records.
    let (left, right, start, count, other, mask) = match *args {
        [a, b, i, n] => (a, b, i, n, i, None),
        [a, b, i, n, j, m] => (a, b, i, n, j, Some(m)),
        _ => return None,
    };
    if (start | other | count) & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let (start, n) = (start >> 1, count >> 1);
    let a = heap.objects.octet_slice(left)?.get(start..)?.get(..n)?;
    let b = heap
        .objects
        .octet_slice(right)?
        .get(other >> 1..)?
        .get(..n)?;
    let equal = if let Some(m) = mask {
        let bits = heap.objects.octet_slice(m)?.get(..n)?;
        a.iter()
            .zip(b)
            .zip(bits)
            .fold(0, |diff, ((&x, &y), &mask)| diff | ((x ^ y) & mask))
            == 0
    } else {
        a == b
    };
    // Same result convention as EQUAL-CHARACTERS.
    Some(if equal { 2 } else { 4 })
}

// Bound non-polling work. A small temporary keeps the two heap borrows
// disjoint even when copying overlapping ranges of the same leaf object.
fn copy_octets(heap: &mut ConsSpace, args: &[usize]) -> Option<usize> {
    let &[dst, to, src, from, count] = args else {
        return None;
    };
    if (to | from | count) & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let n = count >> 1;
    let mut block = [0u8; 4096];
    let bytes = heap.objects.octet_slice(src)?.get(from >> 1..)?.get(..n)?;
    block[..n].copy_from_slice(bytes);
    let out = heap
        .objects
        .octet_slice_mut(dst)?
        .get_mut(to >> 1..)?
        .get_mut(..n)?;
    out.copy_from_slice(&block[..n]);
    Some(dst)
}

/// Check the layout before reading the tagged length. Callers supply
/// live tagged values and must finish using the payload before polling.
unsafe fn character_span(
    value: usize,
    start: usize,
    n: usize,
    write: bool,
) -> Option<(*mut usize, u32)> {
    use crate::abi::{BMP_STRING_LAYOUT, LATIN1_STRING_LAYOUT, LITERAL_STRING_SIZE, STRING_LAYOUT};
    if value & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let base = std::ptr::with_exposed_provenance_mut::<usize>(value - HEAP_TAG as usize);
    let header = unsafe { base.read() };
    let layout = header as u32;
    if !matches!(
        layout,
        STRING_LAYOUT | LATIN1_STRING_LAYOUT | BMP_STRING_LAYOUT
    ) || (write
        && (layout == BMP_STRING_LAYOUT || (header >> SIZE_SHIFT) as u32 & LITERAL_STRING_SIZE != 0))
    {
        return None;
    }
    let len = unsafe { base.add(1).read() } >> 1;
    (start.checked_add(n)? <= len).then(|| (unsafe { base.add(2) }, layout))
}

/// Hash a flat prefix using the EQUAL table's 32-bit recurrence. Live
/// tagged inputs remain pinned for the duration of this nonpolling call.
unsafe fn hash_characters(args: &[usize]) -> Option<usize> {
    use crate::abi::{BMP_STRING_LAYOUT, LATIN1_STRING_LAYOUT, STRING_LAYOUT};
    let &[string, count] = args else {
        return None;
    };
    if count & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let n = count >> 1;
    let (ptr, layout) = unsafe { character_span(string, 0, n, false)? };
    fn hash<T: Copy + Into<u32>>(lanes: &[T]) -> u32 {
        lanes.iter().fold(lanes.len() as u32, |h, &c| {
            h.wrapping_mul(137).wrapping_add(c.into())
        })
    }
    // The payload starts on a word boundary and contains at least n lanes.
    let h = unsafe {
        match layout {
            LATIN1_STRING_LAYOUT => hash(std::slice::from_raw_parts(ptr.cast::<u8>(), n)),
            BMP_STRING_LAYOUT => hash(std::slice::from_raw_parts(ptr.cast::<u16>(), n)),
            STRING_LAYOUT => hash(std::slice::from_raw_parts(ptr.cast::<u32>(), n)),
            _ => unreachable!(),
        }
    };
    // INSTALL-CODE reserves zero for a pending transfer.
    Some((h as usize + 1) << 1)
}

/// Compare equally encoded spans without decoding individual characters.
/// Return fixnum one for equal, two for different and NIL for fallback.
/// INSTALL-CODE reserves a zero return word for a pending transfer.
unsafe fn equal_characters(args: &[usize]) -> Option<usize> {
    use crate::abi::{BMP_STRING_LAYOUT, LATIN1_STRING_LAYOUT, STRING_LAYOUT};
    let &[left, a, right, b, count] = args else {
        return None;
    };
    if (a | b | count) & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let (a, b, n) = (a >> 1, b >> 1, count >> 1);
    let (x, layout) = unsafe { character_span(left, a, n, false)? };
    let (y, other) = unsafe { character_span(right, b, n, false)? };
    if layout != other {
        return None;
    }
    let width = match layout {
        LATIN1_STRING_LAYOUT => 1,
        BMP_STRING_LAYOUT => 2,
        STRING_LAYOUT => 4,
        _ => unreachable!(),
    };
    // Both ranges are within initialized payloads. Shared slices can overlap.
    unsafe {
        let x = std::slice::from_raw_parts(x.cast::<u8>().add(a * width), n * width);
        let y = std::slice::from_raw_parts(y.cast::<u8>().add(b * width), n * width);
        Some(if x == y { 2 } else { 4 })
    }
}

/// Try a bounded copy into a fresh flat string. Check the entire range
/// before allocating. No call can move the input until the next poll.
pub(super) unsafe fn short_string_copy(
    exec: &mut Execution,
    mode: u32,
    source: usize,
    start: usize,
    end: usize,
) -> Option<usize> {
    use crate::abi::{BMP_STRING_LAYOUT, LATIN1_STRING_LAYOUT, STRING_LAYOUT};
    if exec.parallel || start & 1 != 0 {
        return None;
    }
    let (data, layout) = unsafe { character_span(source, 0, 0, false)? };
    let size = unsafe { data.sub(1).read() };
    let end = if end == exec.nil { size } else { end };
    if end & 1 != 0 || end > size {
        return None;
    }
    let n = end.checked_sub(start)? >> 1;
    if n > 64 {
        return None;
    }
    let start = start >> 1;
    // This shortcut only produces CHARACTER strings. SUBSEQ must keep
    // the element type of a writable BASE-STRING, including empty slices.
    if layout == LATIN1_STRING_LAYOUT && unsafe { character_span(source, 0, 0, true) }.is_some() {
        return None;
    }
    // Snapshot the source before borrowing its arena for allocation.
    // Only the prefix we fill is ever passed to the allocator.
    let mut temp = [std::mem::MaybeUninit::<u32>::uninit(); 64];
    let dst = temp.as_mut_ptr().cast::<u32>();
    if mode == 7 && layout == STRING_LAYOUT {
        unsafe { std::ptr::copy_nonoverlapping(data.cast::<u32>().add(start), dst, n) };
    } else {
        for (i, slot) in temp[..n].iter_mut().enumerate() {
            let ch = unsafe {
                match layout {
                    STRING_LAYOUT => data.cast::<u32>().add(start + i).read(),
                    LATIN1_STRING_LAYOUT => data.cast::<u8>().add(start + i).read() as u32,
                    BMP_STRING_LAYOUT => data.cast::<u16>().add(start + i).read() as u32,
                    _ => unreachable!(),
                }
            };
            slot.write(match mode {
                7 => ch,
                _ if ch > 127 => return None,
                8 => (ch as u8).to_ascii_uppercase() as u32,
                9 => (ch as u8).to_ascii_lowercase() as u32,
                _ => return None,
            });
        }
    }
    // Both paths initialized exactly n lanes, including for the empty span.
    let chars = unsafe { std::slice::from_raw_parts(temp.as_ptr().cast::<u32>(), n) };
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    let (value, due) = objects.ready_string_copy(chars)?;
    Some(allocation_result(exec, Some(value), due))
}

/// Copy at most 16 KiB without polling. The caller supplies live tagged
/// arguments. No pointer into either object escapes this noncollecting call.
unsafe fn copy_characters(args: &[usize]) -> Option<usize> {
    use crate::abi::{BMP_STRING_LAYOUT, LATIN1_STRING_LAYOUT, STRING_LAYOUT};
    let &[dst, to, src, from, count] = args else {
        return None;
    };
    if (to | from | count) & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let (to, from, n) = (to >> 1, from >> 1, count >> 1);
    let (out, target) = unsafe { character_span(dst, to, n, true)? };
    let (input, layout) = unsafe { character_span(src, from, n, false)? };
    if target == LATIN1_STRING_LAYOUT {
        // Narrowing must use checked character stores in Lisp.
        if layout != LATIN1_STRING_LAYOUT {
            return None;
        }
        unsafe { std::ptr::copy(input.cast::<u8>().add(from), out.cast::<u8>().add(to), n) };
        return Some(dst);
    }
    // Lanes are in memory order on both endian targets. Equal-width
    // strings can overlap, and ptr::copy has memmove semantics.
    unsafe {
        let out = out.cast::<u32>().add(to);
        match layout {
            STRING_LAYOUT => std::ptr::copy(input.cast::<u32>().add(from), out, n),
            LATIN1_STRING_LAYOUT => {
                for i in 0..n {
                    out.add(i)
                        .write(input.cast::<u8>().add(from + i).read() as u32);
                }
            }
            BMP_STRING_LAYOUT => {
                for i in 0..n {
                    out.add(i)
                        .write(input.cast::<u16>().add(from + i).read() as u32);
                }
            }
            _ => unreachable!(),
        }
    }
    Some(dst)
}

// A linear byte map need not be a reflected CRC. For the latter, each
// successive bit towards the low end advances the previous basis vector
// by one reflected step. Entry 128 is the feedback polynomial itself.
#[cfg(target_arch = "x86_64")]
fn reflected_table(table: &[u32; 256]) -> bool {
    let polynomial = table[128];
    (1..8).all(|i| {
        let x = table[1 << i];
        table[1 << (i - 1)] == (x >> 1) ^ if x & 1 == 0 { 0 } else { polynomial }
    })
}

// The caller has verified all entries and checked PCLMULQDQ support.
#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "pclmulqdq")]
unsafe fn fold_bytes(table: &[u32; 256], bytes: &[u8], state: u32) -> u32 {
    use std::arch::x86_64::*;

    // Let F advance one zero bit. Folding a little-endian block over
    // D bits multiplies its halves by F^D(1) and F^(D-64)(1). A set
    // bit j shifts that contribution left j places, so the final byte
    // reduction advances it j fewer steps. Derive both multipliers
    // directly from the table, without assuming a particular CRC.
    let step = |x: u32| (x >> 8) ^ table[x as u8 as usize];
    let advance = |x: u32, n: usize| (0..n).fold(x, |v, _| step(v));
    let at8 = advance(1, 8);
    let at16 = advance(at8, 8);
    let at56 = advance(at16, 40);
    let at64 = advance(at56, 8);
    let far = _mm_set_epi64x(at56.into(), at64.into());
    let near = _mm_set_epi64x(at8.into(), at16.into());
    let fold = |x, k, next| {
        let lo = _mm_clmulepi64_si128::<0x00>(x, k);
        let hi = _mm_clmulepi64_si128::<0x11>(x, k);
        _mm_xor_si128(_mm_xor_si128(lo, hi), next)
    };
    // Unaligned loads stay inside the exact 16-byte subarrays.
    let load = |b: &[u8; 16]| unsafe { _mm_loadu_si128(b.as_ptr().cast()) };
    let (blocks, tail) = bytes.as_chunks::<16>();
    let (groups, rest) = blocks.as_chunks::<4>();
    let mut lanes = groups[0].each_ref().map(load);
    lanes[0] = _mm_xor_si128(lanes[0], _mm_cvtsi32_si128(state as i32));
    for group in &groups[1..] {
        for i in 0..4 {
            lanes[i] = fold(lanes[i], far, load(&group[i]));
        }
    }
    let mut last = lanes[0];
    for &lane in &lanes[1..] {
        last = fold(last, near, lane);
    }
    for block in rest {
        last = fold(last, near, load(block));
    }
    let mut final_bytes = [0u8; 16];
    // The destination has exactly one full vector of writable space.
    unsafe { _mm_storeu_si128(final_bytes.as_mut_ptr().cast(), last) };
    final_bytes
        .iter()
        .chain(tail)
        .fold(0, |x, &b| step(x ^ u32::from(b)))
}

// A reflected byte recurrence has the form
//   state' = (state >> 8) ^ table[(state as u8) ^ byte].
// If the table is linear over XOR, distribute eight updates over the
// eight input bytes. Derive the slices from the actual table each time:
// even a dynamically bound or modified table can be used if it passes.
fn xor_bytes(words: &[u16], bytes: &[u8], mut state: u32) -> Option<u32> {
    let mut slices = [[0u32; 256]; 8];
    let first = &mut slices[0];
    for (entry, pair) in first.iter_mut().zip(words.get(..512)?.chunks_exact(2)) {
        *entry = (u32::from(pair[0]) << 16) | u32::from(pair[1]);
    }
    // Check each new basis vector against the span of earlier ones.
    if first[0] != 0 {
        return None;
    }
    for bit in 0..8 {
        let n = 1 << bit;
        for j in 1..n {
            if first[n + j] != first[n] ^ first[j] {
                return None;
            }
        }
    }
    #[cfg(target_arch = "x86_64")]
    if bytes.len() >= 64 && std::is_x86_feature_detected!("pclmulqdq") && reflected_table(first) {
        return Some(unsafe { fold_bytes(first, bytes, state) });
    }
    for i in 1..8 {
        for j in 0..256 {
            let x = slices[i - 1][j];
            slices[i][j] = (x >> 8) ^ slices[0][x as u8 as usize];
        }
    }
    let mut chunks = bytes.chunks_exact(8);
    for chunk in &mut chunks {
        let x = state ^ u32::from_le_bytes(chunk[..4].try_into().unwrap());
        state = slices[7][x as u8 as usize]
            ^ slices[6][(x >> 8) as u8 as usize]
            ^ slices[5][(x >> 16) as u8 as usize]
            ^ slices[4][(x >> 24) as usize]
            ^ slices[3][chunk[4] as usize]
            ^ slices[2][chunk[5] as usize]
            ^ slices[1][chunk[6] as usize]
            ^ slices[0][chunk[7] as usize];
    }
    for &byte in chunks.remainder() {
        state = (state >> 8) ^ slices[0][(state as u8 ^ byte) as usize];
    }
    Some(state)
}

fn xor_block(heap: &ConsSpace, args: &[usize]) -> Option<usize> {
    let &[high, low, index, counter, end, vector, table] = args else {
        return None;
    };
    if (high | low | index | counter | end) & 1 != 0
        || high >> 1 > 65535
        || low >> 1 > 65535
        || (end as isize) < 0
    {
        return None;
    }
    let n = ((end.checked_sub(counter)?) >> 1).min(32768);
    if n < 1024 {
        return None;
    }
    let bytes = heap
        .objects
        .octet_slice(vector)?
        .get(index >> 1..)?
        .get(..n)?;
    let words = heap.objects.u16_slice(table)?;
    let state = xor_bytes(words, bytes, ((high << 15) | (low >> 1)) as u32)?;
    // Tagged fixnum result packs the progress above the 32-bit state.
    Some((n << 33) | ((state as usize) << 1))
}

fn adler_block(heap: &ConsSpace, args: &[usize]) -> Option<usize> {
    let &[vector, start, end, state] = args else {
        return None;
    };
    if (start | end | state) & 1 != 0 || state >> 1 > u32::MAX as usize {
        return None;
    }
    let bytes = heap
        .objects
        .octet_slice(vector)
        .and_then(|v| v.get(start >> 1..end >> 1))
        .filter(|v| v.len() <= 65536)?;
    if bytes.is_empty() {
        return Some(state);
    }
    // Even with all octets set, A fits 24 bits and B fits 40.
    let mut a = (state >> 1) & 0xffff;
    let mut b = state >> 17;
    let mut tail = bytes;
    if bytes.len() >= 128 {
        // Sum 16 independent columns so the inner loop can vectorize.
        // The 64 KiB input limit bounds each column to 4096 octets,
        // so even its prefix sum fits u32 (255 * 4096 * 4097 / 2).
        let (rows, rest) = bytes.as_chunks::<16>();
        let mut sums = [0u32; 16];
        let mut prefixes = [0u32; 16];
        for row in rows {
            for i in 0..16 {
                sums[i] += u32::from(row[i]);
                prefixes[i] += sums[i];
            }
        }
        // B includes the initial A once per byte. Within each row,
        // column i contributes to 16 - i prefixes, then all 16 in
        // every later row.
        b += a * rows.len() * 16;
        for i in 0..16 {
            a += sums[i] as usize;
            b += 16 * prefixes[i] as usize - i * sums[i] as usize;
        }
        tail = rest;
    }
    for &byte in tail {
        a += usize::from(byte);
        b += a;
    }
    Some(((b % 65521) << 17) | ((a % 65521) << 1))
}

// Synchronous noncollecting call. The adapter owns the compiler heap and
// suspended frame chain. No native helper can run until we return to Lisp.
lisp_entry! {
pub(super) unsafe fn install(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    if mode == INSTALL_HELPER_MISS {
        // The cold T2 exit passes its PC, never a slice of tagged values.
        if let Some(context) = unsafe { exec.context.cast::<PollContext>().as_mut() }
            && let Some(arena) = context.helpers.as_deref_mut()
        {
            // Low 32 bits are the original Core site. The high half
            // identifies the failed assumption. Unknown kinds block retry.
            let (site, assumption) = match (len as u64) >> 32 {
                0 => (len as u32, Assumption::FixnumOrOctets),
                1 => (len as u32, Assumption::Double),
                2 => (len as u32, Assumption::SimpleVector),
                3 => (len as u32, Assumption::Structure),
                4 => (len as u32, Assumption::U16Vector),
                5 => (len as u32, Assumption::String),
                _ => (0, Assumption::FixnumOrOctets),
            };
            arena.record_miss(ptr.addr(), site, assumption);
        }
        return 0;
    }
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    // Bounded leaf operations also serve standalone compiled Lisp. They
    // neither allocate conses nor require permission to install code.
    if mode == 9 {
        // Packed pool literals still have Lisp element type CHARACTER.
        if let &[value] = args
            && let Some((_, crate::abi::LATIN1_STRING_LAYOUT)) =
                unsafe { character_span(value, 0, 0, true) }
        {
            return value;
        }
        return exec.nil;
    }
    if mode == 8 {
        // A concurrent writer could invalidate the table between reads.
        if exec.parallel {
            return exec.nil;
        }
        let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
        return xor_block(heap, args).unwrap_or(exec.nil);
    }
    if mode == 7 {
        let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
        return equal_octets(heap, args).unwrap_or(exec.nil);
    }
    if mode == 6 {
        return unsafe { hash_characters(args) }.unwrap_or(exec.nil);
    }
    if mode == 5 {
        return unsafe { equal_characters(args) }.unwrap_or(exec.nil);
    }
    if mode == 4 {
        return unsafe { copy_characters(args) }.unwrap_or(exec.nil);
    }
    if mode == 2 {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        return copy_octets(heap, args).unwrap_or_else(|| heap.nil());
    }
    let result = (|| {
        let context =
            unsafe { exec.context.cast::<PollContext>().as_mut() }.ok_or(LoadError::Format)?;
        let arena = context.helpers.as_deref_mut().ok_or(LoadError::Format)?;
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        heap.advance(exec.cons_next);
        if mode == 1 {
            return Ok(adler_block(heap, args).unwrap_or_else(|| heap.nil()));
        }
        #[cfg(target_family = "wasm")]
        if let (0, &[old, new]) = (mode, args) {
            return super::wasm::replace(arena, exec.nil, old, new);
        }
        let (0, &[code, pools, ref bounds @ ..]) = (mode, args) else {
            return Err(LoadError::Format);
        };
        let started = super::events::begin();
        let installed = arena.install(heap, code, pools, bounds)?;
        super::events::finish(
            "install",
            heap.objects.octet_slice(code).map_or(0, |b| b.len()),
            started,
        );
        Ok(installed)
    })();
    result.unwrap_or_else(|error| {
        // EGCL_TRACE_INSTALL=1 says why the installer refused an object.
        #[cfg(not(target_family = "wasm"))]
        if std::env::var_os("EGCL_TRACE_INSTALL").is_some() {
            eprintln!("egcl: install refused: {error:?}");
        }
        exec.pending = if error == LoadError::Memory {
            exec.storage_error
        } else {
            exec.type_error
        };
        0
    })
}
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::verify::Target;

    #[test]
    fn arm64_helper_guard_preserves_the_verified_compare_and_branch() {
        let mut code = 0xd503201fu32.to_le_bytes().repeat(5);
        for word in [0x90000009u32, 0xf9400129, 0x90000010, 0xf9400210, 0xeb10013f, 0x54000001] {
            code.extend(word.to_le_bytes());
        }
        let patch = |bytes: &mut [u8], cmp| {
            patch_guard(Target::LinuxArm64, bytes, 20, cmp, 0xdef0_9abc_5678_1234, 3)
        };
        let mut bad = code.clone();
        bad[16] ^= 1;
        assert!(patch(&mut bad, 28).is_err());
        assert!(patch(&mut code, 27).is_err());
        assert!(patch(&mut code[..35], 28).is_err());
        patch(&mut code, 28).unwrap();
        let expected = [
            0xd2824689u32, 0xf2aacf09, 0xf2d35789, 0xf2fbde09, 0xc8dffd29,
            0xd2800070, 0xf2a00010, 0xf2c00010, 0xf2e00010, 0xeb10013f, 0x54000001,
        ];
        assert_eq!(code, expected.into_iter().flat_map(u32::to_le_bytes).collect::<Vec<_>>());
    }

    #[test]
    fn adler_blocks_match_serial_prefix_sums() {
        let mut heap = ConsSpace::new(16);
        let v = heap.octets(65539, 255).unwrap();
        for varied in [false, true] {
            if varied {
                let bytes = heap.objects.octet_slice_mut(v).unwrap();
                for (i, x) in bytes.iter_mut().enumerate() {
                    *x = (37 * i + i / 17) as u8;
                }
            }
            let bytes = &heap.objects.octet_slice(v).unwrap()[3..];
            for seed in [0usize, 1, 0x12345678, 0xffff_ffff] {
                let (mut a, mut b) = (seed & 0xffff, seed >> 16);
                for n in 0..=bytes.len() {
                    if n > 0 {
                        a = (a + usize::from(bytes[n - 1])) % 65521;
                        b = (b + a) % 65521;
                    }
                    if n <= 160 || n >= 65520 || n.is_power_of_two() {
                        let args = [v, 6, (3 + n) << 1, seed << 1];
                        assert_eq!(adler_block(&heap, &args), Some((b << 17) | (a << 1)));
                    }
                }
            }
        }
    }

    #[test]
    fn character_hashes_match_the_lisp_recurrence() {
        use crate::data::PackedString;
        for ch in ['é', '水', '😀'] {
            let text = ch.to_string().repeat(4097);
            let literal = PackedString::literal(&text).unwrap();
            let full = PackedString::filled(4097, ch).unwrap();
            for s in [literal.tagged(), full.tagged()] {
                for n in [0, 1, 11, 4096] {
                    let mut h = n;
                    for _ in 0..n {
                        h = (137 * h + ch as usize) & 0xffff_ffff;
                    }
                    assert_eq!(unsafe { hash_characters(&[s, n << 1]) }, Some((h + 1) << 1));
                }
                assert_eq!(unsafe { hash_characters(&[s, 8194]) }, None);
                assert_eq!(unsafe { hash_characters(&[s, 1]) }, None);
            }
        }
        let short = PackedString::literal("abc").unwrap();
        assert_eq!(unsafe { hash_characters(&[short.tagged(), 8]) }, None);
        assert_eq!(unsafe { hash_characters(&[0, 0]) }, None);
    }

    #[test]
    fn batched_xor_matches_byte_updates_and_rejects_nonlinear_tables() {
        let mut words = [0u16; 512];
        let bytes: Vec<u8> = (0..33000u32)
            .map(|x| (x.wrapping_mul(0x9e3779b9) >> 19) as u8)
            .collect();
        for polynomial in [0xedb88320, 0x82f63b78, 0x4567abcd] {
            for (i, pair) in words.chunks_exact_mut(2).enumerate() {
                let mut x = i as u32;
                for _ in 0..8 {
                    x = (x >> 1) ^ if x & 1 == 0 { 0 } else { polynomial };
                }
                pair[0] = (x >> 16) as u16;
                pair[1] = x as u16;
            }
            for n in (0..=192).chain([1024, 32767, 32768, 32769]) {
                let bytes = &bytes[n % 16..];
                let seed = 0x8123_abcd;
                let expected = bytes[..n].iter().fold(seed, |x, &b| {
                    let i = 2 * (x as u8 ^ b) as usize;
                    (x >> 8) ^ (u32::from(words[i]) << 16) ^ u32::from(words[i + 1])
                });
                assert_eq!(xor_bytes(&words, &bytes[..n], seed), Some(expected));
            }
        }
        for i in [0, 3, 256, 511] {
            words[i] ^= 1;
            assert_eq!(xor_bytes(&words, &bytes, 0), None);
            words[i] ^= 1;
        }
        assert_eq!(xor_bytes(&words[..511], &bytes, 0), None);
    }

    #[test]
    fn xor_blocks_bound_progress_and_check_tagged_inputs() {
        let mut heap = ConsSpace::new(16);
        let bytes = heap.octets(40000, 13).unwrap();
        let words = heap.objects.u16s(512, 0).unwrap();
        let args = [42, 256, 10, 8, 80000, bytes, words];
        assert_eq!(xor_block(&heap, &args), Some(32768 << 33));
        for (slot, value) in [
            (0, 131072),
            (1, 1),
            (2, 20000),
            (3, 80002),
            (4, 0),
            (4, 2054),
            (4, usize::MAX - 1),
            (5, words),
            (6, bytes),
        ] {
            let mut bad = args;
            bad[slot] = value;
            assert_eq!(xor_block(&heap, &bad), None);
        }
    }

    #[test]
    fn octet_comparisons_require_matching_regions_and_bounded_work() {
        let mut heap = ConsSpace::new(16);
        let x = heap.octets(4097, 0).unwrap();
        let y = heap.octets(4097, 0).unwrap();
        heap.objects.octet_slice_mut(y).unwrap()[0] = 1;
        assert_eq!(equal_octets(&heap, &[x, y, 0, 2]), Some(4));
        assert_eq!(equal_octets(&heap, &[x, y, 2, 8192]), Some(2));
        assert_eq!(equal_octets(&heap, &[x, y, 0, 8194]), None);
        assert_eq!(equal_octets(&heap, &[x, y, 4, 8192]), None);
        assert_eq!(equal_octets(&heap, &[x, y, 1, 2]), None);
        assert_eq!(equal_octets(&heap, &[x, y, usize::MAX - 1, 2]), None);
        assert_eq!(equal_octets(&heap, &[x, heap.nil(), 0, 2]), None);
        let mask = heap.octets(2, 0x80).unwrap();
        assert_eq!(equal_octets(&heap, &[y, y, 2, 4, 0, mask]), Some(2));
        heap.objects.octet_slice_mut(y).unwrap()[0] = 0x80;
        assert_eq!(equal_octets(&heap, &[y, y, 2, 4, 0, mask]), Some(4));
        assert_eq!(equal_octets(&heap, &[y, y, 2, 6, 0, mask]), None);
        assert_eq!(equal_octets(&heap, &[y, y, 2, 4, 1, mask]), None);
        assert_eq!(equal_octets(&heap, &[y, y, 2, 4, 8192, mask]), None);
        assert_eq!(equal_octets(&heap, &[y, y, 2, 4, 0, heap.nil()]), None);
    }

    #[test]
    fn bounded_character_comparisons_check_widths_and_offsets() {
        use crate::data::PackedString;
        for sample in ["aéa", "a水a", "a😀a"] {
            let literal = PackedString::literal(sample).unwrap();
            let s = literal.tagged();
            let compare = |a, b, n| unsafe { equal_characters(&[s, a, s, b, n]) };
            assert_eq!(compare(0, 4, 2), Some(2));
            assert_eq!(compare(2, 0, 2), Some(4));
            assert_eq!(compare(0, 0, 6), Some(2));
            assert_eq!(compare(6, 6, 0), Some(2));
            assert_eq!(compare(2, 0, 6), None);
            assert_eq!(compare(0, usize::MAX - 1, 2), None);
            assert_eq!(compare(1, 0, 2), None);
        }
        let full = PackedString::filled(4097, 'a').unwrap();
        let narrow = PackedString::literal("a").unwrap();
        let s = full.tagged();
        assert_eq!(
            unsafe { equal_characters(&[s, 0, narrow.tagged(), 0, 2]) },
            None
        );
        assert_eq!(unsafe { equal_characters(&[s, 2, s, 0, 8192]) }, Some(2));
        assert_eq!(unsafe { equal_characters(&[s, 0, s, 0, 8194]) }, None);
    }

    #[test]
    fn bounded_character_copies_check_spans_and_preserve_overlap() {
        use crate::data::PackedString;
        let mut dest = PackedString::filled(4097, '!').unwrap();
        let d = dest.tagged();
        let copy = |args: [usize; 5]| unsafe { copy_characters(&args) };
        let base = PackedString::base(9, b'.').unwrap();
        let b = base.tagged();
        let literal = PackedString::literal("abé").unwrap();
        assert_eq!(copy([b, 0, literal.tagged(), 0, 6]), Some(b));
        assert_eq!(copy([b, 2, b, 0, 6]), Some(b));
        assert_eq!(copy([b, 0, d, 0, 6]), None);
        assert_eq!(copy([literal.tagged(), 0, b, 0, 6]), None);
        assert_eq!(base.text(), "aabé.....");
        for sample in ["abé", "a水λ", "a😀π"] {
            let literal = PackedString::literal(sample).unwrap();
            let s = literal.tagged();
            assert_eq!(copy([d, 0, s, 0, 6]), Some(d));
            assert_eq!(copy([s, 0, d, 0, 6]), None);
            assert_eq!(copy([d, 0, s, 2, 6]), None);
            assert_eq!(copy([d, 2, d, 0, 8192]), Some(d));
            assert!(dest.text().starts_with(&format!("a{sample}")));
            assert_eq!(copy([d, 0, d, 2, 8192]), Some(d));
            assert!(dest.text().starts_with(sample));
        }
        for args in [
            [d, 0, d, 0, 8194],
            [d, 4, d, 0, 8192],
            [d, 0, d, usize::MAX - 1, 2],
            [d, 1, d, 0, 2],
            [d, 0, 0, 0, 2],
        ] {
            assert_eq!(copy(args), None);
        }
        assert_eq!(copy([d, 8194, d, 8194, 0]), Some(d));
        dest.set(0, 'X').unwrap();
        assert!(dest.text().starts_with('X'));
    }

    #[test]
    fn primary_import_separates_reader_writer_and_arena_bindings() {
        let mut w = Window::with_symbols(2, 2).unwrap();
        let symbol = w.symbol(0).unwrap();
        let other = w.symbol(1).unwrap();
        let nil = w.conses.nil();
        let heap = &mut w.conses.objects;
        let read = heap.vector([symbol, nil, nil].into_iter()).unwrap();
        let write = heap.vector([symbol, 2, nil].into_iter()).unwrap();
        let dynamic = heap.vector([other, nil, nil].into_iter()).unwrap();
        let imports = heap.vector([read, write, dynamic].into_iter()).unwrap();
        let pools = heap.vector([imports].into_iter()).unwrap();
        w.link_function(0, 0, false).unwrap();
        w.link_function(0, 1, true).unwrap();
        assert_eq!(w.primary_import(pools, 0), None);
        for i in 0..2 {
            let slot = w.slot(i).unwrap();
            slot.store(42, Ordering::Release);
            assert_eq!(w.primary_import(pools, i), Some(slot.as_ptr().addr()));
        }
        let arena = AtomicUsize::new(42);
        w.symbols[1]
            .linkage
            .store(arena.as_ptr().addr(), Ordering::Release);
        assert_eq!(w.primary_import(pools, 2), None);
    }

    fn object(definition: u32, padding: usize) -> Vec<u8> {
        // Fixed arity, empty frame and one before-operation resume.
        let text = [
            0x55, 0x48, 0x89, 0xe5, 0x48, 0x81, 0xec, 0, 0, 0, 0, 0x48, 0x83, 0xf9, 0, 0x0f, 0x85,
            0, 0, 0, 0, 0xc3,
        ];
        let mut bytes: Vec<_> = [
            OBJECT_MAGIC,
            Target::X64 as u32,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            definition,
            1,
            0,
            0,
            (text.len() + padding) as u32,
            0,
            0,
            1,
            1,
            0,
            21,
        ]
        .into_iter()
        .flat_map(u32::to_le_bytes)
        .collect();
        bytes.extend(text);
        bytes.resize(bytes.len() + padding, 0x90);
        bytes
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn boundary_compilation_preserves_explicit_placement() {
        let mut w = Window::reserve(2).unwrap();
        w.install(crate::object::verify(&object(1, 0)).unwrap()).unwrap();
        let bytes = object(2, 0);
        let baseline = w.install(crate::object::verify(&bytes).unwrap()).unwrap();
        w.bind(1, baseline).unwrap();
        let job = w.begin_compilation(1, baseline, &[]).unwrap();
        let hot = w.install_compilation(&job, crate::object::verify(&bytes).unwrap()).unwrap();
        let offset = w.text(hot).unwrap().as_ptr().addr() % PAGE;
        assert_ne!(offset, 0);
        assert!(offset.is_multiple_of(64));
        let exact = w.install_compilation_at_offset(&job, crate::object::verify(&bytes).unwrap(), 0).unwrap();
        assert_eq!(w.text(exact).unwrap().as_ptr().addr() % PAGE, 0);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn helper_imports_use_primary_definitions_and_original_identities() {
        let mut w = Window::with_symbols(2, 2).unwrap();
        let first = w
            .install(crate::object::verify(&object(1, 0)).unwrap())
            .unwrap();
        let second = w
            .install(crate::object::verify(&object(2, 0)).unwrap())
            .unwrap();
        w.bind(0, first).unwrap();
        w.bind(1, second).unwrap();
        w.link_function(0, 1, false).unwrap();
        let symbol = w.symbol(0).unwrap();
        let nil = w.conses.nil();
        let callable = w.callable(first).unwrap();
        let heap = &mut w.conses.objects;
        let import = heap.vector([symbol, nil, nil].into_iter()).unwrap();
        let imports = heap.vector([import, callable, import].into_iter()).unwrap();
        let pools = heap.vector([imports].into_iter()).unwrap();
        w.enable_compiler().unwrap();
        assert_eq!(w.helper_imports(pools), [2, 1, 2]);
        assert_eq!(w.linked_import(pools, 1), w.original_slot(0));
        assert_eq!(w.original_slot(u32::MAX), None);
        let original = w.linked_import(pools, 0).unwrap();
        assert_eq!(original.2, w.callable(second).unwrap());
        w.bind(1, first).unwrap();
        assert_eq!(w.linked_import(pools, 0), Some(original));
        assert_ne!(original.2, w.slot(1).unwrap().load(Ordering::Acquire));
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn dynamic_reader_requires_the_exported_identity_at_publication() {
        let mut w = Window::with_symbols(1, 1).unwrap();
        w.enable_compiler().unwrap();
        let symbol = w.symbol(0).unwrap();
        let nil = w.conses.nil();
        let heap = &mut w.conses.objects;
        let import = heap.vector([symbol, nil, nil].into_iter()).unwrap();
        let imports = heap.vector([import].into_iter()).unwrap();
        let pools = heap.vector([imports].into_iter()).unwrap();
        let arena = w.helpers.as_mut().unwrap();
        let original = arena.link(&object(1, 0), None).unwrap();
        let replacement = arena.link(&object(1, 0), None).unwrap();
        arena.named_slots.insert((symbol, false), 0);
        arena.code.slot(0).unwrap().store(original, Ordering::Release);
        let mut ticket = w.begin_helper(1).unwrap();
        assert_eq!(w.reader_import(pools, 0, &ticket), None);
        ticket.readers.insert(0, (original, None));
        let (_, address, pinned) = w.reader_import(pools, 0, &ticket).unwrap();
        assert_eq!(pinned, original);
        let cell = w.helpers.as_ref().unwrap().code.slot(0).unwrap();
        assert_eq!(address, cell.as_ptr().addr());
        ticket.readers.insert(NESTED_HELPER_IMPORT, (original, None));
        assert_eq!(w.reader_import(pools, NESTED_HELPER_IMPORT, &ticket), None);
        ticket.readers.insert(NESTED_HELPER_IMPORT, (original, Some(0)));
        assert_eq!(
            w.reader_import(pools, NESTED_HELPER_IMPORT, &ticket),
            Some((0, address, original))
        );
        cell.store(replacement, Ordering::Release);
        assert_eq!(w.reader_import(pools, 0, &ticket), None);
        assert_eq!(w.reader_import(pools, NESTED_HELPER_IMPORT, &ticket), None);

        // The SETF binding has its own cell even for the same symbol.
        let heap = &mut w.conses.objects;
        let writer = heap.vector([symbol, symbol, nil].into_iter()).unwrap();
        let imports = heap.vector([writer].into_iter()).unwrap();
        let pools = heap.vector([imports].into_iter()).unwrap();
        let arena = w.helpers.as_mut().unwrap();
        arena.named_slots.insert((symbol, true), 1);
        let cell = arena.code.slot(1).unwrap();
        cell.store(original, Ordering::Release);
        let address = cell.as_ptr().addr();
        assert_eq!(
            w.reader_import(pools, 0, &ticket),
            Some((0, address, original))
        );
        w.helpers
            .as_ref()
            .unwrap()
            .code
            .slot(1)
            .unwrap()
            .store(replacement, Ordering::Release);
        assert_eq!(w.reader_import(pools, 0, &ticket), None);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn live_primary_requires_a_current_dominant_cache_line() {
        let mut w = Window::reserve(2).unwrap();
        let dispatch = LiveDispatch {
            profile: 0,
            state: 1,
            observed: Default::default(),
        };
        let methods = w.conses.cons(2, 0).unwrap();
        let state = w.conses.cons(methods, 0).unwrap();
        let line = w.conses.objects.vector([4, 6, 0, methods].into_iter()).unwrap();
        let profile = w.conses.vector(16, 0).unwrap();
        for (i, value) in [(0, methods), (1, 800), (4, 4), (8, 760), (12, line), (13, 2)] {
            assert!(w.conses.store_element(profile, i, value));
        }
        w.slot(0).unwrap().store(profile, Ordering::Release);
        w.slot(1).unwrap().store(state, Ordering::Release);
        let primary = |w: &Window| dispatch.primary(w, &w.conses, 6);
        assert_eq!(primary(&w), Some((1, 1)));
        assert_eq!(dispatch.primary(&w, &w.conses, 8), None);
        for (i, value) in [(8, 758), (4, 8), (0, 0), (1, 400)] {
            let saved = w.conses.element(profile, i).unwrap();
            assert!(w.conses.store_element(profile, i, value));
            assert_eq!(primary(&w), None);
            assert!(w.conses.store_element(profile, i, saved));
        }
        assert!(w.conses.store_element(profile, 13, 4));
        assert_eq!(primary(&w), Some((1, 2)));
        assert!(w.conses.store_element(line, 3, 0));
        assert_eq!(primary(&w), None);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn live_primary_guards_recheck_the_local_slot_after_compilation() {
        let mut w = Window::reserve(2).unwrap();
        let id = w.install(crate::object::verify(&object(1, 0)).unwrap()).unwrap();
        let original = w.callable(id).unwrap();
        w.enable_compiler().unwrap();
        let arena = w.helpers.as_mut().unwrap();
        let input = LiveInput {
            leaf_only: false,
            dispatch: None,
            bytes: Vec::new(),
            slots: [((0, 2), 0), ((1, 3), 0), ((0, u32::MAX), 0)].into(),
            path: std::cell::Cell::new([None, None]),
        };
        let cell = arena.code.slot(0).unwrap();
        cell.store(original, Ordering::Release);
        assert_eq!(arena.live_definitions(&input, &w.bodies), [0, 0, 1]);
        let resolve = |idx| arena.live_primary_import(&input, &w.bodies, &[], 1, idx);
        assert_eq!(resolve(2), Some((cell.as_ptr().addr(), original)));
        assert_eq!(resolve(3), None);
        cell.store(0, Ordering::Release);
        assert_eq!(resolve(2), None);
        assert!(arena.live_definitions(&input, &w.bodies).is_empty());
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn live_import_checks_both_binding_and_generation() {
        let mut w = Window::reserve(1).unwrap();
        w.enable_compiler().unwrap();
        let arena = w.helpers.as_mut().unwrap();
        let bytes = object(1, 0);
        let original = arena.link(&bytes, None).unwrap();
        let replacement = arena.link(&bytes, None).unwrap();
        let cell = arena.code.slot(0).unwrap();
        let input = LiveInput {
            leaf_only: false,
            dispatch: None,
            bytes: Vec::new(),
            slots: [((0, 7), 0)].into(),
            path: std::cell::Cell::new([
                Some((0, arena.code.body_ticket(0).unwrap().generation)),
                None,
            ]),
        };
        cell.store(original, Ordering::Release);
        assert_eq!(arena.live_import(&input, 7), Some((0, cell.as_ptr().addr(), original)));
        assert_eq!(arena.live_import(&input, 8), None);
        cell.store(replacement, Ordering::Release);
        assert_eq!(arena.live_import(&input, 7), None);
        cell.store(original, Ordering::Release);
        arena.code.bodies[0].version.advance();
        assert_eq!(arena.live_import(&input, 7), None);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn live_nested_import_uses_wrapper_slots_and_leaf_generation() {
        let mut counter = profile::Counts::default();
        let mut w = Window::reserve(1).unwrap();
        w.enable_compiler().unwrap();
        let arena = w.helpers.as_mut().unwrap();
        let bytes = object(1, 0);
        let wrapper = arena.link(&bytes, None).unwrap();
        let leaf = arena.link(&bytes, None).unwrap();
        let key = NonNull::from(&mut counter);
        arena.code.bodies[0].counter = Some(key);
        arena.live_inputs.insert(
            key.as_ptr().addr(),
            (
                0,
                LiveInput {
                    leaf_only: false,
                    dispatch: None,
                    bytes: Vec::new(),
                    slots: [((0, 7), 1)].into(),
                    path: Default::default(),
                },
            ),
        );
        arena.retire_input(0);
        let input = LiveInput {
            leaf_only: false,
            dispatch: None,
            bytes: Vec::new(),
            slots: [((0, 7), 0)].into(),
            path: std::cell::Cell::new(
                [0, 1].map(|id| Some((id, arena.code.body_ticket(id).unwrap().generation))),
            ),
        };
        arena
            .code
            .slot(0)
            .unwrap()
            .store(wrapper, Ordering::Release);
        let cell = arena.code.slot(1).unwrap();
        cell.store(leaf, Ordering::Release);
        let index = NESTED_HELPER_IMPORT | 7;
        assert_eq!(
            arena.live_import(&input, index),
            Some((1, cell.as_ptr().addr(), leaf))
        );
        assert_eq!(arena.live_import(&input, NESTED_HELPER_IMPORT), None);
        cell.store(wrapper, Ordering::Release);
        assert_eq!(arena.live_import(&input, index), None);
        cell.store(leaf, Ordering::Release);
        arena.code.bodies[1].version.advance();
        assert_eq!(arena.live_import(&input, index), None);
        assert_eq!(arena.live_import(&input, 7).unwrap().2, wrapper);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn helper_versions_distinguish_reused_object_numbers() {
        let mut window = Window::reserve(1).unwrap();
        let bytes = object(1, 0);
        let primary = window.install(crate::object::verify(&bytes).unwrap()).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        for id in 1..=2 {
            let pin = arena.link(&bytes, None).unwrap();
            let version = unsafe { pinned_body_version(pin) }.unwrap();
            assert_eq!(version >> 32, u64::from(HELPER_DEFINITION_BIT | id));
            assert_eq!(version as u32, 1);
        }
        assert_eq!(window.bodies[primary].callable.version, (1 << 32) | 1);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn helper_rejects_late_results_after_returning_to_t1() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let bytes = object(1, 0);
        arena.link(&bytes, None).unwrap();
        let first = window.begin_helper(1).unwrap();
        let late = window.begin_helper(1).unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let candidate = arena
            .link_body(crate::object::verify(&bytes).unwrap(), None, Some(0))
            .unwrap();
        arena.code.promote(first, candidate).unwrap();
        let during = arena.code.body_ticket(0).unwrap();
        arena.code.demote(candidate).unwrap();

        // Even though the entry address is back to T1, neither job
        // observed the current generation. A fresh job can still win.
        for job in [late, during] {
            assert_eq!(arena.code.promote(job, candidate), Err(LoadError::Stale));
        }
        let fresh = arena.code.body_ticket(0).unwrap();
        arena.code.promote(fresh, candidate).unwrap();
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn helper_resume_requires_matching_baseline_frame() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let bytes = object(1, 0);
        arena.link(&bytes, None).unwrap();
        // Isolate the linker gate after object verification. The actual
        // successful transfer is exercised by the Lisp worker test.
        for (owner, phase, extent) in [
            (None, Phase::Before, Some(0)),
            (Some(0), Phase::Before, Some(8)),
            (Some(0), Phase::Before, None),
            (Some(0), Phase::AfterCall, Some(0)),
        ] {
            let mut obj = crate::object::verify(&bytes).unwrap();
            obj.patches
                .push((17, Destination::Resume(1, phase, extent)));
            assert!(matches!(
                arena.link_body(obj, None, owner),
                Err(LoadError::Fixup)
            ));
        }
        assert_eq!(arena.code.bodies.len(), 1);
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn packed_compiler_checks_extents_and_round_trips() {
        use crate::code::PackedCompiler;
        use std::io::Write;
        let bytes = object(1, 0);
        let mut unit = (bytes.len() as u32).to_le_bytes().to_vec();
        unit.extend(&bytes);
        let obj = crate::object::verify(&unit[4..]).unwrap();
        let w = Window::link_compiler(vec![obj], 0, &[], 0, &[]).unwrap();
        let mut data = w.pack_compiler(&unit, &[&unit[4..]], 0).unwrap().unwrap();
        let end = 4 + u32::from_le_bytes(data[..4].try_into().unwrap()) as usize;
        let path = std::env::temp_dir().join(format!("egcl-compiler-{}", std::process::id()));
        let mut file = std::fs::File::options()
            .read(true).write(true).create_new(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        file.write_all(&data).unwrap();
        let blobs = [&data[4..end]];
        let packed = PackedCompiler::read(&data, &blobs, 0, data.len() - end, None).unwrap();
        assert_eq!(packed.original().unwrap().unit, unit);
        for strict in [true, false] {
            // SAFETY: this file contains the verified unit above and stays
            // immutable until the window has been dropped.
            let linked = unsafe { packed.link(&file, strict, 0, &[], 0, &[]) }.unwrap();
            assert_eq!(linked.text(0), w.text(0));
            assert!(linked.metadata(0) == w.metadata(0));
        }
        assert!(PackedCompiler::read(&data, &blobs, usize::MAX, data.len() - end, None).is_err());
        assert!(PackedCompiler::read(&data, &blobs, 0, 7, None).is_err());
        // A malformed copy of the archive cannot be used for a second save.
        let mut damaged = data.clone();
        let footer = damaged.len() - 8;
        let size = usize::from_le_bytes(damaged[footer..].try_into().unwrap());
        damaged[footer - size] |= 6; // Reserved DEFLATE block type.
        let blobs = [&damaged[4..end]];
        let bad = PackedCompiler::read(&damaged, &blobs, 0, damaged.len() - end, None).unwrap();
        assert!(bad.original().is_err());
        damaged[footer..].fill(0xff);
        let blobs = [&damaged[4..end]];
        assert!(PackedCompiler::read(&damaged, &blobs, 0, damaged.len() - end, None).is_err());
        // A forged body length must fail before any instruction is used.
        data[8..12].copy_from_slice(&u32::MAX.to_le_bytes());
        let blobs = [&data[4..end]];
        let bad = PackedCompiler::read(&data, &blobs, 0, data.len() - end, None).unwrap();
        assert!(bad.original().is_err());
        // A counter interrupts the contiguous run. Fall back to the normal unit.
        let bytes = profiled_object();
        let obj = crate::object::verify(&bytes).unwrap();
        let w = Window::link_compiler(vec![obj], 0, &[], 0, &[]).unwrap();
        assert!(w.pack_compiler(&bytes, &[&bytes], 0).unwrap().is_none());
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn restored_nil_does_not_count_as_a_displaced_definition() {
        use std::io::Seek;
        // DISPLACED is process-wide and never decreases. Isolate this check
        // from other tests that can install or restore signaling closures.
        const CHILD: &str = "EGCL_TEST_RESTORED_NIL";
        if std::env::var_os(CHILD).is_none() {
            assert!(std::process::Command::new(std::env::current_exe().unwrap())
                .arg("restored_nil_does_not_count_as_a_displaced_definition")
                .env(CHILD, "1").status().unwrap().success());
            return;
        }
        let path = std::env::temp_dir().join(format!("egcl-nil-{}", std::process::id()));
        let mut file = std::fs::File::options()
            .read(true).write(true).create_new(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let bytes = object(1, 0);
        let fresh = || {
            let obj = crate::object::verify(&bytes).unwrap();
            Window::link_compiler(vec![obj], 0, &[], 0, &[]).unwrap()
        };
        let mut src = fresh();
        let body = src.callable(0).unwrap();
        let nil = src.conses.nil();
        let closure = src.conses.objects.closure(1, nil, 1, body).unwrap();
        src.slot(0).unwrap().store(closure, Ordering::Relaxed);
        src.epochs[0].set(2);
        for original in [nil, body] {
            src.closure_bindings.insert(0, super::super::ClosureBinding { original, epoch: 2 });
            file.rewind().unwrap();
            src.dump_window(&mut file, b"unit").unwrap();
            file.rewind().unwrap();
            let mut dst = fresh();
            // SAFETY: no writer modifies the image until dst is dropped.
            unsafe { dst.restore_window(&mut file) }.unwrap();
            let displaced = original != nil;
            assert_eq!(dst.closure_bindings[&0].original != dst.conses.nil(), displaced);
            assert_eq!(super::super::DISPLACED.load(Ordering::SeqCst), usize::from(displaced));
        }
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn saved_helper_facts_match_verification_and_reject_corruption() {
        use std::io::{Read, Seek, Write};
        let path = std::env::temp_dir().join(format!("egcl-facts-{}", std::process::id()));
        let mut file = std::fs::File::options()
            .read(true).write(true).create_new(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let fresh = || {
            let mut window = Window::reserve(1).unwrap();
            window.enable_compiler().unwrap();
            window
        };
        let mut window = fresh();
        let arena = window.helpers.as_mut().unwrap();
        let bytes = profiled_object();
        arena.link(&bytes, None).unwrap();
        arena.recording.as_mut().unwrap().push(Recorded {
            id: 0, bytes: RecordedCode::Owned(bytes), slots: Vec::new(), used: 0,
        });
        window.dump_embedded_application(&mut file).unwrap();
        for strict in [false, true] {
            file.rewind().unwrap();
            let mut restored = fresh();
            // SAFETY: this unlinked test file is immutable until restored drops.
            unsafe {
                if strict { restored.restore_window(&mut file) }
                else { restored.restore_embedded_application(&mut file) }
            }.unwrap();
            let code = &restored.helpers.as_ref().unwrap().code;
            let expected = &window.helpers.as_ref().unwrap().code.bodies[0].metadata;
            let actual = &code.bodies[0].metadata;
            assert_eq!(actual.saved_resumes.is_some(), !strict);
            assert!(actual.resume_points().eq(expected.resume_points()));
            if strict { assert!(actual == expected); }
            assert!(code.bodies[0].counter.is_some());
        }
        file.rewind().unwrap();
        let mut image = Vec::new();
        file.read_to_end(&mut image).unwrap();
        // One text page follows the header page. A single entry
        // counter precedes the body count and original prefix.
        let counter = 2 * super::super::PAGE;
        let records = counter + size_of::<profile::Counts>();
        let size = usize::from_le_bytes(image[records+8..records+16].try_into().unwrap());
        let facts = records + 24 + size;
        // Recompute the outer checksum so each inner failure is exercised.
        let footer = crate::heap::image::HEADER * 8
            + usize::from_le_bytes(image[24..32].try_into().unwrap()) - 8;
        let packed = footer - usize::from_le_bytes(image[footer..footer + 8].try_into().unwrap());
        for (at, mask, expected) in [
            (counter, 1, "incorrect saved counters"),
            (facts, 1, "Format"),
            (records + 16, 1, "Bounds"), // Row 1 is past the only patch.
            (packed, 4, "invalid deflate block type"),
        ] {
            image[at] ^= mask;
            let sum = crate::heap::image::checksum(&image[16..]);
            image[8..16].copy_from_slice(&sum.to_le_bytes());
            file.rewind().unwrap();
            file.write_all(&image).unwrap();
            file.rewind().unwrap();
            let error = unsafe { fresh().restore_window(&mut file) }.unwrap_err();
            assert!(error.contains(expected), "{error}");
            if at == packed {
                // The running app needs only the linked code and hot records.
                // Re-saving must recover the original fixups and fail here.
                file.rewind().unwrap();
                let mut app = fresh();
                unsafe { app.restore_embedded_application(&mut file) }.unwrap();
                let path = std::env::temp_dir().join(format!("egcl-copy-{}", std::process::id()));
                let mut copy = std::fs::File::options()
                    .write(true).create_new(true).open(&path).unwrap();
                std::fs::remove_file(path).unwrap();
                let error = app.dump_window(&mut copy, b"unit").unwrap_err();
                assert!(error.contains(expected), "{error}");
            }
            image[at] ^= mask;
        }
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn linked_helper_checks_counter_distance_before_execution() {
        use std::io::{Read, Seek, Write};
        let path = std::env::temp_dir().join(format!("egcl-linked-{}", std::process::id()));
        let mut file = std::fs::File::options()
            .read(true).write(true).create_new(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let fresh = || {
            let mut window = Window::reserve(1).unwrap();
            window.enable_compiler().unwrap();
            window
        };
        let mut window = fresh();
        let arena = window.helpers.as_mut().unwrap();
        let bytes = profiled_object();
        arena.link(&bytes, None).unwrap();
        arena.recording.as_mut().unwrap().push(Recorded {
            id: 0, bytes: RecordedCode::Owned(bytes), slots: Vec::new(), used: 0,
        });
        window.dump_window(&mut file, b"unit").unwrap();
        file.rewind().unwrap();
        let mut restored = fresh();
        assert_eq!(unsafe { restored.restore_window(&mut file) }.unwrap(), b"unit");
        let h = &restored.helpers.as_ref().unwrap().code;
        let address = h.text(0).unwrap().as_ptr().addr();
        let maps = std::fs::read_to_string("/proc/self/maps").unwrap();
        let location = maps.lines().find(|line| {
            let (a, b) = line.split_whitespace().next().unwrap().split_once('-').unwrap();
            (usize::from_str_radix(a,16).unwrap()..usize::from_str_radix(b,16).unwrap()).contains(&address)
        }).unwrap();
        assert!(location.contains("r-xp") && location.contains("egcl-linked-"), "{location}");
        drop(restored);

        // Change only the relative address of the counter and update the
        // outer checksum. The loader must still reject the displacement.
        file.rewind().unwrap();
        let mut image = Vec::new();
        file.read_to_end(&mut image).unwrap();
        image[super::super::PAGE + 24] ^= 1;
        let checksum = crate::heap::image::checksum(&image[16..]);
        image[8..16].copy_from_slice(&checksum.to_le_bytes());
        file.rewind().unwrap();
        file.write_all(&image).unwrap();
        file.rewind().unwrap();
        let error = unsafe { fresh().restore_window(&mut file) }.unwrap_err();
        assert!(error.contains("Fixup"), "{error}");
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    fn profiled_object() -> Vec<u8> {
        // One entry counter before the first resume. Keep the ordinary
        // verifier and linker in the test, including RIP displacement.
        let mut bytes = object(1, 0);
        let counter = [
            0x4c, 0x8d, 0x1d, 0, 0, 0, 0, 0x41, 0x8b, 0x1b, 0x83, 0xfb, 0xff, 0x74, 6, 0x83, 0xc3,
            1, 0x41, 0x89, 0x1b,
        ];
        bytes[11 * 4..12 * 4].copy_from_slice(&43u32.to_le_bytes());
        bytes[12 * 4..13 * 4].copy_from_slice(&1u32.to_le_bytes());
        bytes[17 * 4..18 * 4].copy_from_slice(&42u32.to_le_bytes());
        bytes.splice(bytes.len() - 1..bytes.len() - 1, counter);
        bytes.splice(
            15 * 4..15 * 4,
            [24, PROFILE_ENTRY, 0]
                .into_iter()
                .flat_map(u32::to_le_bytes),
        );
        bytes
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn prepared_helpers_have_distinct_entry_counters() {
        let bytes = profiled_object();
        for duplicate in [false, true] {
            let mut window = Window::reserve(1).unwrap();
            window.enable_compiler().unwrap();
            let code = &mut window.helpers.as_mut().unwrap().code;
            code.begin_protection_batch(4096).unwrap();
            code.protection_batch.as_mut().unwrap().mapped = true;
            for _ in 0..2 {
                let obj = crate::object::verify(&bytes).unwrap();
                code.install_body(obj, None, &[], LinkMode::PreparedHelper, 0).unwrap();
            }
            assert!(code.profiles.is_empty());
            if duplicate {
                let sites = &mut code.protection_batch.as_mut().unwrap().sites;
                sites[1].0 = sites[0].0;
                assert!(matches!(code.end_protection_batch(), Err(LoadError::Fixup)));
                continue;
            }
            code.end_protection_batch().unwrap();
            assert_eq!(code.profiles.len(), 2);
            for (i, (site, offset)) in code.profiles.iter().enumerate() {
                assert_eq!(site.definition as usize, i + 1);
                let counter = code.bodies[i].counter.unwrap();
                assert_eq!(counter.as_ptr().addr(), code.base.as_ptr().addr() + offset);
            }
        }
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn helper_pages_require_unreachable_code_and_reset_counters() {
        let bytes = profiled_object();
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let heap = &mut window.conses;
        let old = arena.link(&bytes, None).unwrap();
        arena.code.register_code();
        arena.recording.as_mut().unwrap().push(Recorded {
            id: 0,
            bytes: RecordedCode::Owned(bytes.clone()),
            slots: Vec::new(),
            used: 0,
        });
        let entry = arena.code.text(0).unwrap().as_ptr().addr();
        let end = entry + arena.code.bodies[0].len;
        let limit = arena.code.next;
        let counter = arena.code.bodies[0].counter.unwrap();
        let token = heap.cons(heap.nil(), heap.nil()).unwrap();
        assert!(heap.register_weak(token, old));
        let closure = heap.objects.closure(entry, heap.nil(), 1, old).unwrap();
        let cell = heap.cons(closure, heap.nil()).unwrap();
        assert_eq!(arena.trace_code(heap, vec![cell], &[]), [true]);
        assert_eq!(arena.trace_code(heap, vec![], &[end]), [true]);
        assert_eq!(arena.trace_code(heap, vec![old], &[]), [true]);
        assert_eq!(heap.weak_value(token), Some(old));
        assert!(arena.lookup(entry).is_some());
        // No execution can touch the counter while this test owns the window.
        unsafe { (*counter.as_ptr()).heat = 123 };
        let live = arena.trace_code(heap, vec![token], &[]);
        assert_eq!(live, [false]);
        assert!(arena.retire(heap, &live));
        assert_eq!(heap.weak_value(token), None);
        assert!(!heap.has_identity(old));
        assert!(arena.lookup(entry).is_none());
        assert!(arena.recording.as_ref().unwrap().is_empty());
        assert!(arena.code.profiles.is_empty());
        assert!(!arena.code.jit.registered(0));
        arena.link(&bytes, None).unwrap();
        assert_eq!(arena.code.jit.registered(0), crate::code::jit::enabled());
        assert_eq!(arena.code.next, limit);
        assert_eq!(arena.code.text(0).unwrap().as_ptr().addr(), entry);
        assert_eq!(arena.code.bodies[0].counter, Some(counter));
        assert_eq!(unsafe { counter.as_ref().heat }, 0);
        assert!(arena.lookup(entry).is_some());
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn live_helpers_share_counter_pages_without_aliasing_or_reopening_text() {
        let bytes = profiled_object();
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let start = arena.code.next;
        let page = protection_granule();
        let per_page = page / size_of::<profile::Counts>();
        for i in 0..=per_page {
            arena.link(&bytes, None).unwrap();
            let body = &arena.code.bodies[i];
            let ptr = body.counter.unwrap().as_ptr();
            // SAFETY: Installed text is readable. No code runs while the
            // test owns the window and writes the linked counter.
            unsafe {
                let field = arena.code.base.as_ptr().add(body.start + 24);
                let displacement = field.cast::<i32>().read_unaligned();
                assert_eq!(
                    field.add(4).wrapping_offset(displacement as isize).cast(),
                    ptr
                );
                (*ptr).heat = i as u32 + 1;
            }
        }
        assert_eq!(arena.code.next - start, (per_page + 3) * page);
        for (i, body) in arena.code.bodies.iter().enumerate() {
            // SAFETY: Each counter remains live until the window drops.
            unsafe {
                assert_eq!(body.counter.unwrap().as_ref().heat, i as u32 + 1);
            }
        }
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn helper_pool_grows_mid_body_without_moving_roots() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let first = arena.code.slot(0).unwrap().as_ptr();
        arena.code.slot(0).unwrap().store(42, Ordering::Relaxed);
        while arena.code.slots < 65536 {
            arena.grow_pool().unwrap();
        }
        // One free slot, two distinct literal references in a single body.
        arena.used = 65535;
        let mut bytes = object(1, 14);
        bytes[12 * 4..13 * 4].copy_from_slice(&2u32.to_le_bytes());
        let mut payload = bytes.split_off(15 * 4);
        let start = payload.len() - 14;
        for i in 0..2 {
            let at = start + i * 7;
            payload[at..at + 7].copy_from_slice(&[0x4c, 0x8b, 0x05, 0, 0, 0, 0]);
            for field in [25 + i as u32 * 7, 10, i as u32] {
                bytes.extend(field.to_le_bytes());
            }
        }
        bytes.extend(payload);
        arena.link(&bytes, None).unwrap();
        assert_eq!(arena.code.slot(0).unwrap().as_ptr(), first);
        assert_eq!(arena.roots().next().unwrap().load(Ordering::Relaxed), 42);
        assert_eq!(arena.roots().count(), 65537);
        assert_eq!(arena.code.epochs.len(), arena.code.slots);
        assert!(arena.code.slots > arena.used as usize);
        assert!(arena.code.bodies[0].start >= POOL_BYTES);
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn fasl_pages_publish_one_body_at_a_time_across_refills() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let mut heap = ConsSpace::new(16);
        let nil = heap.nil();
        let pools = heap.vector(4, nil).unwrap();
        let bytes = profiled_object();
        let len = bytes.len();
        let data = heap.octets(300 * len, 0).unwrap();
        let bounds = |i: usize| [2 * i * len, 2 * (i + 1) * len];
        for i in 0..300 {
            heap.objects.octet_slice_mut(data).unwrap()[i * len..(i + 1) * len]
                .copy_from_slice(&bytes);
            assert_eq!(arena.install(&heap, data, nil, &bounds(i)), Ok(data));
        }
        let start = arena.code.next;
        assert_eq!(arena.preflight.pending.len(), 256);
        assert_eq!(arena.preflight.spans.len(), 44);
        for i in 0..300 {
            let callable = arena.install(&heap, data, pools, &bounds(i)).unwrap();
            assert_eq!(arena.code.bodies.len(), i + 1);
            assert_eq!(arena.code.callable(i), Ok(callable));
            assert_eq!(arena.code.profiles.len(), i + 1);
            let body = &arena.code.bodies[i];
            let ptr = body.counter.unwrap().as_ptr();
            // SAFETY: No code runs while we inspect the linked field
            // and write its independent, writable profile record.
            unsafe {
                let field = arena.code.base.as_ptr().add(body.start + 24);
                let displacement = field.cast::<i32>().read_unaligned();
                assert_eq!(
                    field.add(4).wrapping_offset(displacement as isize).cast(),
                    ptr
                );
                (*ptr).heat = i as u32 + 1;
            }
        }
        // 64 counters and their small text bodies fit each pair of pages.
        assert_eq!(arena.code.next - start, 10 * protection_granule());
        assert!(arena.preflight.spans.is_empty());
        for (i, body) in arena.code.bodies.iter().enumerate() {
            // SAFETY: No execution and the arena still owns the records.
            unsafe { assert_eq!(body.counter.unwrap().as_ref().heat, i as u32 + 1) };
        }
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    fn literal_load() -> Vec<u8> {
        // A verified literal load with a RIP-relative address.
        let mut bytes = object(1, 7);
        bytes[12 * 4..13 * 4].copy_from_slice(&1u32.to_le_bytes());
        let p = bytes.len() - 7;
        bytes[p..].copy_from_slice(&[0x4c, 0x8b, 0x05, 0, 0, 0, 0]);
        bytes.splice(
            15 * 4..15 * 4,
            [25u32, 10, 0].into_iter().flat_map(u32::to_le_bytes),
        );
        bytes
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn linked_literal_must_still_address_its_recorded_slot() {
        use std::io::{Read, Seek, Write};
        let path = std::env::temp_dir().join(format!("egcl-slot-{}", std::process::id()));
        let mut file = std::fs::File::options()
            .read(true).write(true).create_new(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let fresh = || {
            let mut window = Window::reserve(1).unwrap();
            window.enable_compiler().unwrap();
            window
        };
        let mut window = fresh();
        let arena = window.helpers.as_mut().unwrap();
        let bytes = literal_load();
        arena.replay = Some(vec![0]);
        arena.link(&bytes, None).unwrap();
        arena.recording.as_mut().unwrap().push(Recorded {
            id: 0, bytes: RecordedCode::Owned(bytes), slots: vec![0], used: 1,
        });
        window.dump_window(&mut file, b"unit").unwrap();
        file.rewind().unwrap();
        assert_eq!(unsafe { fresh().restore_window(&mut file) }.unwrap(), b"unit");
        file.rewind().unwrap();
        let mut image = Vec::new();
        file.read_to_end(&mut image).unwrap();
        image[super::super::PAGE + 25] ^= 8;
        let checksum = crate::heap::image::checksum(&image[16..]);
        image[8..16].copy_from_slice(&checksum.to_le_bytes());
        file.rewind().unwrap();
        file.write_all(&image).unwrap();
        file.rewind().unwrap();
        let error = unsafe { fresh().restore_window(&mut file) }.unwrap_err();
        assert!(error.contains("Fixup"), "{error}");
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn changed_slot_discards_sealed_tail_and_changed_bytes_still_fail() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let mut heap = ConsSpace::new(16);
        let nil = heap.nil();
        let literals = heap.vector(1, 42).unwrap();
        let pools = heap.vector(4, literals).unwrap();
        let bytes = literal_load();
        let len = bytes.len();
        let data = heap.octets(3 * len, 0).unwrap();
        let bounds = |i: usize| [2 * i * len, 2 * (i + 1) * len];
        for i in 0..3 {
            heap.objects.octet_slice_mut(data).unwrap()[i * len..(i + 1) * len]
                .copy_from_slice(&bytes);
            assert_eq!(arena.install(&heap, data, nil, &bounds(i)), Ok(data));
        }
        arena.install(&heap, data, pools, &bounds(0)).unwrap();
        assert!(arena.code.helper_text.is_some());
        let end = arena.code.next;
        // Simulate an import consuming the predicted slot between actions.
        arena.code.slot(1).unwrap().store(24, Ordering::Relaxed);
        arena.used += 1;
        arena.install(&heap, data, pools, &bounds(1)).unwrap();
        let body = &arena.code.bodies[1];
        assert!(body.start >= end);
        // SAFETY: The newly installed code is readable until arena drop.
        unsafe {
            let field = arena.code.base.as_ptr().add(body.start + 25);
            let displacement = field.cast::<i32>().read_unaligned();
            assert_eq!(
                field.add(4).wrapping_offset(displacement as isize).cast(),
                arena.code.slot(2).unwrap().as_ptr()
            );
        }
        assert!(arena.code.helper_text.is_some());
        heap.objects.octet_slice_mut(data).unwrap()[2 * len] ^= 1;
        assert_eq!(
            arena.install(&heap, data, pools, &bounds(2)),
            Err(LoadError::Format)
        );
        assert_eq!(arena.code.bodies.len(), 2);
        assert!(arena.code.helper_text.is_none());
    }

    #[test]
    fn preflight_matches_complete_bytes_across_moves_once() {
        let mut cache = Preflight::default();
        let bytes = object(1, 0);
        let moved = bytes.clone();
        assert!(cache.check(100, &bytes));
        assert!(cache.take(0, &object(2, 0)).is_none());
        let hit = cache.take(100, &moved).unwrap();
        assert_eq!(hit.metadata.definition, 1);
        assert_eq!(hit.text.as_ptr(), moved[72..].as_ptr());
        assert!(cache.take(100, &moved).is_none());
        for at in [28, 60, bytes.len() - 1] {
            let mut changed = bytes.clone();
            assert!(cache.check(100, &changed));
            changed[at] ^= 1;
            assert!(cache.take(100, &changed).is_none());
        }
    }

    #[test]
    fn changed_input_requires_fresh_verification_before_publication() {
        let mut window = Window::reserve(1).unwrap();
        window.enable_compiler().unwrap();
        let arena = window.helpers.as_mut().unwrap();
        let mut heap = ConsSpace::new(16);
        let nil = heap.nil();
        let pools = heap.vector(4, nil).unwrap();
        let original = object(1, 0);
        let data = heap.octets(1 + original.len(), 0).unwrap();
        let bounds = [2, (1 + original.len()) * 2];
        heap.objects.octet_slice_mut(data).unwrap()[1..].copy_from_slice(&original);
        assert_eq!(arena.install(&heap, data, nil, &bounds), Ok(data));
        heap.objects.octet_slice_mut(data).unwrap()[1] ^= 1;
        assert_eq!(
            arena.install(&heap, data, pools, &bounds),
            Err(LoadError::Format)
        );
        assert!(arena.code.bodies.is_empty());
        heap.objects.octet_slice_mut(data).unwrap()[1] ^= 1;
        assert_eq!(arena.install(&heap, data, nil, &bounds), Ok(data));
        heap.objects.octet_slice_mut(data).unwrap()[1..].copy_from_slice(&object(2, 0));
        let result = arena.install(&heap, data, pools, &bounds);
        if cfg!(target_arch = "x86_64") {
            result.unwrap();
            assert_eq!(arena.code.metadata(0).unwrap().definition, 2);
        } else {
            // The fixture is x86-64 EGC1, even on a cross-test host.
            assert_eq!(result, Err(LoadError::Format));
            assert!(arena.code.bodies.is_empty());
        }
    }

    #[test]
    fn preflight_discards_displaced_or_failed_batches() {
        let mut cache = Preflight::default();
        let a = object(1, 0);
        let b = object(2, 0);
        assert!(cache.check(100, &a));
        assert!(cache.check(200, &b));
        assert!(cache.take(100, &a).is_some());
        assert!(cache.check(500, &a));
        assert!(cache.take(500, &a).is_some());
        assert!(cache.take(100, &b).is_none());
        assert!(cache.check(100, &a));
        assert!(!cache.check(200, &b[..60]));
        assert!(cache.take(100, &a).is_none());
        assert!(cache.check(100, &a));
        assert!(cache.check(100, &b));
        assert!(cache.take(100, &b).is_some());
    }

    #[test]
    fn preflight_only_buffers_a_bounded_prefix() {
        let mut cache = Preflight::default();
        let bytes = object(1, 0);
        for i in 0..257 {
            assert!(cache.check(i * bytes.len(), &bytes));
        }
        for i in 0..256 {
            assert!(cache.take(i * bytes.len(), &bytes).is_some());
        }
        assert!(cache.take(256 * bytes.len(), &bytes).is_none());
        let large = object(2, 3 * 1024 * 1024);
        assert!(cache.check(0, &large));
        assert!(cache.check(large.len(), &bytes));
        assert!(cache.take(0, &large).is_none());
        assert!(cache.take(large.len(), &bytes).is_none());
    }
}
