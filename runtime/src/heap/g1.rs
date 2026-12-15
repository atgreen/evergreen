// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One epoch spans one or more nursery intervals. Only the mutator ever
//! dereferences heap addresses. The marker receives an owned graph of words.
use super::{
    Collection, ConsSpace, PER_CARD, Pair,
    objects::{AddressMap, AddressSet, Object, WORDS_PER_CARD},
    word,
};
use std::{sync::atomic::Ordering, thread::JoinHandle, time::Instant};

const REGION: usize = 1 << 20;

#[derive(Default)]
pub(super) struct Arena {
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    page: Option<std::sync::Arc<super::storage::Mapping>>,
    active: Option<usize>,
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    used: usize,
}

impl Arena {
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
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

    #[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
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

impl Snapshot {
    fn capture(h: &ConsSpace, roots: &[usize]) -> Option<Self> {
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
        for &Pair(a, d) in &h.young[..h.next] {
            append(a)?;
            append(d)?;
        }
        for obj in h.objects.survivors.values() {
            for v in references(fields(obj, None)) {
                append(v)?;
            }
        }
        let seeds = edges.len();
        for i in 0..conses {
            let key = if h.occupied[i] {
                let pair = h.old_pair(i);
                if edges.len() + 2 > edge_limit {
                    return None;
                }
                edges.try_reserve(2).ok()?;
                edges.extend([pair.0, pair.1].into_iter().filter(|v| v & 1 != 0));
                word(pair)
            } else {
                0
            };
            nodes.push(Node {
                key,
                end: edges.len(),
            });
        }
        for obj in &h.objects.old.owners {
            for v in references(fields(obj, None)) {
                if edges.len() >= edge_limit {
                    return None;
                }
                edges.try_reserve(1).ok()?;
                edges.push(v);
            }
            nodes.push(Node {
                key: obj.tagged(),
                end: edges.len(),
            });
        }
        Some(Self {
            conses,
            nodes,
            seeds,
            edges,
        })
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
    worker: Option<JoinHandle<Option<(Marks, u128)>>>,
    verify: bool,
    trace: bool,
}

impl Collector {
    pub(super) fn configured() -> Option<Self> {
        if !cfg!(all(target_os = "linux", target_arch = "x86_64")) {
            return None;
        }
        let verify = match std::env::var("EGCL_GC").as_deref() {
            Ok("g1") => false,
            Ok("g1-verify") => true,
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
        let gc = self.g1.as_mut().unwrap();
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
            if live
                && (remembered.contains(&(i / PER_CARD))
                    || self.cards[i / PER_CARD].load(Ordering::Relaxed) != 0)
            {
                let Pair(a, d) = *self.old_pair(i);
                work.extend([a, d]);
            }
        }
        self.trace_work::<true>(work, marks);
    }

