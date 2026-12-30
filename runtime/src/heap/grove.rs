// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One epoch spans one or more nursery intervals. Only the mutator ever
//! dereferences heap addresses. The marker receives an owned graph of words.
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use super::{
    Collection, ConsSpace, PER_CARD, Pair,
    objects::{AddressMap, AddressSet, Object, WORDS_PER_CARD},
    word,
};
use crate::time::Instant;
use std::{sync::atomic::Ordering, thread::JoinHandle};

const REGION: usize = 1 << 20;

#[derive(Default)]
pub(super) struct Arena {
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    page: Option<std::sync::Arc<super::storage::Mapping>>,
    active: Option<usize>,
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    used: usize,
}

impl Arena {
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    pub(super) fn copy(&mut self, obj: &Object) -> Option<Object> {
        use crate::abi::{FIRST_INSTANCE_LAYOUT, SIMPLE_VECTOR_LAYOUT};
        let Object::Slots(words) = obj else {
            return None;
        };
        let layout = obj.header()? as u32;
        let bytes = obj.bytes();
        if (layout != SIMPLE_VECTOR_LAYOUT && layout < FIRST_INSTANCE_LAYOUT) || bytes > REGION / 2
        {
            return None;
        }
        if self.page.is_none() || self.used + bytes > REGION {
            self.page = Some(super::storage::Mapping::region(REGION)?);
            self.used = 0;
        }
        // SAFETY: Block has no invalid patterns. The cursor only advances,
        // in whole blocks, and a sealed page is never opened for reuse.
        let mut dst = unsafe {
            self.page
                .as_ref()?
                .range::<super::objects::Block>(self.used, words.len())
                .ok()?
        };
        self.used += bytes;
        self.active = dst.region_base();
        dst.copy_from_slice(words);
        Some(Object::Slots(dst))
    }

    #[cfg(not(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64"))))]
    pub(super) fn copy(&mut self, _: &Object) -> Option<Object> {
        None
    }
}

fn region(obj: &Object) -> Option<usize> {
    if let Object::Slots(words) = obj {
        words.region_base()
    } else {
        None
    }
}

// Source addresses are lookup keys, never pointers to dereference. They
// remain valid across sweep's ordinal changes. Dead owners simply miss.
// Pair keys denote the exact cons; slot keys use header-relative cards.
#[derive(Default)]
struct Sources {
    members: Vec<usize>,
    cards: Vec<(usize, usize)>,
}

#[derive(Default)]
pub(super) struct Incoming {
    targets: AddressMap<usize>,
    regions: AddressMap<Sources>,
    remaining: usize,
    disabled: bool,
}

impl Incoming {
    fn build(h: &ConsSpace) -> Option<Self> {
        let active = h.grove.as_ref()?.arena.active;
        let mut index = Self {
            remaining: (32 << 20) / size_of::<(usize, usize)>(),
            ..Self::default()
        };
        // Only sealed regions are candidates. They cannot gain new
        // members before the next epoch, even during intervening minors.
        for obj in &h.objects.old.owners {
            let Some(base) = region(obj) else { continue };
            if Some(base) == active {
                continue;
            }
            let key = obj.tagged();
            index.targets.try_reserve(1).ok()?;
            index.targets.insert(key, base);
            index.regions.try_reserve(1).ok()?;
            let sources = index.regions.entry(base).or_default();
            sources.members.try_reserve(1).ok()?;
            sources.members.push(key);
        }
        Some(index)
    }

    pub(super) fn record(&mut self, owner: usize, card: usize, target: usize) {
        use crate::abi::{HEAP_TAG, INSTANCE_TAG, TAG_MASK};
        if self.disabled || !matches!((target & TAG_MASK as usize) as u32, HEAP_TAG | INSTANCE_TAG)
        {
            return;
        }
        let Some(base) = self.targets.get(&target) else {
            return;
        };
        let cards = &mut self.regions.get_mut(base).unwrap().cards;
        if cards.last() == Some(&(owner, card)) {
            return;
        }
        if self.remaining == 0 || cards.try_reserve(1).is_err() {
            // Losing one incoming edge invalidates evacuation. Marking and
            // sweeping can still complete without moving an old region.
            self.disabled = true;
            return;
        }
        self.remaining -= 1;
        cards.push((owner, card));
    }
}

pub(super) struct Marks {
    pub(super) objects: AddressSet,
    pub(super) marked: Vec<bool>,
}
impl Marks {
    pub(super) fn new(count: usize) -> Self {
        Self {
            objects: AddressSet::default(),
            marked: vec![false; count],
        }
    }
}

// The heap has one writer at a time. Native stores use this same cursor
// across thread/fiber switches. Zero disarms it, the limit means the
// epoch must be abandoned. The worker never reads this allocation.
pub(super) struct Deletions(Box<[usize]>);

impl Default for Deletions {
    fn default() -> Self {
        Self(Box::new([0]))
    }
}

impl Deletions {
    fn prepare(&mut self) {
        if self.0.len() == 1 {
            self.0 = vec![0; crate::abi::SATB_LIMIT as usize].into_boxed_slice();
        }
    }

    fn arm(&mut self) {
        self.prepare();
        self.0[0] = 1;
    }

    pub(super) fn record(&mut self, old: usize) {
        let next = self.0[0];
        if next != 0 && next < self.0.len() && old & 1 != 0 {
            self.0[next] = old;
            self.0[0] = next + 1;
        }
    }

    fn overflowed(&self) -> bool {
        self.0[0] >= self.0.len()
    }

    fn stop(&mut self) -> Option<&[usize]> {
        let end = std::mem::replace(&mut self.0[0], 0);
        if end == 0 || end >= self.0.len() {
            return None;
        }
        Some(&self.0[1..end])
    }
}

