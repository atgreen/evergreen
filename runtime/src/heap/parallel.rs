// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The fixed cons spans available to running workers. No cursor, object
//! allocator, marking log or exclusive pair reference crosses this boundary.
use super::{ConsSpace, PER_CARD, Pair, index};
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU8, AtomicUsize, Ordering};

pub(crate) struct ConsView<'a> {
    nil: usize,
    young: &'a [Pair],
    mapped: &'a [Pair],
    old: &'a [Pair],
    occupied: &'a [bool],
    cards: &'a [AtomicU8],
    cache_key: &'a AtomicUsize,
}

impl ConsSpace {
    pub(crate) fn cons_view(&self) -> ConsView<'_> {
        ConsView {
            nil: self.nil(),
            young: &self.young,
            mapped: &self.mapped,
            old: &self.old,
            occupied: &self.occupied,
            cards: &self.cards,
            cache_key: &self.rassoc_key,
        }
    }
}

impl ConsView<'_> {
    fn locate(&self, v: usize) -> Option<(&Pair, Option<usize>)> {
        if let Some(i) = index(self.young, v) {
            return Some((&self.young[i], None));
        }
        let (pair, i) = if let Some(i) = index(self.mapped, v) {
            (&self.mapped[i], i)
        } else {
            let i = index(self.old, v)?;
            (&self.old[i], self.mapped.len() + i)
        };
        self.occupied[i].then_some((pair, Some(i)))
    }

    pub(crate) fn fields(&self, v: usize) -> Option<(usize, usize)> {
        if v == self.nil {
            return Some((v, v));
        }
        Some(self.locate(v)?.0.words())
    }

    pub(crate) fn store_in_nursery(&self, v: usize, cdr: bool, new: usize) -> bool {
        let Some(i) = index(self.young, v) else {
            return false;
        };
        self.young[i].field(cdr).store(new, Ordering::Relaxed);
        true
    }

    /// With marking suspended, inserting a pointer into an old pair
    /// needs only a card. Avoid consulting the moving allocation cursor.
    pub(crate) fn compare_exchange(
        &self,
        v: usize,
        cdr: bool,
        expected: usize,
        new: usize,
    ) -> Option<usize> {
        self.exchange(v, cdr, expected, new, false)
            .map(|(observed, _)| observed)
    }

    /// Return the observed word and whether an old field changed.
    /// The exclusive caller also logs overwritten old references for SATB.
    pub(super) fn exchange(
        &self,
        v: usize,
        cdr: bool,
        expected: usize,
        new: usize,
        marking: bool,
    ) -> Option<(usize, bool)> {
        let (pair, old) = self.locate(v)?;
        let result =
            pair.field(cdr)
                .compare_exchange(expected, new, Ordering::SeqCst, Ordering::SeqCst);
        let previous = match result {
            Ok(previous) => previous,
            Err(observed) => return Some((observed, false)),
        };
        if let Some(i) = old {
            self.cache_key.store(0, Ordering::Release);
            if marking || new & 1 != 0 {
                self.cards[i / PER_CARD].store(1, Ordering::Relaxed);
            }
        }
        Some((previous, old.is_some()))
    }
}

// Keep raw spans between stops. A collection can swap the semispaces
// and reallocate the old-space metadata, invalidating the previous set.
struct Spans {
    nil: usize,
    young: *const [Pair],
    mapped: *const [Pair],
    old: *const [Pair],
    occupied: *const [bool],
    cards: *const [AtomicU8],
    cache_key: *const AtomicUsize,
}

#[derive(Default)]
pub(crate) struct PublishedCons(UnsafeCell<Option<Spans>>);

// SAFETY: neither operation is safe to call outside the team's stop
// protocol. Publication precedes spawn or wake. A running worker may
// only read the spans, and can mutate only atomic words through them.
unsafe impl Send for PublishedCons {}
unsafe impl Sync for PublishedCons {}

impl PublishedCons {
    /// # Safety
    /// Before spawning or with all workers stopped. All the backing
    /// allocations must remain fixed until the next stop.
    pub(crate) unsafe fn publish(&self, heap: &ConsSpace) {
        let view = heap.cons_view();
        let spans = Spans {
            nil: view.nil,
            young: view.young,
            mapped: view.mapped,
            old: view.old,
            occupied: view.occupied,
            cards: view.cards,
            cache_key: view.cache_key,
        };
        unsafe { *self.0.get() = Some(spans) };
    }

    /// # Safety
    /// Only after publication. The caller must be a running mutator and
    /// must drop the view before parking, polling or leaving parallel mode.
    pub(crate) unsafe fn view(&self) -> ConsView<'_> {
        let spans = unsafe { &*self.0.get() }
            .as_ref()
            .expect("published cons spans");
        unsafe {
            ConsView {
                nil: spans.nil,
                young: &*spans.young,
                mapped: &*spans.mapped,
                old: &*spans.old,
                occupied: &*spans.occupied,
                cards: &*spans.cards,
                cache_key: &*spans.cache_key,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn published_cons_follows_collection_and_remembers_young_edges() {
        let mut heap = ConsSpace::program(128);
        let mut roots = [heap.cons(0, heap.nil()).unwrap()];
        let published = PublishedCons::default();
        // No view survives a collection. The simulated worker is the
        // only mutator, and never borrows the allocator.
        for _ in 0..2 {
            unsafe { published.publish(&heap) };
            let view = unsafe { published.view() };
            assert!(view.store_in_nursery(roots[0], false, 2));
            assert_eq!(view.compare_exchange(roots[0], false, 0, 4), Some(2));
            assert_eq!(view.fields(roots[0]), Some((2, heap.nil())));
            heap.collect(&mut roots, false).unwrap();
        }
        let old = roots[0];
        let young = heap.cons(6, heap.nil()).unwrap();
        heap.rassoc_key.store(old, Ordering::Release);
        unsafe { published.publish(&heap) };
        let view = unsafe { published.view() };
        assert!(!view.store_in_nursery(old, true, young));
        assert_eq!(view.compare_exchange(old, true, 2, young), Some(heap.nil()));
        assert_eq!(heap.rassoc_key.load(Ordering::Acquire), old);
        assert_eq!(
            view.compare_exchange(old, true, heap.nil(), young),
            Some(heap.nil())
        );
        assert_eq!(heap.rassoc_key.load(Ordering::Acquire), 0);
        heap.collect(&mut roots, false).unwrap();
        unsafe { published.publish(&heap) };
        let view = unsafe { published.view() };
        let moved = view.fields(old).unwrap().1;
        assert_ne!(moved, young);
        assert_eq!(view.fields(moved), Some((6, heap.nil())));
        assert!(view.fields(young).is_none());
        assert!(view.compare_exchange(heap.nil(), false, 0, 2).is_none());
        heap.collect(&mut [], true).unwrap();
        unsafe { published.publish(&heap) };
        assert!(unsafe { published.view() }.fields(old).is_none());
    }
}