    pub(super) fn finish_mark(&mut self, roots: &[usize], forced: bool) -> Option<usize> {
        let gc = self.g1.as_mut()?;
        // Avoid waiting on a fast allocator. A hard debt limit and a
        // bound on the number of intervening pauses cap log growth.
        if !forced
            && self.objects.compiler_heap()
            && gc.intervals < 4
            && self.objects.promoted < self.objects.promotion_budget()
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
        let active = self.g1.as_ref()?.arena.active;
        let mut live = AddressMap::<usize>::default();
        for obj in &self.objects.old.owners {
            if let Some(base) = region(obj)
                && Some(base) != active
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
                "g1 mark_us={elapsed} wait_us={} remark_sweep_us={} remark_us={} verify_us={} sweep_us={} reindex_us={reindex} rank_us={} sealed={sealed}",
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
        let arena = &mut self.g1.as_mut()?.arena;
        if arena.active == Some(base) {
            return None;
        }
        // Stage all destinations before changing a single pointer. Keep the
        // source descriptors alive until all hashes and indexes are rebuilt.
        let owners = &mut self.objects.old.owners;
        let mut copies = Vec::new();
        let mut forwarding = AddressMap::default();
        for (i, obj) in owners.iter().enumerate() {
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
        for v in roots {
            fix(v);
        }
        for Pair(a, d) in &mut self.young[..self.next] {
            fix(a);
            fix(d);
        }
        for i in 0..self.occupied.len() {
            if self.occupied[i] {
                let Pair(a, d) = self.old_pair_mut(i);
                fix(a);
                fix(d);
            }
        }
        for obj in self
            .objects
            .old
            .owners
            .iter_mut()
            .chain(self.objects.survivors.values_mut())
        {
            let bounds = obj.bounds();
            if let Object::Slots(words) = obj {
                for i in bounds {
                    fix(&mut words[i / 2].0[i % 2]);
                }
            }
        }
        for (&old, &new) in &forwarding {
            if let Some(hash) = self.hashes.remove(&old) {
                self.hashes.insert(new, hash);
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
        let Some(gc) = self.g1.as_ref() else {
            return;
        };
        let trace = gc.trace;
        if let Some(base) = cycle {
            let start = Instant::now();
            let moved = self.evacuate_region(roots, base, stats);
            if trace {
                eprintln!(
                    "g1 moved={} evacuation_us={}",
                    moved.unwrap_or(0),
                    start.elapsed().as_micros()
                );
            }
        }
        let gc = self.g1.as_ref().unwrap();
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
        let job = Snapshot::capture(self, roots).and_then(|snapshot| {
            if trace {
                eprintln!(
                    "g1 snapshot_us={} graph_bytes={} nodes={}",
                    start.elapsed().as_micros(),
                    snapshot.nodes.capacity() * size_of::<Node>()
                        + snapshot.edges.capacity() * size_of::<usize>(),
                    snapshot.nodes.len()
                );
            }
            std::thread::Builder::new()
                .name("egcl-g1-mark".into())
                .spawn(move || snapshot.mark())
                .ok()
        });
        if let Some(worker) = job {
            let gc = self.g1.as_mut().unwrap();
            gc.first_new = self.objects.old.owners.len();
            gc.started = Some((Instant::now(), self.objects.promoted));
            gc.intervals = 0;
            gc.worker = Some(worker);
            self.objects.marking = true;
        } else {
            self.sweep(roots);
        }
    }
}

#[cfg(all(test, target_os = "linux", target_arch = "x86_64"))]
mod tests {
    use super::*;

    fn heap() -> ConsSpace {
        let mut h = ConsSpace::new(64);
        h.g1 = Some(Collector::new(true, false));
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
            let snapshot = Snapshot::capture(&h, &[root]).unwrap();
            assert_eq!(snapshot.edges.len() - snapshot.seeds, 2);
            let (marks, _) = snapshot.mark().unwrap();
            assert!(marks.marked[h.tenured(target).unwrap()]);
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
        let snapshot = Snapshot::capture(&h, &roots[..1]).unwrap();
        let (send, recv) = std::sync::mpsc::channel();
        h.g1.as_mut().unwrap().worker = Some(std::thread::spawn(move || {
            recv.recv().unwrap();
            let result = snapshot.mark().unwrap();
            assert_eq!(result.0.marked.iter().filter(|&&m| m).count(), 1);
            Some(result)
        }));
        h.g1.as_mut().unwrap().first_new = h.objects.old.owners.len();
        h.objects.marking = true;
        assert!(h.store_element(roots[0], 0, 42));
        assert!(h.store_element(roots[0], 0, b));
        send.send(()).unwrap();
        h.collect(&mut roots[..1], false).unwrap();
        assert!(h.tenured(a).is_some() && h.tenured(b).is_some());
        h.collect(&mut roots[..1], true).unwrap();
        assert!(h.tenured(a).is_none() && h.tenured(b).is_some());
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
        assert_ne!(Some(base), h.g1.as_ref().unwrap().arena.active);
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
        ];
        h.collect(&mut keep, false).unwrap();
        // The first epoch conservatively kept the other eight vectors.
        assert_eq!(keep[0], old);
        h.collect(&mut keep, false).unwrap();
        assert!(h.objects.marking);
        let child = h.cons(old, 0).unwrap();
        // Emulate generated SVREF code, bypassing the Rust store helper.
        let Object::Slots(words) = &mut h.objects.old.owners[h.objects.old.index[&old]] else {
            unreachable!()
        };
        let slot = &mut words[1].0[1];
        *slot = child;
        let card = (std::ptr::from_mut(slot).addr() >> crate::abi::SLOT_CARD_SHIFT)
            & crate::abi::SLOT_CARD_MASK as usize;
        // SAFETY: the masked card index is within the byte table.
        unsafe {
            *h.objects.slot_cards.base().add(card) = 1;
        }

        let report = h.collect(&mut keep, false).unwrap();
        assert_eq!(report.vector_moves, 1);
        let new = keep[0];
        assert_ne!(new, old);
        assert_eq!(h.element(new, 0), Some(new));
        assert_eq!(h.element(keep[1], 0), Some(new));
        assert_eq!(h.identity_hash(new), Some(hash));
        assert_eq!(h.slot(keep[4], 0), Some(new));
        let Some(super::super::objects::View::Slots(words)) = h.objects.view(keep[4]) else {
            unreachable!()
        };
        assert_eq!(
            words[1].0[0], old,
            "unboxed payload must stay bit-identical"
        );
        assert_eq!(h.old_pair(h.tenured(keep[2]).unwrap()).0, new);
        assert_eq!(
            h.young[h.nursery(h.element(new, 1).unwrap()).unwrap()].0,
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
        let snapshot = Snapshot::capture(&h, &roots[..2]).unwrap();
        let (send, recv) = std::sync::mpsc::channel();
        let gc = h.g1.as_mut().unwrap();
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
        h.g1.as_mut().unwrap().intervals = 4;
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
                let gc = h.g1.as_mut().unwrap();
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