// A slice can end in the middle of a single very large vector. Only
// integer cursors survive the handoff. No heap reference crosses a poll.
const SLICE_WORDS: usize = 256 * 1024;
struct Capture {
    graph: Snapshot,
    count: usize,
    limit: usize,
    offset: usize,
    slices: usize,
    elapsed: std::time::Duration,
}

struct Node {
    key: usize,
    end: usize,
}
struct Snapshot {
    conses: usize,
    nodes: Vec<Node>,
    // Roots and nursery references precede the first node's adjacency list.
    seeds: usize,
    edges: Vec<usize>,
}

fn fields(obj: &Object, card: Option<usize>) -> impl Iterator<Item = usize> + '_ {
    let mut bounds = obj.bounds();
    if let Some(c) = card {
        bounds.start = bounds.start.max(c * WORDS_PER_CARD);
        bounds.end = bounds.end.min((c + 1) * WORDS_PER_CARD);
    }
    let words: &[_] = match obj {
        Object::Slots(w) => w,
        _ => &[],
    };
    bounds.map(move |i| words[i / 2].0[i % 2])
}

fn fix_slots(obj: &mut Object, card: Option<usize>, fix: impl Fn(&mut usize)) {
    let mut bounds = obj.bounds();
    if let Some(c) = card {
        bounds.start = bounds.start.max(c * WORDS_PER_CARD);
        bounds.end = bounds.end.min((c + 1) * WORDS_PER_CARD);
    }
    if let Object::Slots(words) = obj {
        for i in bounds {
            fix(&mut words[i / 2].0[i % 2]);
        }
    }
}

impl Capture {
    fn begin(h: &ConsSpace, roots: &[usize]) -> Option<Self> {
        let conses = h.occupied.len();
        // Bound extra memory before allocating graph or worker tables.
        // Charge node, DFS stack, two hash tables and occupancy together.
        let count = conses.checked_add(h.objects.old.owners.len())?;
        let edge_limit =
            (256usize << 20).checked_sub(count.checked_mul(128)?)? / (2 * size_of::<usize>());
        let mut nodes = Vec::new();
        nodes.try_reserve_exact(count).ok()?;
        let mut edges = Vec::new();
        let mut append = |v: usize| -> Option<()> {
            if v & 1 != 0 {
                if edges.len() >= edge_limit {
                    return None;
                }
                edges.try_reserve(1).ok()?;
                edges.push(v);
            }
            Some(())
        };
        for &v in roots {
            append(v)?;
        }
        for pair in &h.young[..h.next] {
            let (a, d) = pair.words();
            append(a)?;
            append(d)?;
        }
        for obj in &h.objects.survivors.owners {
            for v in references(fields(obj, None)) {
                append(v)?;
            }
        }
        let seeds = edges.len();
        Some(Self {
            graph: Snapshot {
                conses,
                nodes,
                seeds,
                edges,
            },
            count,
            limit: edge_limit,
            offset: 0,
            slices: 0,
            elapsed: std::time::Duration::ZERO,
        })
    }

    fn step(
        &mut self,
        h: &ConsSpace,
        mut incoming: Option<&mut Incoming>,
        mut budget: usize,
    ) -> Option<bool> {
        let Snapshot {
            conses,
            nodes,
            edges,
            ..
        } = &mut self.graph;
        let edge_limit = self.limit;
        let conses = *conses;
        self.slices += 1;
        while nodes.len() < conses && budget >= 2 {
            let i = nodes.len();
            budget -= 2;
            let key = if h.occupied[i] {
                let pair = h.old_pair(i);
                if edges.len() + 2 > edge_limit {
                    return None;
                }
                edges.try_reserve(2).ok()?;
                let (a, d) = pair.words();
                edges.extend([a, d].into_iter().filter(|v| v & 1 != 0));
                if let Some(index) = incoming.as_deref_mut() {
                    index.record(word(pair), 0, a);
                    index.record(word(pair), 0, d);
                }
                word(pair)
            } else {
                0
            };
            nodes.push(Node {
                key,
                end: edges.len(),
            });
        }
        if nodes.len() < conses {
            return Some(false);
        }
        // The first count owners remain append-only until final remark.
        while nodes.len() < self.count && budget > 0 {
            let obj = &h.objects.old.owners[nodes.len() - conses];
            budget -= 1;
            let key = obj.tagged();
            let mut previous = 0;
            let mut previous_card = usize::MAX;
            let Object::Slots(words) = obj else {
                nodes.push(Node {
                    key,
                    end: edges.len(),
                });
                continue;
            };
            // A run of identical edges may cross several card boundaries.
            // Queue it once for marking, but remember every source card.
            let bounds = obj.bounds();
            let start = bounds.start + self.offset;
            let end = bounds.end.min(start.saturating_add(budget));
            budget -= end - start;
            for i in start..end {
                let v = words[i / 2].0[i % 2];
                if v & 1 == 0 {
                    continue;
                }
                let card = i / WORDS_PER_CARD;
                if (v != previous || card != previous_card)
                    && let Some(index) = incoming.as_deref_mut()
                {
                    index.record(key, card, v);
                }
                previous_card = card;
                if v == previous {
                    continue;
                }
                previous = v;
                if edges.len() >= edge_limit {
                    return None;
                }
                edges.try_reserve(1).ok()?;
                edges.push(v);
            }
            if end < bounds.end {
                self.offset = end - bounds.start;
                return Some(false);
            }
            self.offset = 0;
            nodes.push(Node {
                key,
                end: edges.len(),
            });
        }
        Some(nodes.len() == self.count)
    }

