// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Cold-path dispatch for cooperative transfers. A landing is local to
//! the owning frame. No instruction address or Rust stack is unwound here.
use super::{
    Execution, Packets,
    specials::{Table, Undo},
};
use crate::{abi::*, data::exact};
use std::sync::atomic::{AtomicUsize, Ordering};

const CONTROL_ERROR: usize = 5;
pub(super) const DELIVER: usize = 6;
const UNBOUND_VARIABLE: usize = 7;
const GO_BASE: usize = 1 << 31;
const FRESH_BUCKETS: usize = 32;

// Opaque even immediates fit a tagged home. Never recycle a token, even
// across independent executions that reuse the same native frame address.
static NEXT_TOKEN: AtomicUsize = AtomicUsize::new(2);

#[derive(Default)]
struct Tokens {
    next: usize,
    end: usize,
}

impl Tokens {
    // A chain belongs to one execution. Reserve a disjoint range on the
    // first lexical target and discard any unused suffix on return.
    fn issue(&mut self, global: &AtomicUsize) -> Option<usize> {
        if self.next == self.end {
            self.refill(global)?;
        }
        let token = self.next;
        self.next += 2;
        Some(token)
    }

    #[cold]
    fn refill(&mut self, global: &AtomicUsize) -> Option<()> {
        const LIMIT: usize = usize::MAX - 1;
        let end = |n: usize| n.saturating_add(2 * 1024).min(LIMIT);
        // A compare-exchange loop rather than fetch_update, which newer
        // toolchains deprecate under another name that older ones lack.
        let mut n = global.load(Ordering::Relaxed);
        loop {
            if n >= LIMIT {
                return None;
            }
            match global.compare_exchange_weak(n, end(n), Ordering::Relaxed, Ordering::Relaxed) {
                Ok(_) => break,
                Err(current) => n = current,
            }
        }
        self.next = n;
        self.end = end(self.next);
        Some(())
    }
}

#[test]
fn lexical_tokens_are_disjoint_even_at_exhaustion() {
    let global = AtomicUsize::new(2);
    let mut first = Tokens::default();
    let mut second = Tokens::default();
    let mut seen = std::collections::HashSet::new();
    for _ in 0..2050 {
        for range in [&mut first, &mut second] {
            let token = range.issue(&global).unwrap();
            assert!(token > 0 && token.is_multiple_of(2) && seen.insert(token));
        }
    }
    let limit = AtomicUsize::new(usize::MAX - 5);
    let mut last = Tokens::default();
    assert_eq!(last.issue(&limit), Some(usize::MAX - 5));
    assert_eq!(Tokens::default().issue(&limit), None);
    assert_eq!(last.issue(&limit), Some(usize::MAX - 3));
    assert_eq!(last.issue(&limit), None);
}

enum Kind {
    Catch(usize),
    Binding(u32, Undo),
    Progv,
    Fresh { pair: [usize; 2], previous: usize },
    Lexical { token: usize, tags: usize },
    Protect,
    Running { token: usize, target: usize },
}

struct Record {
    owner: usize,
    depth: usize,
    landing: usize,
    kind: Kind,
}

/// Empty storage a finished chain left behind (Chain::take_spare).
pub(super) struct Spare {
    bindings: Table,
    records: Vec<Record>,
}

#[derive(Default)]
pub(super) struct Local {
    tokens: Tokens,
    bindings: Table,
    records: Vec<Record>,
    target: usize,
    floor: usize,
    propagate: bool,
}

// An address points into the fixed atomic globals slice, never into the
// moving heap or the binding table. Zero keys always miss, even for index 0.
#[repr(C)]
#[derive(Clone, Copy, Default)]
struct GlobalRead {
    key: usize,
    address: *const AtomicUsize,
}

