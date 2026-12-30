// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Incremental old tracing on the heap owner. The frontier contains only
//! ordinals, never a pointer into movable young storage. A marked owner is
//! either pending, partially scanned, or complete when control returns to
//! Lisp. Deletions since the last poll become additional seeds.

use super::{Attempt, ConsSpace, Marks, Object, visit_seeds};

pub(super) struct Live {
    pub(super) marks: Marks,
    pub(super) elapsed: std::time::Duration,
    pub(super) slices: usize,
    pub(super) deletions: usize,
    pub(super) peak: usize,
    owners: usize,
    work: Vec<usize>,
    // Old slot owner and next absolute word, valid until the next sweep.
    partial: Option<(usize, usize)>,
}

impl Live {
    pub(super) fn begin(h: &ConsSpace, roots: &[usize]) -> Attempt<Self> {
        let mut marks = Marks::new(0);
        marks
            .marked
            .try_reserve_exact(h.occupied.len())
            .map_err(|_| "live_reserve")?;
        marks.marked.resize(h.occupied.len(), false);
        let mut live = Self {
            marks,
            elapsed: std::time::Duration::ZERO,
            slices: 0,
            deletions: 0,
            peak: 0,
            owners: h.objects.old.owners.len(),
            work: Vec::new(),
            partial: None,
        };
        visit_seeds(h, roots, |v| live.discover(h, v))?;
        Ok(live)
    }

    fn discover(&mut self, h: &ConsSpace, v: usize) -> Attempt<()> {
        if v & 1 == 0 {
            return Ok(());
        }
        let conses = self.marks.marked.len();
        let index = if let Some(i) = h.tenured(v) {
            if i >= conses || std::mem::replace(&mut self.marks.marked[i], true) {
                return Ok(());
            }
            i
        } else {
            let Some(&i) = h.objects.old.index.get(&v) else {
                return Ok(());
            };
            if i >= self.owners {
                return Ok(());
            }
            self.marks
                .objects
                .try_reserve(1)
                .map_err(|_| "live_reserve")?;
            if !self.marks.objects.insert(v) {
                return Ok(());
            }
            conses + i
        };
        self.work.try_reserve(1).map_err(|_| "live_reserve")?;
        self.work.push(index);
        self.peak = self.peak.max(self.work.len());
        Ok(())
    }

    pub(super) fn step(&mut self, h: &ConsSpace, mut budget: usize) -> Attempt<bool> {
        self.slices += 1;
        let log = &h.objects.satb;
        if log.overflowed() {
            return Err("log_full");
        }
        let deleted = &log.0[1..log.0[0]];
        self.deletions += deleted.len();
        for &v in deleted {
            self.discover(h, v)?;
        }
        budget = budget.saturating_sub(deleted.len());
        let conses = self.marks.marked.len();
        while budget >= 2 {
            let (owner, start) = if let Some(partial) = self.partial.take() {
                partial
            } else {
                let Some(i) = self.work.pop() else {
                    return Ok(true);
                };
                if i < conses {
                    let (a, d) = h.old_pair(i).words();
                    self.discover(h, a)?;
                    self.discover(h, d)?;
                    budget -= 2;
                    continue;
                }
                budget -= 1;
                let owner = i - conses;
                (owner, h.objects.old.owners[owner].bounds().start)
            };
            let obj = &h.objects.old.owners[owner];
            let Object::Slots(words) = obj else { continue };
            let limit = obj.bounds().end;
            let end = limit.min(start.saturating_add(budget));
            let mut recent = super::Recent::default();
            for i in start..end {
                let v = words[i / 2].0[i % 2];
                if recent.accept(v) {
                    self.discover(h, v)?;
                }
            }
            budget -= end - start;
            if end < limit {
                self.partial = Some((owner, end));
            }
        }
        Ok(self.partial.is_none() && self.work.is_empty())
    }
}