    fn publish(mut self, deletions: &[usize]) -> Option<Snapshot> {
        if self.graph.edges.len().checked_add(deletions.len())? > self.limit {
            return None;
        }
        self.graph.edges.try_reserve(deletions.len()).ok()?;
        self.graph.edges.extend_from_slice(deletions);
        Some(self.graph)
    }
}

impl Snapshot {
    #[cfg(all(test, target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    fn capture(h: &ConsSpace, roots: &[usize], incoming: Option<&mut Incoming>) -> Option<Self> {
        let mut c = Capture::begin(h, roots)?;
        assert!(c.step(h, incoming, usize::MAX)?);
        c.publish(&[])
    }

    fn mark(self) -> Option<(Marks, u128)> {
        let start = Instant::now();
        let mut unseen = AddressMap::default();
        unseen.try_reserve(self.nodes.len()).ok()?;
        for (i, node) in self.nodes.iter().enumerate() {
            if node.key != 0 {
                unseen.insert(node.key, i);
            }
        }
        let mut stack = Vec::new();
        stack.try_reserve_exact(self.nodes.len()).ok()?;
        let mut marks = Marks::new(0);
        marks.marked.try_reserve_exact(self.conses).ok()?;
        marks.marked.resize(self.conses, false);
        marks
            .objects
            .try_reserve(self.nodes.len() - self.conses)
            .ok()?;
        // Values displaced before the cursor reached them are additional
        // roots. Keep the original per-node offsets unchanged.
        let end = self.nodes.last().map_or(self.seeds, |node| node.end);
        let mut extra = Some(end..self.edges.len());
        let mut range = 0..self.seeds;
        loop {
            for key in &self.edges[range] {
                if let Some(i) = unseen.remove(key) {
                    if i < self.conses {
                        marks.marked[i] = true;
                    } else {
                        marks.objects.insert(*key);
                    }
                    stack.push(i);
                }
            }
            if let Some(deleted) = extra.take() {
                range = deleted;
                continue;
            }
            let Some(i) = stack.pop() else {
                return Some((marks, start.elapsed().as_micros()));
            };
            let begin = if i == 0 {
                self.seeds
            } else {
                self.nodes[i - 1].end
            };
            range = begin..self.nodes[i].end;
        }
    }
}

#[derive(Default)]
pub(super) struct Collector {
    // Old owner indices are append-only between sweeps. Conses can reuse
    // free slots, so record their actual keys at promotion instead.
    pub(super) object_cards: std::collections::HashSet<(usize, usize)>,
    pub(super) cons_cards: AddressSet,
    pub(super) promotions: Vec<usize>,
    first_new: usize,
    intervals: usize,
    lead: usize,
    started: Option<(Instant, usize)>,
    pub(super) arena: Arena,
    pub(super) incoming: Option<Incoming>,
    capture: Option<Capture>,
    failed: bool,
    worker: Option<JoinHandle<Option<(Marks, u128)>>>,
    verify: bool,
    trace: bool,
}

impl Collector {
    pub(super) fn configured() -> Option<Self> {
        if !cfg!(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64"))) {
            return None;
        }
        let verify = match std::env::var("EGCL_GC").as_deref() {
            Ok("grove" | "g1") => false,
            Ok("grove-verify" | "g1-verify") => true,
            Ok("timber") => return None,
            _ => return None,
        };
        Some(Self::new(
            verify,
            std::env::var_os("EGCL_GC_TRACE").is_some(),
        ))
    }

    fn new(verify: bool, trace: bool) -> Self {
        let mut gc = Self::default();
        gc.verify = verify;
        gc.trace = trace;
        gc
    }
}