const _: () = {
    use std::mem::offset_of;
    assert!(offset_of!(Chain<'static>, keyword_adoption) == CHAIN_KEYWORD_ADOPTION as usize);
    assert!(offset_of!(Chain<'static>, global_reads) == 0);
    assert!(offset_of!(Chain<'static>, movable_reads) == CHAIN_MOVABLE_READS as usize);
    assert!(size_of::<[usize; 2]>() == ALIGNMENT as usize);
    assert!(MOVABLE_READ_SLOTS.is_power_of_two() && MOVABLE_READ_SLOTS >= 32);
    assert!(SYMBOL_VALUE_OFFSET as usize == 4 * size_of::<usize>());
    assert!(offset_of!(GlobalRead, key) == 0);
    assert!(offset_of!(GlobalRead, address) == GLOBAL_READ_ADDRESS as usize);
    assert!(size_of::<GlobalRead>() == GLOBAL_READ_STRIDE as usize);
};

#[repr(C)]
#[derive(Default)]
pub(super) struct Chain<'a> {
    global_reads: [GlobalRead; GLOBAL_READ_SLOTS as usize],
    // Derived only from live bindings or validated heap symbols. The
    // record remains the root. Discard all copies before roots can move.
    // Group by 32 for array Default. The machine code sees contiguous pairs.
    movable_reads: [[[usize; 2]; 32]; MOVABLE_READ_SLOTS as usize / 32],
    // All native entries for one image share this monotonic guard. Only
    // standalone test chains created with Default can lack the pointer.
    keyword_adoption: Option<&'a AtomicUsize>,
    tokens: Tokens,
    bindings: Table,
    globals: &'a [AtomicUsize],
    plists: &'a [AtomicUsize],
    symbols: &'a [super::Symbol],
    writers: &'a [usize],
    records: Vec<Record>,
    target: usize,
    // One-based record indices, newest binding first. Symbol relocation
    // or a stack switch invalidates the address-based bucket assignment.
    fresh_heads: Option<[usize; FRESH_BUCKETS]>,
    /// Records below this index belong to Lisp frames suspended under a
    /// nested entry. Unless the entry propagates transfers, none may be
    /// selected: the native frames in between cannot be unwound.
    floor: usize,
    /// Whether the innermost nested entry hands a transfer that leaves it
    /// to the suspended frames, as an interrupt does.
    propagate: bool,
}

/// Whether PENDING is a transfer under way: values delivered to a CATCH
/// or BLOCK, or a GO.
pub(super) fn transferring(pending: usize) -> bool {
    pending == DELIVER || pending >= GO_BASE
}

pub(super) fn pinned_index(symbols: &[super::Symbol], symbol: usize) -> Option<usize> {
    let base = symbols.as_ptr().addr() + HEAP_TAG as usize;
    let offset = symbol.checked_sub(base)?;
    let stride = size_of::<super::Symbol>();
    let index = offset / stride;
    (offset.is_multiple_of(stride) && index < symbols.len()).then_some(index)
}

impl<'a> Chain<'a> {
    pub fn new(
        keyword_adoption: &'a AtomicUsize,
        globals: &'a [AtomicUsize],
        symbols: &'a [super::Symbol],
        plists: &'a [AtomicUsize],
        writers: &'a [usize],
    ) -> Self {
        Self {
            keyword_adoption: Some(keyword_adoption),
            globals,
            plists,
            writers,
            symbols,
            ..Self::default()
        }
    }

    /// The binding table and record list of a chain whose execution has
    /// finished, for a later chain to reuse. None unless both are empty:
    /// every binding unwound and every record popped. Tokens are never
    /// reused, since a closure may still hold one of a finished chain.
    pub(super) fn take_spare(&mut self) -> Option<Spare> {
        if !self.records.is_empty() || !self.bindings.is_empty() {
            return None;
        }
        Some(Spare {
            bindings: std::mem::take(&mut self.bindings),
            records: std::mem::take(&mut self.records),
        })
    }

    /// Install storage from `take_spare` in this new, empty chain.
    pub(super) fn reuse(&mut self, spare: Spare) {
        debug_assert!(self.records.is_empty() && self.bindings.is_empty());
        self.bindings = spare.bindings;
        self.records = spare.records;
    }

    pub(super) fn swap_local(&mut self, local: &mut Local) {
        self.invalidate_reads();
        std::mem::swap(&mut self.tokens, &mut local.tokens);
        std::mem::swap(&mut self.bindings, &mut local.bindings);
        std::mem::swap(&mut self.records, &mut local.records);
        std::mem::swap(&mut self.target, &mut local.target);
        std::mem::swap(&mut self.floor, &mut local.floor);
        std::mem::swap(&mut self.propagate, &mut local.propagate);
    }

    /// Mark the current records as suspended while Lisp runs nested on
    /// this stack. Unless PROPAGATE, transfers cannot select them.
    /// Returns the state to restore.
    pub(super) fn enter_nested(&mut self, propagate: bool) -> (usize, usize, bool) {
        let saved = (self.floor, self.target, self.propagate);
        self.floor = self.records.len();
        self.propagate = propagate;
        saved
    }

    /// The nested Lisp has returned and popped everything it pushed. A
    /// transfer escaping it keeps its target in the suspended records.
    pub(super) fn leave_nested(&mut self, (floor, target, propagate): (usize, usize, bool), escaping: bool) {
        assert_eq!(self.records.len(), self.floor, "nested entry left dynamic records");
        self.floor = floor;
        self.propagate = propagate;
        if !escaping {
            self.target = target;
        }
    }

    /// The lowest record a transfer may select.
    fn selectable(&self) -> usize {
        if self.propagate { 0 } else { self.floor }
    }

    fn invalidate_reads(&mut self) {
        self.global_reads.fill(GlobalRead::default());
        self.movable_reads.as_flattened_mut().fill([0; 2]);
        self.fresh_heads = None;
    }

    #[inline]
    fn read_slot(&mut self, symbol: usize) -> &mut [usize; 2] {
        let slot = (symbol / ALIGNMENT as usize) % MOVABLE_READ_SLOTS as usize;
        &mut self.movable_reads.as_flattened_mut()[slot]
    }

    fn remember_read(&mut self, symbol: usize, local: Option<usize>) {
        *self.read_slot(symbol) = match local {
            Some(v) if v == RESERVED_TAG as usize => [0; 2],
            Some(v) => [symbol, v],
            None => [symbol, RESERVED_TAG as usize],
        };
    }

    fn fresh_bucket(symbol: usize) -> usize {
        (symbol / ALIGNMENT as usize) % FRESH_BUCKETS
    }

    // Rebuild lazily after a collection or stack switch. Only indices
    // are duplicated here. Names and values stay in their traced records.
    #[cold]
    fn index_fresh(&mut self) {
        let mut heads = [0; FRESH_BUCKETS];
        for (i, record) in self.records.iter_mut().enumerate() {
            if let Kind::Fresh { pair, previous } = &mut record.kind {
                let head = &mut heads[Self::fresh_bucket(pair[0])];
                *previous = std::mem::replace(head, i + 1);
            }
        }
        self.fresh_heads = Some(heads);
    }

    #[inline(always)]
    fn fresh_cell(&mut self, symbol: usize) -> Option<&mut usize> {
        if self.fresh_heads.is_none() {
            self.index_fresh();
        }
        let mut cursor = self.fresh_heads.as_ref()?[Self::fresh_bucket(symbol)];
        loop {
            let slot = cursor.checked_sub(1)?;
            let Kind::Fresh { pair, previous } = &self.records[slot].kind else {
                unreachable!()
            };
            if pair[0] == symbol {
                let Kind::Fresh { pair, .. } = &mut self.records[slot].kind else {
                    unreachable!()
                };
                return Some(&mut pair[1]);
            }
            cursor = *previous;
        }
    }

    // No allocation between reserving the record and pushing it. If
    // the index is invalid, the next lookup will rebuild all links.
    fn bind_fresh(&mut self, symbol: usize, value: usize) -> Kind {
        self.remember_read(symbol, Some(value));
        let previous = match &mut self.fresh_heads {
            Some(heads) => std::mem::replace(
                &mut heads[Self::fresh_bucket(symbol)],
                self.records.len() + 1,
            ),
            None => 0,
        };
        Kind::Fresh { pair: [symbol, value], previous }
    }

    fn forget_fresh(&mut self, symbol: usize, previous: usize) {
        // Restore only the immediately enclosing binding of this exact
        // symbol. An empty, valid bucket proves there is no local binding.
        // An invalid index or a collision must fall back to a full lookup.
        if self.fresh_heads.is_some() && previous != 0
            && let Kind::Fresh { pair, .. } = &self.records[previous - 1].kind
            && pair[0] == symbol
        {
            self.remember_read(symbol, Some(pair[1]));
        } else if self.read_slot(symbol)[0] == symbol {
            if previous == 0 && self.fresh_heads.is_some() {
                self.remember_read(symbol, None);
            } else {
                *self.read_slot(symbol) = [0; 2];
            }
        }
        if let Some(heads) = &mut self.fresh_heads {
            let head = &mut heads[Self::fresh_bucket(symbol)];
            debug_assert_eq!(*head, self.records.len() + 1);
            *head = previous;
        }
    }

    /// BASE is the untagged address of a live heap object. Its header
    /// is immutable until the next safepoint, even in a thread team.
    pub(super) unsafe fn has_symbol_header(base: usize) -> bool {
        let header = unsafe { std::ptr::with_exposed_provenance::<usize>(base).read() };
        crate::verify::header(SYMBOL_LAYOUT, 6).ok() == Some(header as u64)
    }

    /// SYMBOL is a live, validated non-image symbol. Its global cell
    /// must be loaded afresh, since another thread can write it.
    unsafe fn global_value(symbol: usize) -> usize {
        let address = symbol - HEAP_TAG as usize + SYMBOL_VALUE_OFFSET as usize;
        let cell = std::ptr::with_exposed_provenance::<AtomicUsize>(address);
        unsafe { &*cell }.load(Ordering::Acquire)
    }

    /// SYMBOL must be a valid tagged value in this execution. No poll or
    /// collection can move it during this read. Pinned symbols have a
    /// separate globals array and must never use the heap slot offset.
    #[inline(always)]
    unsafe fn read_value(&mut self, symbol: usize) -> Option<usize> {
        if let Some(index) = self.index(symbol) {
            return self.special(index, None);
        }
        if symbol & TAG_MASK as usize != HEAP_TAG as usize {
            return None;
        }
        if let Some(value) = self.fresh_cell(symbol).copied() {
            self.remember_read(symbol, Some(value));
            return Some(value);
        }
        let base = symbol - HEAP_TAG as usize;
        if !unsafe { Self::has_symbol_header(base) } {
            return None;
        }
        // Block 2, word 0. Use the same acquire load in team and solo mode.
        self.remember_read(symbol, None);
        Some(unsafe { Self::global_value(symbol) })
    }

    /// READ-FUNCTION of an image symbol's ordinary function, without the
    /// heap lock while threads run. A static slot's value is the binding
    /// unless a closure binding retains a displaced definition, and none
    /// exists while `DISPLACED` is zero. None sends the call to the locked
    /// path: other slots, and any process with a displaced definition.
    pub(super) unsafe fn read_function_unlocked(exec: &super::Execution, symbol: usize) -> Option<usize> {
        if super::DISPLACED.load(Ordering::SeqCst) != 0 {
            return None;
        }
        let chain = unsafe { &*exec.chain.cast::<Chain>() };
        let address = chain.symbols[chain.index(symbol)?].linkage.load(Ordering::Acquire);
        let context = unsafe { exec.context.cast::<super::PollContext>().as_ref() }?;
        if !context.bindings.as_ptr_range().contains(&std::ptr::with_exposed_provenance(address)) {
            return None;
        }
        // SAFETY: the address lies in this window's checked binding slots.
        let callable = unsafe { &*std::ptr::with_exposed_provenance::<AtomicUsize>(address) }.load(Ordering::Acquire);
        Some(if callable == 0 { exec.nil } else { callable })
    }

    /// Whether `symbol` is an image symbol with a global value word.
    pub(super) fn pinned(&self, symbol: usize) -> bool {
        self.index(symbol).is_some()
    }

    fn index(&self, symbol: usize) -> Option<usize> {
        pinned_index(self.symbols, symbol)
    }

    // A relocated LET name or an element of the live PROGV names list.
    // The caller reserves the record and pushes it immediately on success.
    unsafe fn bind_symbol(&mut self, exec: &mut Execution, symbol: usize, value: usize) -> Option<Kind> {
        if let Some(index) = self.index(symbol) {
            return match self.bind_pinned(index as u32, value) {
                Ok(undo) => Some(Kind::Binding(index as u32, undo)),
                Err(_) => {
                    exec.pending = exec.storage_error;
                    None
                }
            };
        }
        // SAFETY: the caller supplies a valid tagged Lisp word. The heap
        // header cannot move or change until this thread reaches a poll.
        if symbol & TAG_MASK as usize != HEAP_TAG as usize
            || !unsafe { Self::has_symbol_header(symbol - HEAP_TAG as usize) }
        {
            exec.pending = exec.type_error;
            return None;
        }
        Some(self.bind_fresh(symbol, value))
    }

    fn bind_pinned(
        &mut self,
        index: u32,
        value: usize,
    ) -> Result<Undo, std::collections::TryReserveError> {
        // Both PROGV and ordinary bindings shadow globals. Only a global
        // lookup can refill the slot, so restoring a binding needs no work.
        self.global_reads[index as usize % GLOBAL_READ_SLOTS as usize].key = 0;
        self.bindings.bind(index, value)
    }

    fn special(&mut self, index: usize, store: Option<usize>) -> Option<usize> {
        let global = self.globals.get(index)?;
        Some(match (self.bindings.lookup(index as u32), store) {
            (Some(cell), Some(value)) => {
                *cell = value;
                value
            }
            (None, Some(value)) => {
                global.store(value, Ordering::Release);
                value
            }
            (Some(cell), None) => *cell,
            (None, None) => {
                self.global_reads[index % GLOBAL_READ_SLOTS as usize] = GlobalRead {
                    key: index + 1,
                    address: global,
                };
                global.load(Ordering::Acquire)
            }
        })
    }

    // Only the window's tables are shared. Nothing in the returned chain
    // borrows the spawner's stack, bindings, read caches or control records.
    pub(super) fn child(&self) -> Chain<'a> {
        Chain::new(
            self.keyword_adoption.unwrap(),
            self.globals,
            self.symbols,
            self.plists,
            self.writers,
        )
    }

    /// Snapshot the current execution, newest binding first. Pinned
    /// symbols use shallow binding. The innermost value is in the table
    /// and each undo record holds the value of the next outer binding.
    /// Movable symbols already keep their values directly in the records.
    pub(super) fn debug_bindings(
        &mut self,
        frames: &std::collections::BTreeMap<usize, usize>,
        nil: usize,
        words: &mut Vec<usize>,
    ) {
        let mut shadowed = std::collections::BTreeMap::new();
        for record in self.records.iter().rev() {
            let (symbol, value) = match &record.kind {
                Kind::Fresh { pair, .. } => (pair[0], pair[1]),
                Kind::Binding(index, undo) => {
                    let Some(symbol) = self.symbols.get(*index as usize) else {
                        continue;
                    };
                    let value = shadowed
                        .remove(index)
                        .or_else(|| self.bindings.lookup(*index).copied());
                    if let Undo::Direct {
                        previous: Some(previous),
                        ..
                    }
                    | Undo::Shadow { previous, .. } = undo
                    {
                        shadowed.insert(*index, *previous);
                    }
                    let Some(value) = value else { continue };
                    (
                        std::ptr::from_ref(symbol).expose_provenance() | HEAP_TAG as usize,
                        value,
                    )
                }
                _ => continue,
            };
            // Account for shadowing even by the interrupt itself, but
            // publish neither its bindings nor any native stack address.
            if let Some(&number) = frames.get(&record.owner) {
                let bound = value != MARKER_TAG as usize;
                words.extend([
                    number << 1,
                    symbol,
                    (bound as usize) << 1,
                    if bound { value } else { nil },
                ]);
            }
        }
    }

    pub(super) fn local_roots(&mut self) -> impl Iterator<Item = &mut usize> {
        self.invalidate_reads();
        Self::dynamic_roots(&mut self.records, &mut self.bindings)
    }

    fn dynamic_roots<'r>(
        records: &'r mut [Record],
        bindings: &'r mut Table,
    ) -> impl Iterator<Item = &'r mut usize> {
        records
            .iter_mut()
            .flat_map(|record| match &mut record.kind {
                Kind::Catch(tag) => std::slice::from_mut(tag),
                Kind::Binding(_, Undo::Direct {
                    previous: Some(previous),
                    ..
                })
                | Kind::Binding(_, Undo::Shadow { previous, .. }) => std::slice::from_mut(previous),
                Kind::Fresh { pair, .. } => pair.as_mut_slice(),
                _ => &mut [],
            })
            .chain(bindings.roots())
    }

    pub(super) fn inspection_roots(&mut self) -> impl Iterator<Item = (&'static str, usize, usize)> + '_ {
        self.invalidate_reads();
        Self::dynamic_roots(&mut self.records, &mut self.bindings).enumerate()
            .map(|(i, v)| ("dynamic", i, *v))
            .chain(self.globals.iter().enumerate().map(|(i,v)| ("global", i, v.load(Ordering::Relaxed))))
            .chain(self.plists.iter().enumerate().map(|(i,v)| ("plist", i, v.load(Ordering::Relaxed))))
    }

    // Relocation visits these once with all other executions stopped.
    // Parked workers publish only local_roots.
    pub(super) fn shared_roots(&self) -> impl Iterator<Item = &AtomicUsize> {
        self.plists.iter().chain(self.globals)
    }

    pub(super) fn suspended_transfer(&self) -> bool {
        self.records
            .iter()
            .any(|r| matches!(r.kind,Kind::Running{ token, .. } if token != 0))
    }

    pub fn empty(&self) -> bool {
        self.records.is_empty() && self.bindings.empty()
    }

    /// The CATCH records owned by frames in [LO, HI), oldest first, as
    /// (owner, packet depth, landing, tag), into FOUND. False if a frame in
    /// that range owns any other kind of record, or one below LO does.
    pub(super) fn catches_in(&self, lo: usize, hi: usize, found: &mut Vec<[usize; 4]>) -> bool {
        found.clear();
        for record in self.records[self.floor..].iter().rev() {
            if record.owner >= hi {
                break;
            }
            match record.kind {
                Kind::Catch(tag) if record.owner >= lo => {
                    found.push([record.owner, record.depth, record.landing, tag]);
                }
                _ => return false,
            }
        }
        found.reverse();
        true
    }

    /// Whether every record of this entry belongs to a frame at or above HI.
    pub(super) fn clear_below(&self, hi: usize) -> bool {
        self.records[self.floor..].last().is_none_or(|r| r.owner >= hi)
    }

    /// Establish again a CATCH that [`Chain::catches_in`] reported.
    pub(super) fn restore_catch(&mut self, [owner, depth, landing, tag]: [usize; 4]) -> bool {
        if self.records.try_reserve(1).is_err() {
            return false;
        }
        self.records.push(Record { owner, depth, landing, kind: Kind::Catch(tag) });
        true
    }

    /// Whether the frame OWNER has dynamic records that a transfer
    /// leaving it would have to undo.
    #[cfg_attr(not(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64"))), allow(dead_code))]
    pub(super) fn owns_records(&self, owner: usize) -> bool {
        self.records.last().is_some_and(|r| r.owner == owner)
    }

    // No packet or landing work separates consecutive movable bindings
    // with the same owner and saved depth.
    #[inline]
    fn pop_fresh(&mut self, owner: usize, depth: Option<usize>) -> bool {
        let Some(Record { owner: frame, depth: saved, kind: Kind::Fresh { pair, previous }, .. }) =
            self.records.last()
        else {
            return false;
        };
        if *frame != owner || depth.is_some_and(|d| d != *saved) {
            return false;
        }
        let (symbol, previous) = (pair[0], *previous);
        self.records.pop();
        self.forget_fresh(symbol, previous);
        true
    }

    #[inline(never)]
    fn unbind_pinned(&mut self, owner: usize) {
        let r = self.records.pop().unwrap();
        assert_eq!(r.owner, owner);
        let Kind::Binding(_, undo) = r.kind else { unreachable!() };
        self.bindings.restore(undo);
    }

    #[inline(never)]
    fn unwind(&mut self, owner: usize, pending: &mut usize, packets: &mut Packets) -> usize {
        while let Some(slot) = self.records.len().checked_sub(1) {
            let r = &mut self.records[slot];
            if r.owner != owner {
                break;
            }
            let depth = r.depth;
            packets.unwind_to(depth, *pending == DELIVER);
            match r.kind {
                Kind::Binding(..) => self.unbind_pinned(owner),
                Kind::Fresh { .. } => {
                    while self.pop_fresh(owner, Some(depth)) {}
                }
                Kind::Lexical { tags, .. } if *pending >= GO_BASE && self.target == slot => {
                    let index = *pending - GO_BASE;
                    assert!(index < tags);
                    *pending = 0;
                    // GO re-enters the same dynamic extent.
                    return r.landing + index;
                }
                Kind::Catch(_) | Kind::Lexical { tags: 0, .. }
                    if *pending == DELIVER && self.target == slot =>
                {
                    *pending = 0;
                    let landing = r.landing;
                    self.records.pop();
                    return landing;
                }
                Kind::Protect => {
                    // All cleanup paths have one packet above the saved
                    // prefix, even an error or GO that delivers no values.
                    if *pending != DELIVER {
                        packets.push_empty();
                    }
                    // A throw escaping cleanup discards this record on
                    // the next pass. Keep it in place until then.
                    r.kind = Kind::Running {
                        token: *pending,
                        target: self.target,
                    };
                    *pending = 0;
                    return r.landing;
                }
                Kind::Progv | Kind::Catch(_) | Kind::Lexical { .. } | Kind::Running { .. } => {
                    self.records.pop();
                }
            }
        }
        0
    }
}

#[test]
fn movable_bindings_skip_control_frames_and_restore_shadowed_values() {
    let mut chain = Chain::default();
    let name = HEAP_TAG as usize + ALIGNMENT as usize;
    let other = name + FRESH_BUCKETS * ALIGNMENT as usize;
    let mut packets = Packets::default();
    let mut pending = CONTROL_ERROR;
    for (owner, symbol, value) in [(1, name, 10), (2, other, 20), (3, name, 30)] {
        let kind = chain.bind_fresh(symbol, value);
        chain.records.push(Record { owner, depth: 0, landing: 0, kind });
        // Grow the vector and interleave unrelated control records.
        for _ in 0..128 {
            chain.records.push(Record { owner, depth: 0, landing: 0, kind: Kind::Progv });
        }
        assert_eq!(chain.fresh_cell(symbol).copied(), Some(value));
    }
    assert_eq!(chain.fresh_cell(other).copied(), Some(20));
    assert_eq!(chain.fresh_cell(name).copied(), Some(30));
    // Move the middle binding to a different bucket. The inner binding
    // must now link directly to the outer one after reconstruction.
    let moved = other + ALIGNMENT as usize;
    for root in chain.local_roots() {
        if *root == other {
            *root = moved;
        }
    }
    assert_eq!(chain.fresh_cell(other), None);
    assert_eq!(chain.fresh_cell(moved).copied(), Some(20));
    assert_eq!(chain.fresh_cell(name).copied(), Some(30));
    chain.unwind(3, &mut pending, &mut packets);
    assert_eq!(chain.fresh_cell(name).copied(), Some(10));
    assert_eq!(chain.fresh_cell(moved).copied(), Some(20));
    // Unwinding while the index is invalid must not trust old links.
    drop(chain.local_roots());
    chain.unwind(2, &mut pending, &mut packets);
    assert_eq!(chain.fresh_cell(moved), None);
    assert_eq!(chain.fresh_cell(name).copied(), Some(10));
    chain.unwind(1, &mut pending, &mut packets);
    assert_eq!(chain.fresh_heads, Some([0; FRESH_BUCKETS]));
    assert_eq!(chain.fresh_cell(name), None);
}

#[test]
fn fresh_pop_restores_only_proven_values() {
    let mut chain = Chain::default();
    let name = HEAP_TAG as usize + ALIGNMENT as usize;
    chain.index_fresh();
    for (depth, value) in [(0, 40), (1, 42), (1, 44)] {
        let kind = chain.bind_fresh(name, value);
        chain.records.push(Record { owner: 1, depth, landing: 0, kind });
    }
    assert!(!chain.pop_fresh(2, None));
    assert!(chain.pop_fresh(1, Some(1)));
    assert_eq!(chain.movable_reads.as_flattened()[1], [name, 42]);
    assert!(chain.pop_fresh(1, Some(1)));
    assert!(!chain.pop_fresh(1, Some(1)));
    assert_eq!(*chain.read_slot(name), [name, 40]);
    let other = name + MOVABLE_READ_SLOTS as usize * ALIGNMENT as usize;
    let kind = chain.bind_fresh(other, 46);
    chain.records.push(Record { owner: 1, depth: 1, landing: 0, kind });
    assert!(chain.pop_fresh(1, None));
    assert_eq!(*chain.read_slot(name), [0; 2]);
    assert_eq!(chain.fresh_cell(name).copied(), Some(40));
    chain.remember_read(name, Some(40));
    assert!(chain.pop_fresh(1, None));
    assert_eq!(chain.movable_reads.as_flattened()[1], [name, RESERVED_TAG as usize]);
    chain.invalidate_reads();
    let kind = chain.bind_fresh(name, 42);
    chain.records.push(Record { owner: 1, depth: 0, landing: 0, kind });
    assert!(chain.pop_fresh(1, None));
    assert_eq!(chain.movable_reads.as_flattened()[1], [0; 2]);
}

#[test]
fn movable_binding_index_tracks_roots_and_execution() {
    let mut chain = Chain::default();
    // Synthetic identities used only for comparisons, never dereferenced.
    let name = HEAP_TAG as usize + ALIGNMENT as usize;
    let collision = name + FRESH_BUCKETS * ALIGNMENT as usize;
    let moved = name + ALIGNMENT as usize;
    let kind = chain.bind_fresh(name, 42);
    assert_eq!(chain.movable_reads.as_flattened()[1], [name, 42]);
    chain.records.push(Record {
        owner: 1,
        depth: 0,
        landing: 0,
        kind,
    });
    assert_eq!(chain.fresh_cell(name).copied(), Some(42));
    assert_eq!(chain.fresh_cell(collision), None);
    assert_eq!(chain.fresh_cell(name).copied(), Some(42));
    assert_eq!(chain.fresh_cell(moved), None);
    // Simulate relocation into a previously empty bucket.
    *chain.local_roots().next().unwrap() = moved;
    assert_eq!(chain.movable_reads.as_flattened()[1], [0; 2]);
    assert_eq!(chain.fresh_cell(name), None);
    assert_eq!(chain.fresh_cell(moved).copied(), Some(42));
    chain.remember_read(moved, Some(42));
    let mut parked = Local::default();
    chain.swap_local(&mut parked);
    assert_eq!(chain.movable_reads.as_flattened()[2], [0; 2]);
    assert_eq!(chain.fresh_cell(moved), None);
    chain.swap_local(&mut parked);
    assert_eq!(chain.fresh_cell(moved).copied(), Some(42));
    chain.remember_read(moved, Some(42));
    *chain.local_roots().next().unwrap() = name;
    assert_eq!(chain.movable_reads.as_flattened()[2], [0; 2]);
    assert_eq!(chain.fresh_cell(moved), None);
    assert_eq!(chain.fresh_cell(name).copied(), Some(42));
    let mut pending = CONTROL_ERROR;
    chain.unwind(1, &mut pending, &mut Packets::default());
    assert_eq!(chain.fresh_cell(name), None);
}

// Called only with valid tagged values owned by the active execution.
// Bignums and ratios are immutable and canonical, so equal values have
// equal components even when separately allocated.
pub(super) unsafe fn eql(a: usize, b: usize) -> bool {
    if a == b {
        return true;
    }
    if a & TAG_MASK as usize != HEAP_TAG as usize || b & TAG_MASK as usize != HEAP_TAG as usize {
        return false;
    }
    // Match immediate singles: keep signed zeros and NaN payloads distinct.
    if let Some(bits) = unsafe { crate::data::double_bits(a) } {
        return unsafe { crate::data::double_bits(b) } == Some(bits);
    }
    if let Some(parts) = unsafe { crate::data::complex_key(a) } {
        return unsafe { crate::data::complex_key(b) } == Some(parts);
    }
    unsafe {
        crate::data::boxed_exact(a) && crate::data::boxed_exact(b) && exact(a) == exact(b)
    }
}

// No poll or Lisp call. A read substitutes the caller's private sentinel
// for the runtime marker so Lisp can signal UNBOUND-VARIABLE after return.
lisp_entry! {
pub(super) unsafe fn symbol_cell(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    if let (6 | 7, &[pair, value]) = (mode, args)
        && unsafe { super::team::cons_view(exec) }.store_in_nursery(pair, mode == 7, value)
    {
        return value;
    }
    if let (0, &[symbol, default]) = (mode, args) {
        return match unsafe { chain.read_value(symbol) } {
            Some(value) if value == MARKER_TAG as usize => default,
            Some(value) => value,
            None => {
                exec.pending = exec.storage_error;
                0
            }
        };
    }
    if let (1, &[symbol, value]) = (mode, args)
        && let Some(cell) = chain.fresh_cell(symbol)
    {
        *cell = value;
        chain.remember_read(symbol, Some(value));
        return value;
    }
    unsafe { symbol_cell_slow(exec, chain, mode, args) }
}
}

#[inline(never)]
unsafe fn symbol_cell_slow(
    exec: &mut Execution,
    chain: &mut Chain<'_>,
    mode: u32,
    args: &[usize],
) -> usize {
    let len = args.len();
    if let (8, &[symbol]) = (mode, args) {
        return chain.index(symbol).map_or(exec.nil, |i| i << 1);
    }
    // A missed optional inline probe always runs the session resolver.
    if mode == 14 && len == 2 {
        return exec.nil;
    }
    // The resolver needs only the ordinary (non-SETF) function.
    // Targets without an inline symbol-link load use READ-FUNCTION.
    let ordinary;
    let (mode, args) = if let (13, &[symbol]) = (mode, args) {
        ordinary = [symbol, exec.nil];
        (9, ordinary.as_slice())
    } else {
        (mode, args)
    };
    if let (9 | 11 | 12, &[symbol, writer]) | (10 | 11, &[symbol, writer, _]) = (mode, args) {
        let pinned = chain.index(symbol);
        let setter = writer != exec.nil;
        let address = pinned.map_or(0, |index| {
            if setter {
                chain.writers.get(index).copied().unwrap_or(0)
            } else {
                chain.symbols[index].linkage.load(Ordering::Acquire)
            }
        });
        // A prelinked slot always belongs to the primary window. Names
        // introduced by LOAD instead get stable storage in its helper arena.
        let context = unsafe { exec.context.cast::<super::PollContext>().as_mut() };
        let static_slot = address != 0
            && context.as_ref().is_none_or(|ctx| {
                ctx.bindings
                    .as_ptr_range()
                    .contains(&std::ptr::with_exposed_provenance(address))
            });
        // Reserving a call site must never replace an image binding.
        if mode == 12 && static_slot {
            return exec.nil;
        }
        let closure = |value| {
            let heap = unsafe { &*exec.heap.cast::<super::ConsSpace>() };
            heap.objects.layout(value) == Some(CALLABLE_LAYOUT)
        };
        // A new name in the helper arena may alias a pinned image
        // function just as an existing primary binding can.
        let publishable = mode == 11
            && args.len() == 3
            && (closure(args[2])
                || context.as_ref().is_some_and(|ctx| {
                    let matches = |b: &super::Body| {
                        std::ptr::from_ref(&*b.callable).addr() | CALLABLE_TAG as usize == args[2]
                    };
                    // LOAD normally publishes the body it just appended.
                    // Search newest first so a run of N definitions needs
                    // N probes. Aliases still check every older body.
                    ctx.helpers
                        .as_ref()
                        .is_some_and(|arena| arena.code.bodies.iter().rev().any(matches))
                        || ctx.bodies.iter().any(matches)
                }));
        if !static_slot {
            let Some(arena) = context.and_then(|ctx| ctx.helpers.as_deref_mut()) else {
                return exec.nil;
            };
            let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
            let mut link = if pinned.is_none() {
                let Some(link) = heap.objects.symbol_link(symbol) else {
                    return exec.nil;
                };
                Some(link)
            } else {
                None
            };
            let mut key = link.as_deref().copied().unwrap_or(symbol);
            // Forward callers need the same stable identity as a later
            // DEFUN. Both function cells remain zero until publication.
            let reserve = mode == 12;
            if (publishable || reserve) && !arena.functions.contains_key(&key) {
                let pair = Box::<[AtomicUsize; 3]>::default();
                // The symbol, so that a saved image can rebuild the cell.
                pair[2].store(symbol, Ordering::Relaxed);
                let first = pair.as_ptr().expose_provenance();
                if let Some(raw) = link.take() {
                    *raw = first;
                    key = first;
                } else if let Some(index) = pinned {
                    let _ = chain.symbols[index].linkage.compare_exchange(
                        0,
                        first,
                        Ordering::Release,
                        Ordering::Relaxed,
                    );
                }
                arena.functions.insert(key, pair);
            }
            let Some(pair) = arena.functions.get(&key) else {
                return exec.nil;
            };
            let cell = &pair[usize::from(setter)];
            if (publishable || mode == 10)
                && let Some(&slot) = arena.named_slots.get(&(key, setter))
            {
                let target = if publishable {
                    args[2]
                } else {
                    arena.code.slot(slot + 1).unwrap().load(Ordering::Acquire)
                };
                arena
                    .code
                    .slot(slot)
                    .unwrap()
                    .store(target, Ordering::Release);
            }
            if publishable {
                cell.store(args[2], Ordering::Release);
            } else if mode == 10 {
                cell.store(0, Ordering::Release);
            } else if mode == 9 {
                let value = cell.load(Ordering::Acquire);
                if value != 0 {
                    return value;
                }
            }
            return exec.nil;
        }
        // SAFETY: link_function exposes only checked, aligned slots
        // owned by the invoking window. They outlive this chain.
        let slot = unsafe { &*std::ptr::with_exposed_provenance::<AtomicUsize>(address) };
        let callable = slot.load(Ordering::Acquire);
        if callable == 0 {
            return exec.nil;
        }
        // The context and linkage slice belong to this synchronous entry.
        let Some(context) = context else {
            if mode != 9 {
                exec.pending = exec.storage_error;
            }
            return callable;
        };
        let index = (address - context.bindings.as_ptr().addr()) / size_of::<AtomicUsize>();
        let key = index as u32;
        let epoch = &context.epochs[index];
        let removed = context
            .closure_bindings
            .get(&key)
            .filter(|r| r.epoch == epoch.get() && r.original != exec.nil);
        if mode == 9 {
            return if removed.is_some() {
                exec.nil
            } else {
                callable
            };
        }
        let replacement = if mode == 10 {
            if removed.is_some() {
                return exec.nil;
            }
            if !closure(args[2]) {
                exec.pending = exec.type_error;
                return exec.nil;
            }
            args[2]
        } else if let Some(&body) = args.get(2) {
            // Accept only installed code or a managed closure.
            if !publishable {
                exec.pending = exec.type_error;
                return exec.nil;
            }
            body
        } else {
            let Some(record) = removed else {
                return exec.nil;
            };
            record.original
        };
        if mode == 10 {
            super::DISPLACED.fetch_add(1, Ordering::SeqCst);
        }
        super::publish(
            slot,
            epoch,
            replacement,
            context.bodies,
            context.dependents.get(&key),
        );
        if closure(replacement) {
            context.closure_bindings.insert(
                key,
                super::ClosureBinding {
                    original: if mode == 10 { callable } else { exec.nil },
                    epoch: epoch.get(),
                },
            );
        } else {
            context.closure_bindings.remove(&key);
        }
        return exec.nil;
    }
    if mode >= 4 {
        let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
        heap.advance(exec.cons_next);
        let result = match (mode, args) {
            (4, &[symbol]) | (5, &[symbol, _]) => {
                // NIL has a list tag and occupies the final pinned root.
                let index = if symbol == exec.nil {
                    Some(chain.symbols.len())
                } else {
                    chain.index(symbol)
                };
                if let Some(i) = index {
                    if mode == 5 {
                        chain.plists[i].store(args[1], Ordering::Release);
                    }
                    Some(chain.plists[i].load(Ordering::Acquire))
                } else if mode == 5 {
                    heap.store_symbol_plist(symbol, args[1]).then_some(args[1])
                } else {
                    heap.objects.symbol_plist(symbol)
                }
            }
            (6 | 7, &[pair, value]) => heap.store(pair, mode == 7, value).then_some(value),
            _ => None,
        };
        return result.unwrap_or_else(|| {
            exec.pending = exec.type_error;
            0
        });
    }
    if let (3, [symbol, home] | [symbol, home, _]) = (mode, args) {
        let (symbol, home) = (*symbol, *home);
        if args.len() == 3 && args[2] != exec.nil {
            chain.keyword_adoption.unwrap().store(1, Ordering::Release);
        }
        let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
        let changed = if chain.index(symbol).is_some() {
            let text_state = unsafe { &mut *exec.text_state.cast::<super::text::TextState>() };
            let literals = unsafe { &*exec.literals.cast::<Vec<super::PackedString>>() };
            if home == exec.nil {
                text_state.change_home(symbol, None)
            } else {
                heap.string_value(home)
                    .or_else(|| {
                        literals
                            .iter()
                            .find(|s| s.tagged() == home)
                            .map(super::PackedString::text)
                    })
                    .and_then(|pkg| text_state.change_home(symbol, Some(&pkg)))
            }
            .is_some()
        } else {
            heap.store_symbol_home(symbol, home)
        };
        if !changed {
            exec.pending = exec.storage_error;
        }
        return symbol;
    }
    let (symbol, value) = match (mode, args) {
        (1, &[symbol, value]) => (symbol, value),
        (2, &[symbol]) => (symbol, MARKER_TAG as usize),
        _ => {
            exec.pending = exec.type_error;
            return 0;
        }
    };
    let result = if let Some(index) = chain.index(symbol) {
        chain.special(index, Some(value))
    } else if let Some(cell) = chain.fresh_cell(symbol) {
        *cell = value;
        chain.remember_read(symbol, Some(value));
        Some(value)
    } else {
        let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
        heap.advance(exec.cons_next);
        heap.store_symbol_value(symbol, value).then_some(value)
    };
    match result {
        None => {
            exec.pending = exec.storage_error;
            0
        }
        Some(_) if mode == 2 => symbol,
        Some(value) => value,
    }
}

// Only Fresh records use this marker. They have no transfer PC.
const PROGV_BOTTOM: usize = 1;

/// Read a proper two-element list without searching the heap spans.
/// The caller supplies a live Lisp value and holds off GC for both reads.
#[inline]
unsafe fn rebind_names(names: usize, nil: usize) -> Option<(usize, usize)> {
    let pair = |value: usize| {
        if value == nil || value & TAG_MASK as usize != LIST_TAG as usize {
            return None;
        }
        // As for compiled CAR and CDR, a non-NIL list word addresses
        // two aligned fields. Another thread may be updating a field.
        let p = std::ptr::with_exposed_provenance::<[AtomicUsize; 2]>(value - LIST_TAG as usize);
        let [car, cdr] = unsafe { &*p };
        Some((car.load(Ordering::Relaxed), cdr.load(Ordering::Relaxed)))
    };
    let (first, rest) = pair(names)?;
    let (second, end) = pair(rest)?;
    (end == nil).then_some((first, second))
}

#[inline(always)]
fn cached_bound(chain: &mut Chain<'_>, symbol: usize) -> Option<usize> {
    let [cached, value] = *chain.read_slot(symbol);
    (symbol != 0 && cached == symbol && value != RESERVED_TAG as usize && value != MARKER_TAG as usize)
        .then_some(value)
}

pub(super) type Action = lisp_entry!(fn(*mut Execution, usize, u32, usize, usize) -> usize);
pub(super) const NUM_ACTIONS: usize = CTRL_UNBIND_SPECIALS as usize + 1;

// Specialize the single dispatch definition at the operation known by
// the code generator. The vector PROGV cases still use exec.control,
// which the team replaces with its locking entry during parallel work.
pub(super) const ACTIONS: [Action; NUM_ACTIONS] = {
    let mut entries = [control as Action; NUM_ACTIONS];
    macro_rules! install {
        ($($op:ident),*) => { $(entries[$op as usize] = action::<$op>;)* };
    }
    install!(CTRL_CATCH, CTRL_PROTECT, CTRL_THROW, CTRL_POP, CTRL_BEGIN, CTRL_END,
             CTRL_UNWIND, CTRL_TARGET, CTRL_RETURN, CTRL_GO, CTRL_BIND, CTRL_UNBIND,
             CTRL_READ, CTRL_WRITE, CTRL_END_PROGV, CTRL_BIND_SYMBOL, CTRL_TRY_REBIND,
             CTRL_BIND_CURRENT, CTRL_BIND_SYMBOLS, CTRL_UNBIND_SPECIALS);
    entries
};

lisp_entry! {
unsafe fn action<const OP: u32>(
    exec: *mut Execution, owner: usize, _: u32, landing: usize, key: usize,
) -> usize {
    unsafe { dispatch(exec, owner, OP, landing, key) }
}
}

lisp_entry! {
pub(super) unsafe fn control(
    exec: *mut Execution,
    owner: usize,
    op: u32,
    landing: usize,
    key: usize,
) -> usize {
    unsafe { dispatch(exec, owner, op, landing, key) }
}
}

#[inline(always)]
unsafe fn dispatch(
    exec: *mut Execution,
    owner: usize,
    op: u32,
    landing: usize,
    key: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    // Access to an existing special neither installs a record nor
    // needs the transfer and PROGV scratch space in control_slow.
    if matches!(op, CTRL_READ | CTRL_WRITE) {
        let Some(value) = chain.special(landing, (op == CTRL_WRITE).then_some(key)) else {
            exec.pending = exec.type_error;
            return 0;
        };
        if value == MARKER_TAG as usize {
            exec.pending = UNBOUND_VARIABLE;
        }
        return value;
    }
    // Below the trip page the stack is exhausted: refuse new dynamic
    // records as if storage for them had run out, so the frame transfers
    // out instead of recursing further into the emergency area.
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
    if matches!(
        op,
        CTRL_BIND_CURRENT | CTRL_BIND_SYMBOLS | CTRL_TRY_REBIND | CTRL_PROGV | CTRL_PROGV_LISTS
            | CTRL_BIND | CTRL_BIND_SYMBOL | CTRL_CATCH | CTRL_PROTECT | CTRL_TARGET
    ) && super::stack_guard::exhausted()
    {
        exec.pending = exec.storage_error;
        return usize::from(matches!(op, CTRL_CATCH | CTRL_PROTECT));
    }
    match op {
        // The record vector normally has spare capacity. In this case
        // publishing a validated movable binding needs no allocation.
        CTRL_BIND_SYMBOL if chain.records.len() < chain.records.capacity()
            && landing & TAG_MASK as usize == HEAP_TAG as usize
            && unsafe { Chain::has_symbol_header(landing - HEAP_TAG as usize) } =>
        {
            let kind = chain.bind_fresh(landing, key);
            chain.records.push(Record { owner, depth: packets.depth(), landing: 0, kind });
        }
        CTRL_TRY_REBIND if key == landing
            && chain.records.capacity() - chain.records.len() >= 2
            && chain.keyword_adoption.is_some_and(|a| a.load(Ordering::Acquire) == 0) =>
        {
            // Snapshot both values before publishing either binding.
            // KEY is a live Lisp value and the probe cannot poll.
            if let Some((first, second)) = unsafe { rebind_names(key, exec.nil) }
                && let Some(a) = cached_bound(chain, first)
                && let Some(b) = cached_bound(chain, second)
            {
                let depth = packets.depth();
                // Fresh records have no transfer PC. Mark the bottom
                // binding instead of pushing a separate PROGV record.
                let kind = chain.bind_fresh(first, a);
                chain.records.push(Record { owner, depth, landing: PROGV_BOTTOM, kind });
                let kind = chain.bind_fresh(second, b);
                chain.records.push(Record { owner, depth, landing: 0, kind });
                return key;
            }
            return unsafe { control_slow(exec, owner, op, landing, key) };
        }
        CTRL_BEGIN => {
            let r = chain.records.last_mut().unwrap();
            assert!(r.owner == owner && matches!(r.kind, Kind::Protect));
            r.kind = Kind::Running {
                token: 0,
                target: 0,
            };
        }
        CTRL_END => {
            let r = chain.records.last().unwrap();
            assert_eq!(r.owner, owner);
            let Kind::Running { token, target } = r.kind else {
                unreachable!()
            };
            if token != 0 && token != DELIVER {
                packets.unwind_to(r.depth, false);
            }
            chain.records.pop();
            chain.target = target;
            exec.pending = token;
            return token;
        }
        CTRL_CATCH | CTRL_PROTECT => {
            if chain.records.try_reserve(1).is_err()
                || (op == CTRL_PROTECT && packets.reserve_packet().is_err())
            {
                exec.pending = exec.storage_error;
                return 1;
            }
            let kind = if op == CTRL_CATCH {
                Kind::Catch(key)
            } else {
                Kind::Protect
            };
            chain.records.push(Record {
                owner,
                depth: packets.depth(),
                landing,
                kind,
            });
        }
        CTRL_TARGET => {
            if let Some(token) = chain
                .tokens
                .issue(&NEXT_TOKEN)
                .filter(|_| chain.records.try_reserve(1).is_ok())
            {
                chain.records.push(Record {
                    owner,
                    depth: packets.depth(),
                    landing,
                    kind: Kind::Lexical { token, tags: key },
                });
                return token;
            }
            exec.pending = exec.storage_error;
        }
        CTRL_POP => {
            let r = chain.records.pop().unwrap();
            assert!(r.owner == owner && matches!(r.kind, Kind::Catch(_) | Kind::Lexical { .. }));
        }
        CTRL_UNBIND | CTRL_UNBIND_SPECIALS => {
            let count = if op == CTRL_UNBIND { 1 } else { landing };
            for _ in 0..count {
                if !chain.pop_fresh(owner, None) {
                    chain.unbind_pinned(owner);
                }
            }
        }
        CTRL_END_PROGV => loop {
            let record = chain.records.last().unwrap();
            assert_eq!(record.owner, owner);
            match record.kind {
                Kind::Progv => {
                    chain.records.pop();
                    break;
                }
                Kind::Fresh { pair, previous } => {
                    let bottom = record.landing == PROGV_BOTTOM;
                    chain.records.pop();
                    chain.forget_fresh(pair[0], previous);
                    if bottom {
                        break;
                    }
                }
                Kind::Binding(..) => chain.unbind_pinned(owner),
                _ => unreachable!(),
            }
        },
        CTRL_BIND_SYMBOLS => return unsafe { bind_symbols(exec, owner, landing, key) },
        CTRL_BIND_CURRENT => return unsafe { bind_current(exec, owner, landing, key) },
        CTRL_UNWIND => return chain.unwind(owner, &mut exec.pending, packets),
        _ => return unsafe { control_slow(exec, owner, op, landing, key) },
    }
    0
}

#[inline(never)]
unsafe fn bind_symbols(exec: &mut Execution, owner: usize, count: usize, ptr: usize) -> usize {
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    let depth = unsafe { &*exec.packets.cast::<Packets>() }.depth();
    assert!(count.is_multiple_of(2) && count <= PROGV_LIST_LIMIT as usize);
    // The native frame holds alternating relocated names and tagged
    // values. No poll or collection can move them during this call.
    let words = unsafe {
        std::slice::from_raw_parts(std::ptr::with_exposed_provenance::<usize>(ptr), count)
    };
    if chain.records.try_reserve(count / 2).is_err() {
        exec.pending = exec.storage_error;
        return 0;
    }
    for &[symbol, value] in words.as_chunks::<2>().0 {
        // A failure unwinds earlier bindings through their normal records.
        let Some(kind) = (unsafe { chain.bind_symbol(exec, symbol, value) }) else {
            return 0;
        };
        chain.records.push(Record { owner, depth, landing: 0, kind });
    }
    0
}

#[inline(never)]
unsafe fn bind_current(exec: &mut Execution, owner: usize, landing: usize, key: usize) -> usize {
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    if !(2..=PROGV_LIST_LIMIT as usize).contains(&landing)
        || chain.keyword_adoption.is_none_or(|a| a.load(Ordering::Acquire) != 0)
    {
        return exec.nil;
    }
    // SAFETY: the x86-64 template has pushed LANDING live Lisp
    // words in source order. No safepoint occurs in this helper.
    let names = unsafe {
        std::slice::from_raw_parts(std::ptr::with_exposed_provenance::<usize>(key), landing)
    };
    if chain.records.try_reserve(landing).is_err() {
        return exec.nil;
    }
    let start = chain.records.len();
    let depth = packets.depth();
    for &name in names {
        if name & TAG_MASK as usize != HEAP_TAG as usize
            || !unsafe { Chain::has_symbol_header(name - HEAP_TAG as usize) }
        {
            break;
        }
        let current = chain.fresh_cell(name).copied().unwrap_or_else(|| {
            let address = name - HEAP_TAG as usize + SYMBOL_VALUE_OFFSET as usize;
            let cell = std::ptr::with_exposed_provenance::<AtomicUsize>(address);
            unsafe { &*cell }.load(Ordering::Acquire)
        });
        if current == MARKER_TAG as usize {
            break;
        }
        let kind = chain.bind_fresh(name, current);
        chain.records.push(Record { owner, depth, landing: 0, kind });
    }
    // No Lisp code can run during the probe. Roll back a partial run
    // before retrying the original LET* with its unbound handlers.
    if chain.records.len() != start + landing {
        while chain.records.len() > start {
            assert!(chain.pop_fresh(owner, None));
        }
        return exec.nil;
    }
    names[0]
}

// Keep the PROGV scratch space and transfer machinery off the stack
// of the frequent single-binding operations.
#[inline(never)]
unsafe fn control_slow(exec: &mut Execution, owner: usize, op: u32, landing: usize, key: usize) -> usize {
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    match op {
        CTRL_TRY_REBIND | CTRL_PROGV_LISTS if key & TAG_MASK as usize == LIST_TAG as usize => {
            let current = op == CTRL_TRY_REBIND;
            if current
                && (key == exec.nil || key != landing
                    || chain.keyword_adoption.is_none_or(|a| a.load(Ordering::Acquire) != 0))
            {
                return exec.nil;
            }
            // Snapshot short lists before changing any binding. As for
            // APPLY, fixed nursery bounds cover every thread-local grant.
            let conses = unsafe { super::team::cons_view(exec) };
            let mut pairs = [std::mem::MaybeUninit::uninit(); PROGV_LIST_LIMIT as usize];
            let (mut names, mut values) = (key, landing);
            let mut count = 0;
            while names != exec.nil {
                let Some((symbol, next)) = conses.fields(names).filter(|_| count < pairs.len())
                else {
                    if current {
                        return exec.nil;
                    }
                    exec.pending = exec.type_error;
                    return 0;
                };
                names = next;
                let value = if current {
                    // A bound, non-image symbol cannot be NIL, T, or a
                    // keyword before keyword adoption. Snapshot every
                    // value before binding even the first name.
                    let [cached, local] = *chain.read_slot(symbol);
                    let value = if cached == symbol && symbol != 0 {
                        // A nonempty matching cache key certifies a live
                        // movable symbol, even if the binding is global.
                        if local == RESERVED_TAG as usize {
                            unsafe { Chain::global_value(symbol) }
                        } else {
                            local
                        }
                    } else {
                        if chain.index(symbol).is_some() {
                            return exec.nil;
                        }
                        let Some(value) = (unsafe { chain.read_value(symbol) }) else {
                            return exec.nil;
                        };
                        value
                    };
                    if value == MARKER_TAG as usize {
                        return exec.nil;
                    }
                    value
                } else if values == exec.nil {
                    MARKER_TAG as usize
                } else if let Some((value, next)) = conses.fields(values) {
                    values = next;
                    value
                } else {
                    exec.pending = exec.type_error;
                    return 0;
                };
                pairs[count].write((symbol, value));
                count += 1;
            }
            if chain.records.try_reserve(1 + count).is_err() {
                exec.pending = exec.storage_error;
                return 0;
            }
            let depth = packets.depth();
            chain.records.push(Record { owner, depth, landing: 0, kind: Kind::Progv });
            for pair in &pairs[..count] {
                // The snapshot advances count only after writing this pair.
                let (symbol, value) = unsafe { pair.assume_init() };
                let kind = if current {
                    chain.bind_fresh(symbol, value)
                } else if let Some(kind) = unsafe { chain.bind_symbol(exec, symbol, value) } {
                    kind
                } else {
                    return 0;
                };
                chain.records.push(Record { owner, depth, landing: 0, kind });
            }
            if current {
                return key;
            }
        }
        CTRL_TRY_REBIND => return exec.nil,
        CTRL_PROGV | CTRL_PROGV_LISTS => {
            // Long lists and other targets use a vector under the heap lock.
            let heap = unsafe { &*exec.heap.cast::<super::ConsSpace>() };
            let Some(mut packet) = heap.objects.vector_elements(key) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let len = packet.len();
            if len % 2 == 0 {
                exec.pending = exec.type_error;
                return 0;
            }
            if chain.records.try_reserve(1 + len / 2).is_err() {
                exec.pending = exec.storage_error;
                return 0;
            }
            let supplied = packet.next().unwrap();
            let mut i = 0;
            loop {
                let kind = if i == 0 {
                    Kind::Progv
                } else {
                    let Some(symbol) = packet.next() else {
                        break;
                    };
                    let value = packet.next().unwrap();
                    // I is the odd slot number, SUPPLIED is already tagged.
                    let value = if i < supplied {
                        value
                    } else {
                        MARKER_TAG as usize
                    };
                    if let Some(index) = chain.index(symbol) {
                        let Ok(undo) = chain.bind_pinned(index as u32, value) else {
                            exec.pending = exec.storage_error;
                            return 0;
                        };
                        Kind::Binding(index as u32, undo)
                    } else if heap.objects.symbol_value(symbol).is_some() {
                        // try_reserve above guarantees the push below succeeds.
                        chain.bind_fresh(symbol, value)
                    } else {
                        exec.pending = exec.type_error;
                        return 0;
                    }
                };
                chain.records.push(Record {
                    owner,
                    depth: packets.depth(),
                    landing: 0,
                    kind,
                });
                i = if i == 0 { 1 } else { i + 2 };
            }
        }
        CTRL_BIND | CTRL_BIND_SYMBOL => {
            // Reserve before publishing either kind of binding.
            if chain.records.try_reserve(1).is_err() {
                exec.pending = exec.storage_error;
                return 0;
            }
            let kind = if op == CTRL_BIND_SYMBOL {
                let Some(kind) = (unsafe { chain.bind_symbol(exec, landing, key) }) else {
                    return 0;
                };
                kind
            } else if landing < chain.globals.len() {
                let Ok(undo) = chain.bind_pinned(landing as u32, key) else {
                    exec.pending = exec.storage_error;
                    return 0;
                };
                Kind::Binding(landing as u32, undo)
            } else {
                exec.pending = exec.type_error;
                return 0;
            };
            chain.records.push(Record {
                owner,
                depth: packets.depth(),
                landing: 0,
                kind,
            });
        }
        CTRL_RETURN | CTRL_GO => {
            let low = chain.selectable();
            if let Some(target) = chain.records[low..].iter().rposition(|r| {
                matches!(r.kind,Kind::Lexical{token,tags} if token == key &&
                    (if op == CTRL_GO {landing < tags} else {tags == 0}))
            }).map(|i| i + low) {
                chain.target = target;
                exec.pending = if op == CTRL_GO {
                    GO_BASE + landing
                } else {
                    DELIVER
                };
            } else {
                exec.pending = CONTROL_ERROR;
            }
        }
        CTRL_THROW => {
            // Selection must precede cleanup. Indexes below the top remain
            // stable through nested calls and vector reallocations.
            let low = chain.selectable();
            if let Some(target) = chain.records[low..]
                .iter()
                .rposition(|r| matches!(r.kind,Kind::Catch(tag) if unsafe { eql(tag,key) }))
                .map(|i| i + low)
            {
                chain.target = target;
                exec.pending = DELIVER;
            } else {
                exec.pending = CONTROL_ERROR;
            }
        }
        _ => unreachable!(),
    }
    0
}

#[test]
fn keyword_adoption_is_shared_across_native_entries() {
    let adoption = AtomicUsize::new(0);
    let parent = Chain::new(&adoption, &[], &[], &[], &[]);
    parent
        .child()
        .keyword_adoption
        .unwrap()
        .store(1, Ordering::Release);
    assert_eq!(parent.keyword_adoption.unwrap().load(Ordering::Acquire), 1);
    let next = Chain::new(&adoption, &[], &[], &[], &[]);
    assert_eq!(next.keyword_adoption.unwrap().load(Ordering::Acquire), 1);
}

#[test]
fn global_read_slots_follow_the_active_bindings() {
    let globals = [const { AtomicUsize::new(10) }; GLOBAL_READ_SLOTS as usize + 1];
    let adoption = AtomicUsize::new(0);
    let mut chain = Chain::new(&adoption, &globals, &[], &[], &[]);
    assert_eq!(chain.global_reads[0].key, 0);
    assert_eq!(chain.special(0, None), Some(10));
    assert_eq!(chain.global_reads[0].key, 1);
    assert_eq!(chain.special(0, Some(20)), Some(20));
    assert!(std::ptr::eq(chain.global_reads[0].address, &chain.globals[0]));
    let outer = chain.bind_pinned(0, 30).unwrap();
    let inner = chain.bind_pinned(0, 40).unwrap();
    assert_eq!(chain.special(0, None), Some(40));
    chain.bindings.restore(inner);
    assert_eq!(chain.special(0, None), Some(30));
    assert_eq!(chain.global_reads[0].key, 0);

    let mut other = Local::default();
    chain.swap_local(&mut other);
    assert_eq!(chain.special(0, None), Some(20));
    chain.swap_local(&mut other);
    assert_eq!(chain.global_reads[0].key, 0);
    assert_eq!(chain.special(0, None), Some(30));
    chain.bindings.restore(outer);
    assert_eq!(chain.special(0, None), Some(20));
    let collision = GLOBAL_READ_SLOTS as usize;
    assert_eq!(chain.special(collision, None), Some(10));
    assert_eq!(chain.global_reads[0].key, collision + 1);
    chain.local_roots().for_each(|_| {});
    assert_eq!(chain.global_reads[0].key, 0);
}

#[test]
fn pinned_bindings_trace_only_live_and_shadowed_values() {
    let mut chain = Chain::default();
    for (index, value) in [(1, 10), (32, 20), (64, 30), (65, 40), (1, 50)] {
        let undo = chain.bind_pinned(index, value).unwrap();
        chain.records.push(Record {
            owner: 1,
            depth: 0,
            landing: 0,
            kind: Kind::Binding(index, undo),
        });
    }
    let mut roots = Vec::new();
    for word in chain.local_roots() {
        roots.push(*word);
        *word += 100;
    }
    roots.sort_unstable();
    assert_eq!(roots, [10, 20, 30, 40, 50]);
    while let Some(record) = chain.records.pop() {
        let Kind::Binding(_, undo) = record.kind else {
            unreachable!()
        };
        chain.bindings.restore(undo);
        if !chain.records.is_empty() {
            assert_eq!(chain.bindings.lookup(1).copied(), Some(110));
        }
    }
    assert!(chain.bindings.empty());
}

#[test]
fn debug_bindings_preserve_shadowed_values_and_unwind_order() {
    // 1 and 9 share a direct slot, so both shadow mechanisms are used.
    let symbols: Vec<_> = (0..10)
        .map(|_| super::Symbol {
            header: crate::verify::header(SYMBOL_LAYOUT, 2).unwrap(),
            linkage: AtomicUsize::new(0),
        })
        .collect();
    let mut chain = Chain {
        symbols: &symbols,
        ..Chain::default()
    };
    for (owner, index, value) in [
        (100, 1, 10),
        (100, 9, 20),
        (200, 1, 30),
        (200, 9, MARKER_TAG as usize),
        (300, 1, 50), // interrupt frame, excluded
    ] {
        let undo = chain.bind_pinned(index, value).unwrap();
        chain.records.push(Record {
            owner,
            depth: 0,
            landing: 0,
            kind: Kind::Binding(index, undo),
        });
    }
    let mut words = Vec::new();
    chain.debug_bindings(&[(200, 0), (100, 1)].into(), 42, &mut words);
    let rows: Vec<_> = words
        .chunks_exact(4)
        .map(|row| {
            (
                row[0],
                pinned_index(&symbols, row[1]).unwrap(),
                row[2],
                row[3],
            )
        })
        .collect();
    assert_eq!(
        rows,
        [(0, 9, 0, 42), (0, 1, 2, 30), (2, 9, 2, 20), (2, 1, 2, 10)]
    );
    assert_eq!(chain.bindings.lookup(1).copied(), Some(50));
    chain.unbind_pinned(300);
    chain.unbind_pinned(200);
    chain.unbind_pinned(200);
    assert_eq!(chain.bindings.lookup(1).copied(), Some(10));
    assert_eq!(chain.bindings.lookup(9).copied(), Some(20));
    chain.unbind_pinned(100);
    chain.unbind_pinned(100);
    assert!(chain.bindings.empty());
}

#[test]
fn child_chain_outlives_its_spawner_and_shares_only_session_roots() {
    let adoption = AtomicUsize::new(0);
    let globals = [AtomicUsize::new(10)];
    let plists = [AtomicUsize::new(20)];
    let mut child = {
        let mut parent = Chain::new(&adoption, &globals, &[], &plists, &[]);
        parent.bind_pinned(0, 30).unwrap();
        parent.child()
    };
    assert_eq!(child.special(0, None), Some(10));
    assert_eq!(child.special(0, Some(40)), Some(40));
    assert_eq!(globals[0].load(Ordering::Acquire), 40);
    let roots = child.shared_roots().map(|v| v.load(Ordering::Relaxed));
    assert_eq!(roots.collect::<Vec<_>>(), [20, 40]);
}