impl Drop for Collector {
    fn drop(&mut self) {
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

// Within one scan each run of aliases has a single destination. Keeping
// one copy on the worklist is sufficient even if the object is cyclic.
// All four managed pointer tags are odd. The oracle still visits all words.
// Reset previous at each owner boundary. An equal edge from another
// owner can be the only live path to its target in the snapshot.
pub(super) fn references(words: impl Iterator<Item = usize>) -> impl Iterator<Item = usize> {
    let mut previous = 0;
    words.filter(move |&v| {
        if v & 1 == 0 || v == previous {
            return false;
        }
        previous = v;
        true
    })
}

impl ConsSpace {
    // A card is a small address range. Native stores dirty physical cards,
    // helpers dirty logical ones. Keep both sets for the following minor.
    fn remark(&mut self, roots: &[usize], marks: &mut Marks) {
        let mut work = roots.to_vec();
        let gc = self.grove.as_mut().unwrap();
        marks.marked.resize(self.occupied.len(), false);
        work.append(&mut gc.promotions);
        work.extend(
            self.objects.old.owners[gc.first_new..]
                .iter()
                .map(Object::tagged),
        );
        for (i, c) in gc.object_cards.drain() {
            let obj = &self.objects.old.owners[i];
            if marks.objects.contains(&obj.tagged()) {
                work.extend(references(fields(obj, Some(c))));
            }
        }
        let remembered = std::mem::take(&mut gc.cons_cards);
        let mut physical = Vec::new();
        self.objects.slot_cards.drain(&mut physical);
        for (i, c) in physical {
            self.objects
                .dirty
                .insert((self.objects.old.owners[i].tagged(), c));
        }
        for &(v, c) in &self.objects.dirty {
            if marks.objects.contains(&v) {
                let obj = &self.objects.old.owners[self.objects.old.index[&v]];
                work.extend(references(fields(obj, Some(c))));
            }
        }
        for (i, &live) in marks.marked.iter().enumerate() {
            if self.occupied[i]
                && (remembered.contains(&(i / PER_CARD))
                    || self.cards[i / PER_CARD].load(Ordering::Relaxed) != 0)
            {
                let pair = self.old_pair(i);
                let key = word(pair);
                let (a, d) = pair.words();
                // Sweep clears cons cards before the closing minor.
                if let Some(index) = self.grove.as_mut().unwrap().incoming.as_mut() {
                    index.record(key, 0, a);
                    index.record(key, 0, d);
                }
                if live {
                    work.extend([a, d]);
                }
            }
        }
        self.trace_work::<true, false>(work, marks, |_, _| {});
    }

    pub(crate) fn satb_buffer(&mut self) -> *mut usize {
        if self.grove.is_some() {
            self.objects.satb.prepare();
        }
        self.objects.satb.0.as_mut_ptr()
    }

    /// Parallel mutators share no deletion log. Drop concurrent marking
    /// for the rest of the process; collections stay exact and paused.
    pub(crate) fn abandon_concurrent_marking(&mut self) {
        if self.grove.take().is_some() {
            self.objects.satb.stop();
            self.objects.marking = false;
        }
    }

    pub(crate) fn capture_pending(&self) -> bool {
        self.grove.as_ref().is_some_and(|gc| gc.capture.is_some())
    }

    // This runs only on the heap owner. The worker receives immutable
    // words once deletions have been appended and the barrier disarmed.
    pub(crate) fn capture_step(&mut self) {
        let start = Instant::now();
        let gc = self.grove.as_mut().unwrap();
        let mut capture = gc.capture.take().unwrap();
        let mut incoming = gc.incoming.take();
        let complete = if self.objects.satb.overflowed() {
            None
        } else {
            capture.step(self, incoming.as_mut(), SLICE_WORDS)
        };
        let gc = self.grove.as_mut().unwrap();
        gc.incoming = incoming;
        capture.elapsed += start.elapsed();
        if complete == Some(false) {
            gc.capture = Some(capture);
            return;
        }
        let deleted = self.objects.satb.stop();
        let job = deleted.and_then(|log| {
            complete?;
            let slices = capture.slices;
            let elapsed = capture.elapsed;
            let snapshot = capture.publish(log)?;
            if gc.trace {
                eprintln!(
                    "grove snapshot_us={} slices={slices} deletions={} graph_bytes={} nodes={}",
                    elapsed.as_micros(),
                    log.len(),
                    snapshot.nodes.capacity() * size_of::<Node>()
                        + snapshot.edges.capacity() * size_of::<usize>(),
                    snapshot.nodes.len()
                );
            }
            std::thread::Builder::new()
                .name("egcl-grove-mark".into())
                .spawn(move || snapshot.mark())
                .ok()
        });
        if let Some(worker) = job {
            gc.started = Some((Instant::now(), self.objects.promoted));
            gc.worker = Some(worker);
        } else {
            gc.failed = true;
        }
    }

    pub(crate) fn capture_poll(&mut self) {
        let trace = self.grove.as_ref().unwrap().trace;
        let start = Instant::now();
        self.capture_step();
        if trace {
            eprintln!("gc pause_us={} satb_slice=1", start.elapsed().as_micros());
        }
    }

    pub(super) fn finish_mark(&mut self, roots: &[usize], forced: bool) -> Option<usize> {
        let gc = self.grove.as_mut()?;
        if gc.capture.is_some() || gc.failed {
            if !forced && !gc.failed && !self.objects.satb.overflowed() && gc.intervals < 4 {
                gc.intervals += 1;
                return None;
            }
            // Never reclaim from a partial graph. A forced collection
            // will perform its own exact trace and preflight.
            self.objects.satb.stop();
            self.objects.marking = false;
            gc.capture = None;
            gc.failed = false;
            gc.incoming = None;
            gc.promotions.clear();
            gc.object_cards.clear();
            gc.cons_cards.clear();
            if gc.trace {
                eprintln!("grove snapshot_cancelled=1");
            }
            if !forced {
                self.sweep(roots);
            }
            return None;
        }
        // Capture now consumes part of the worker's previous head start.
        // If the first nursery fills before it finishes, overlap one
        // more minor with marking. Keep the extra promotion debt bounded
        // by the small nursery even on large heaps. Forced collections
        // and cons pressure always win.
        if !forced
            && self.objects.compiler_heap()
            && gc.intervals < 4
            && (self.objects.promoted < self.objects.promotion_budget()
                || (gc.intervals == 0
                    && self.objects.promoted
                        < self.objects.promotion_budget() + super::objects::SMALL_NURSERY))
            && !gc.worker.as_ref()?.is_finished()
        {
            gc.intervals += 1;
            return None;
        }
        let worker = gc.worker.take()?;
        let (verify, trace) = (gc.verify, gc.trace);
        self.objects.marking = false;
        let start = Instant::now();
        let result = worker.join().ok().flatten();
        let wait = start.elapsed();
        let Some((mut marks, elapsed)) = result.filter(|_| !forced) else {
            gc.incoming = None;
            gc.promotions.clear();
            gc.object_cards.clear();
            gc.cons_cards.clear();
            if !forced {
                self.sweep(roots);
            }
            return None;
        };
        // Predict promotion bytes during the next trace using observed
        // bytes per microsecond, leaving up to half the budget as reserve.
        if let Some((then, debt)) = gc.started.take() {
            let bytes = self.objects.promoted.saturating_sub(debt)
                + self.objects.allocated
                + self.next * super::STRIDE;
            let lead = (bytes as u128 * elapsed / then.elapsed().as_micros().max(1)) as usize;
            gc.lead = lead.min(self.objects.promotion_budget() / 2);
        }
        self.remark(roots, &mut marks);
        let remark = start.elapsed();
        if verify {
            let mut exact = Marks::new(self.occupied.len());
            self.trace(roots, &mut exact);
            // Extra marks are floating garbage. Missing even one is unsafe.
            assert!(
                exact
                    .marked
                    .iter()
                    .zip(&marks.marked)
                    .all(|(&a, &b)| !a || b)
            );
            assert!(
                exact
                    .objects
                    .iter()
                    .all(|v| !self.objects.old.index.contains_key(v) || marks.objects.contains(v))
            );
        }
        let sweep = start.elapsed();
        let reindex = self.reclaim(marks, trace);
        let rank = start.elapsed();
        let incoming = self.grove.as_ref()?.incoming.as_ref();
        let mut live = AddressMap::<usize>::default();
        for obj in &self.objects.old.owners {
            if let Some(base) = region(obj)
                && incoming.is_some_and(|idx| !idx.disabled && idx.regions.contains_key(&base))
            {
                *live.entry(base).or_default() += obj.bytes();
            }
        }
        let sealed = live.len();
        let selected = live
            .into_iter()
            .filter(|&(_, bytes)| bytes < REGION / 2)
            .min_by_key(|&(base, bytes)| (bytes, base))
            .map(|(base, _)| base);
        if trace {
            let total = start.elapsed();
            eprintln!(
                "grove mark_us={elapsed} wait_us={} remark_sweep_us={} remark_us={} verify_us={} sweep_us={} reindex_us={reindex} rank_us={} sealed={sealed}",
                wait.as_micros(),
                (total - wait).as_micros(),
                (remark - wait).as_micros(),
                (sweep - remark).as_micros(),
                (rank - sweep).as_micros().saturating_sub(reindex),
                (total - rank).as_micros()
            );
        }
        selected
    }

    fn evacuate_region(
        &mut self,
        roots: &mut [usize],
        base: usize,
        stats: &mut Collection,
    ) -> Option<usize> {
        let gc = self.grove.as_mut()?;
        let verify = gc.verify;
        let trace = gc.trace;
        let arena = &mut gc.arena;
        let index = gc.incoming.as_mut()?;
        if index.disabled || arena.active == Some(base) {
            return None;
        }
        // Stage all destinations before changing a single pointer. Keep the
        // source descriptors alive until all hashes and indexes are rebuilt.
        let owners = &mut self.objects.old.owners;
        let mut copies = Vec::new();
        let mut forwarding = AddressMap::default();
        let Sources { members, mut cards } = index.regions.remove(&base)?;
        for key in members {
            let Some(&i) = self.objects.old.index.get(&key) else {
                continue;
            };
            let obj = &owners[i];
            // Dead members may already be absent after sweeping.
            if region(obj) != Some(base) {
                continue;
            }
            copies.try_reserve(1).ok()?;
            forwarding.try_reserve(1).ok()?;
            let copy = arena.copy(obj)?;
            forwarding.insert(obj.tagged(), copy.tagged());
            copies.push((i, copy));
        }
        let fix = |v: &mut usize| {
            if v.wrapping_sub(base) < REGION
                && let Some(&new) = forwarding.get(v)
            {
                *v = new;
            }
        };
        for (i, copy) in &mut copies {
            if copy.header().unwrap() as u32 == crate::abi::SIMPLE_VECTOR_LAYOUT {
                stats.vector_moves += 1;
            } else {
                stats.instance_moves += 1;
            }
            std::mem::swap(&mut owners[*i], copy);
        }
        for v in roots.iter_mut() {
            fix(v);
        }
        for Pair(a, d) in &mut self.young[..self.next] {
            fix(a.get_mut());
            fix(d.get_mut());
        }
        for obj in &mut self.objects.survivors.owners {
            fix_slots(obj, None, fix);
        }

        // Address -> ordinal still describes the old addresses until
        // reindex_from below. This also locates the staged destinations of
        // self references and cycles inside the evacuated region.
        cards.sort_unstable();
        cards.dedup();
        let mut repaired = 0usize;
        for (key, card) in cards {
            if let Some(i) = self.tenured(key) {
                let Pair(a, d) = self.old_pair_mut(i);
                fix(a.get_mut());
                fix(d.get_mut());
            } else if let Some(&i) = self.objects.old.index.get(&key) {
                fix_slots(&mut self.objects.old.owners[i], Some(card), fix);
            } else {
                continue;
            }
            repaired += 1;
        }
        if trace {
            eprintln!("grove incoming_cards={repaired}");
        }
        if verify {
            // Full independent scan while all from-space mappings are
            // still held. A missed edge must fail before address reuse.
            let check = |v: usize| {
                assert!(
                    !forwarding.contains_key(&v),
                    "unrepaired Grove reference {v:#x}"
                )
            };
            for &v in roots.iter() {
                check(v);
            }
            for pair in &self.young[..self.next] {
                let (a, d) = pair.words();
                check(a);
                check(d);
            }
            for i in 0..self.occupied.len() {
                if self.occupied[i] {
                    let (a, d) = self.old_pair(i).words();
                    check(a);
                    check(d);
                }
            }
            for obj in self
                .objects
                .old
                .owners
                .iter()
                .chain(self.objects.survivors.owners.iter())
            {
                fields(obj, None).for_each(check);
            }
        }
        if !self.weak.is_empty() {
            self.weak = self
                .weak
                .drain()
                .map(|(mut k, mut v)| {
                    fix(&mut k);
                    fix(&mut v);
                    (k, v)
                })
                .collect();
        }
        for (&old, &new) in &forwarding {
            if let Some(hash) = self.identity.remove(old) {
                self.identity.insert(new, hash);
            }
        }
        self.objects.dirty = self
            .objects
            .dirty
            .drain()
            .map(|(mut v, c)| {
                fix(&mut v);
                (v, c)
            })
            .collect();
        if let Some(&(first, _)) = copies.first() {
            for old in forwarding.keys() {
                self.objects.old.index.remove(old);
            }
            self.objects.reindex_from(first);
        }
        Some(copies.len())
    }

    pub(super) fn after_minor(
        &mut self,
        roots: &mut [usize],
        cycle: Option<usize>,
        stats: &mut Collection,
    ) {
        let Some(gc) = self.grove.as_ref() else {
            return;
        };
        let trace = gc.trace;
        if let Some(base) = cycle {
            let start = Instant::now();
            let moved = self.evacuate_region(roots, base, stats);
            if trace {
                eprintln!(
                    "grove moved={} evacuation_us={}",
                    moved.unwrap_or(0),
                    start.elapsed().as_micros()
                );
            }
        }
        if !self.objects.marking {
            self.grove.as_mut().unwrap().incoming = None;
        }
        if self.capture_pending() {
            self.capture_step();
            return;
        }
        let gc = self.grove.as_ref().unwrap();
        let budget = self.objects.promotion_budget();
        let lead = if self.objects.compiler_heap() {
            gc.lead.min(budget / 2)
        } else {
            0
        };
        if gc.worker.is_some() || self.objects.promoted < budget - lead {
            return;
        }
        let start = Instant::now();
        let Some(mut capture) = Capture::begin(self, roots) else {
            self.sweep(roots);
            return;
        };
        let incoming = Incoming::build(self);
        capture.elapsed = start.elapsed();
        let gc = self.grove.as_mut().unwrap();
        gc.capture = Some(capture);
        gc.incoming = incoming;
        gc.first_new = self.objects.old.owners.len();
        gc.intervals = 0;
        self.objects.marking = true;
        self.objects.satb.arm();
        self.capture_step();
    }
}

#[cfg(all(test, target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
mod tests {
    use super::*;

    fn heap() -> ConsSpace {
        let mut h = ConsSpace::new(64);
        h.grove = Some(Collector::new(true, false));
        h
    }

    #[test]
    fn references_skip_immediates_and_preserve_distinct_targets() {
        let mut work = vec![7];
        work.extend(references([0, 1, 1, 2, 1, 3, 3, 5, 7, 7, 1].into_iter()));
        assert_eq!(work, [7, 1, 3, 5, 7, 1]);
    }

    #[test]
    fn identical_edges_from_distinct_owners_survive_independently() {
        let mut h = heap();
        let child = h.cons(42, 0).unwrap();
        let mut roots = [h.vector(128, child).unwrap(), h.vector(128, child).unwrap()];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let target = h.element(roots[0], 0).unwrap();
        for root in roots {
            let snapshot = Snapshot::capture(&h, &[root], None).unwrap();
            assert_eq!(snapshot.edges.len() - snapshot.seeds, 2);
            let (marks, _) = snapshot.mark().unwrap();
            assert!(marks.marked[h.tenured(target).unwrap()]);
        }
    }

    #[test]
    fn incremental_capture_preserves_all_runtime_deletions() {
        let mut h = heap();
        let mut roots = [
            h.cons(0, 0).unwrap(),
            h.objects.symbol(0, 0, 0, 0).unwrap(),
            h.instance(crate::abi::FIRST_INSTANCE_LAYOUT, &[0]).unwrap(),
            h.vector(600001, 0).unwrap(),
        ];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        assert!(h.capture_pending());
        assert!(h.store(roots[0], false, 1));
        assert!(h.store(roots[0], true, 3));
        assert!(h.store_symbol_home(roots[1], 5));
        assert!(h.store_symbol_value(roots[1], 7));
        assert!(h.store_symbol_plist(roots[1], 9));
        assert!(h.store_slot(roots[2], 0, 11));
        assert!(h.store_element(roots[3], 600000, 13));
        let before = h.objects.satb.0[0];
        assert!(!h.store_element(roots[3], 600001, 0));
        assert_eq!(h.objects.satb.0[0], before);
        assert!(h.store(roots[0], false, 0));
        assert!(h.store(roots[0], true, 0));
        assert!(h.store_symbol_home(roots[1], 0));
        assert!(h.store_symbol_value(roots[1], 0));
        assert!(h.store_symbol_plist(roots[1], 0));
        assert!(h.store_slot(roots[2], 0, 0));
        assert!(h.store_element(roots[3], 600000, 0));
        assert_eq!(
            &h.objects.satb.0[before..h.objects.satb.0[0]],
            &[1, 3, 5, 7, 9, 11, 13]
        );
        while h.capture_pending() {
            h.capture_poll();
        }
        assert_eq!(h.objects.satb.0[0], 0);
        h.collect(&mut roots, false).unwrap();
    }

    #[test]
    fn saturated_or_forced_snapshot_is_never_published() {
        for forced in [false, true] {
            let mut h = heap();
            let mut roots = [h.vector(600001, 0).unwrap(), h.cons(2, 4).unwrap()];
            for _ in 0..2 {
                h.collect(&mut roots, false).unwrap();
            }
            assert!(h.capture_pending());
            if !forced {
                for _ in 0..crate::abi::SATB_LIMIT {
                    h.objects.satb.record(roots[1]);
                }
                assert!(h.objects.satb.overflowed());
            }
            h.collect(&mut roots[..1], forced).unwrap();
            assert_eq!(h.objects.satb.0[0], 0);
            assert!(!h.capture_pending() && !h.objects.marking);
            assert!(h.tenured(roots[1]).is_none());
        }
    }

    #[test]
    fn snapshot_survives_deletion_and_remark_finds_replacement() {
        let mut h = heap();
        let a = h.cons(2, 4).unwrap();
        let b = h.cons(6, 8).unwrap();
        let mut roots = [h.vector(1, a).unwrap(), b];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let a = h.element(roots[0], 0).unwrap();
        let b = roots[1];
        let snapshot = Snapshot::capture(&h, &roots[..1], None).unwrap();
        let (send, recv) = std::sync::mpsc::channel();
        h.grove.as_mut().unwrap().worker = Some(std::thread::spawn(move || {
            recv.recv().unwrap();
            let result = snapshot.mark().unwrap();
            assert_eq!(result.0.marked.iter().filter(|&&m| m).count(), 1);
            Some(result)
        }));
        h.grove.as_mut().unwrap().first_new = h.objects.old.owners.len();
        h.objects.marking = true;
        assert!(h.store_element(roots[0], 0, 42));
        assert!(h.store_element(roots[0], 0, b));
        send.send(()).unwrap();
        h.collect(&mut roots[..1], false).unwrap();
        assert!(h.tenured(a).is_some() && h.tenured(b).is_some());
        h.collect(&mut roots[..1], true).unwrap();
        assert!(h.tenured(a).is_none() && h.tenured(b).is_some());
    }

    fn native_store(h: &mut ConsSpace, target: usize, i: usize, value: usize) {
        let Object::Slots(words) = &mut h.objects.old.owners[h.objects.old.index[&target]] else {
            unreachable!()
        };
        let slot = &mut words[(i + 2) / 2].0[(i + 2) % 2];
        *slot = value;
        let card = (std::ptr::from_mut(slot).addr() >> crate::abi::SLOT_CARD_SHIFT)
            & crate::abi::SLOT_CARD_MASK as usize;
        // SAFETY: the masked card index is within the byte table.
        unsafe {
            *h.objects.slot_cards.base().add(card) = 1;
        }
    }

    #[test]
    fn mapped_sources_survive_intervening_minor_and_evacuate() {
        use std::{fs::File, io::Seek};
        let mut h = heap();
        let pair = h.cons(0, 0).unwrap();
        let vector = h.vector(192, 0).unwrap();
        let path = std::env::temp_dir().join(format!("egcl-incoming-{}", std::process::id()));
        let mut file = File::options()
            .create_new(true)
            .read(true)
            .write(true)
            .open(&path)
            .unwrap();
        std::fs::remove_file(path).unwrap();
        h.dump(&mut file, "incoming", b"", &[h.nil()], &[pair, vector])
            .unwrap();
        file.rewind().unwrap();
        // SAFETY: unlinked private file, no writers after dump.
        let (image, mut roots, _) = unsafe {
            h.restore(
                &mut file,
                "incoming",
                vec![h.nil()],
                0,
                Default::default(),
                |_, _, _| Ok(()),
            )
        }
        .unwrap();
        image.install(&mut h);
        h.grove = Some(Collector::new(true, false));
        roots.extend((0..10).map(|_| h.vector(16382, 0).unwrap()));
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let old = roots[2];
        let mut keep = [roots[0], roots[1], old, h.vector(9000, 0).unwrap()];
        for _ in 0..2 {
            h.collect(&mut keep, false).unwrap();
        }
        assert!(h.objects.marking);
        h.objects.configure_compiler();
        // Hold back worker completion while a nursery pause consumes both
        // kinds of cards. Neither source will be dirty at the closing pause.
        let gc = h.grove.as_mut().unwrap();
        let marker = gc.worker.take().unwrap();
        let (send, recv) = std::sync::mpsc::channel();
        gc.worker = Some(std::thread::spawn(move || {
            recv.recv().unwrap();
            marker.join().unwrap()
        }));
        native_store(&mut h, keep[1], 170, old);
        assert!(h.store(keep[0], false, old));
        h.collect(&mut keep, false).unwrap();
        assert!(h.objects.marking);
        assert!(h.objects.dirty.is_empty());
        assert_eq!(h.cards[0].load(Ordering::Relaxed), 0);
        send.send(()).unwrap();
        h.grove.as_mut().unwrap().intervals = 4;
        h.collect(&mut keep, false).unwrap();
        assert_ne!(keep[2], old);
        assert_eq!(h.element(keep[1], 170), Some(keep[2]));
        assert_eq!(h.fields(keep[0]), Some((keep[2], 0)));
    }

    #[test]
    #[should_panic(expected = "unrepaired Grove reference")]
    fn verification_detects_a_missing_incoming_card() {
        let mut h = heap();
        let mut roots: Vec<_> = (0..10).map(|_| h.vector(16382, 0).unwrap()).collect();
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let mut keep = [roots[0], roots[9], h.vector(9000, 0).unwrap()];
        assert!(h.store_element(keep[1], 0, keep[0]));
        for _ in 0..2 {
            h.collect(&mut keep, false).unwrap();
        }
        // Simulate an omitted barrier. The verifier must detect the stale
        // source before the from-space mapping can be released.
        let index = h.grove.as_mut().unwrap().incoming.as_mut().unwrap();
        let base = index.targets[&keep[0]];
        index.regions.get_mut(&base).unwrap().cards.clear();
        h.collect(&mut keep, false).unwrap();
    }

    #[test]
    fn incoming_overflow_during_closing_minor_cancels_the_move() {
        let mut h = heap();
        let mut roots: Vec<_> = (0..10).map(|_| h.vector(16382, 0).unwrap()).collect();
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let old = roots[0];
        let mut keep = [old, roots[9], h.vector(9000, 0).unwrap()];
        for _ in 0..2 {
            h.collect(&mut keep, false).unwrap();
        }
        let gc = h.grove.as_mut().unwrap();
        gc.incoming.as_mut().unwrap().remaining = 0;
        native_store(&mut h, keep[1], 130, old);
        let report = h.collect(&mut keep, false).unwrap();
        assert_eq!(report.vector_moves, 0);
        assert_eq!(keep[0], old);
        assert_eq!(h.element(keep[1], 130), Some(old));
        assert!(h.grove.as_ref().unwrap().incoming.is_none());
        assert!(h.objects.view(roots[1]).is_none());
    }

    #[test]
    fn sparse_region_moves_cycles_and_identity() {
        let mut h = heap();
        let mut roots: Vec<_> = (0..10).map(|_| h.vector(16382, 0).unwrap()).collect();
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        assert!(h.objects.marking);
        let old = roots[0];
        let base = region(&h.objects.old.owners[h.objects.old.index[&old]]).unwrap();
        assert_ne!(Some(base), h.grove.as_ref().unwrap().arena.active);
        let hash = h.identity_hash(old).unwrap();
        let parent = roots[9];
        assert!(h.store_element(parent, 0, old));
        assert!(h.store_element(old, 0, old));
        let mut keep = [
            old,
            parent,
            h.cons(old, 0).unwrap(),
            h.vector(9000, 0).unwrap(),
            h.objects
                .instance_with_raw(crate::abi::FIRST_INSTANCE_LAYOUT, &[old, old], 1)
                .unwrap(),
            h.vector(192, old).unwrap(),
            h.cons(0, 0).unwrap(),
            0,
            0,
        ];
        h.collect(&mut keep, false).unwrap();
        // The first epoch conservatively kept the other eight vectors.
        assert_eq!(keep[0], old);
        // These two sources promote in the same pause as old evacuation.
        keep[7] = h.vector(1, old).unwrap();
        keep[8] = h.cons(0, old).unwrap();
        h.collect(&mut keep, false).unwrap();
        assert!(h.objects.marking);
        let child = h.cons(old, 0).unwrap();
        // Install new old-to-old edges after the graph was captured.
        native_store(&mut h, old, 1, child);
        native_store(&mut h, parent, 140, old);
        assert!(h.store_element(parent, 350, old));
        assert!(h.store(keep[6], true, old));

        let report = h.collect(&mut keep, false).unwrap();
        assert_eq!(report.vector_moves, 2);
        let new = keep[0];
        assert_ne!(new, old);
        assert_eq!(h.element(new, 0), Some(new));
        assert_eq!(h.element(keep[1], 0), Some(new));
        assert_eq!(h.element(keep[1], 140), Some(new));
        assert_eq!(h.element(keep[1], 350), Some(new));
        for i in 0..192 {
            assert_eq!(h.element(keep[5], i), Some(new));
        }
        assert_eq!(h.fields(keep[6]), Some((0, new)));
        assert_eq!(h.element(keep[7], 0), Some(new));
        assert_eq!(h.fields(keep[8]), Some((0, new)));
        assert_eq!(h.identity_hash(new), Some(hash));
        assert_eq!(h.slot(keep[4], 0), Some(new));
        let Some(super::super::objects::View::Slots(words)) = h.objects.view(keep[4]) else {
            unreachable!()
        };
        assert_eq!(
            words[1].0[0], old,
            "unboxed payload must stay bit-identical"
        );
        assert_eq!(h.old_pair(h.tenured(keep[2]).unwrap()).words().0, new);
        assert_eq!(
            h.young[h.nursery(h.element(new, 1).unwrap()).unwrap()].words().0,
            new
        );
        assert!(
            h.objects
                .old
                .owners
                .iter()
                .all(|obj| region(obj) != Some(base))
        );
        h.collect(&mut keep, true).unwrap();
        assert!(h.tenured(h.element(new, 1).unwrap()).is_some());
    }

    #[test]
    fn paused_marker_spans_nursery_moves_and_card_clears() {
        let mut h = heap();
        h.objects.configure_compiler();
        let mut roots = [
            h.vector(1, 0).unwrap(),
            h.cons(0, 0).unwrap(),
            h.cons(2, 0).unwrap(),
            h.vector(1, 0).unwrap(),
        ];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let snapshot = Snapshot::capture(&h, &roots[..2], None).unwrap();
        let (send, recv) = std::sync::mpsc::channel();
        let gc = h.grove.as_mut().unwrap();
        gc.first_new = h.objects.old.owners.len();
        gc.worker = Some(std::thread::spawn(move || {
            recv.recv().unwrap();
            snapshot.mark()
        }));
        h.objects.marking = true;
        assert!(h.store_element(roots[0], 0, roots[2]));
        assert!(h.store(roots[1], true, roots[3]));
        let mut keep = [
            roots[0],
            roots[1],
            h.cons(0, 0).unwrap(),
            h.vector(1, 0).unwrap(),
        ];
        for _ in 0..2 {
            h.collect(&mut keep, false).unwrap();
            assert!(h.objects.marking);
        }
        send.send(()).unwrap();
        h.grove.as_mut().unwrap().intervals = 4;
        h.collect(&mut keep, false).unwrap();
        assert!(!h.objects.marking);
        assert!(h.tenured(roots[2]).is_some());
        assert!(h.objects.view(roots[3]).is_some());
        assert!(h.tenured(keep[2]).is_some());
        assert!(h.objects.view(keep[3]).is_some());
    }

    #[test]
    fn forced_pause_and_failed_worker_use_exact_trace() {
        for forced in [true, false] {
            let mut h = heap();
            let mut roots = [h.vector(9000, 0).unwrap(), h.vector(1, 0).unwrap()];
            for _ in 0..2 {
                h.collect(&mut roots, false).unwrap();
            }
            assert!(h.objects.marking);
            if !forced {
                let gc = h.grove.as_mut().unwrap();
                gc.worker.take().unwrap().join().unwrap();
                gc.worker = Some(std::thread::spawn(|| None));
            }
            h.collect(&mut roots[..1], forced).unwrap();
            assert!(!h.objects.marking);
            assert!(h.objects.view(roots[0]).is_some());
            assert!(h.objects.view(roots[1]).is_none());
        }
    }
}
