//! Single-mutator generational cons spans. Keep all managed references
//! as tagged words and pass writable roots at every collection.
use crate::abi::{ALIGNMENT, LIST_TAG};
use std::{
    collections::HashMap,
    sync::atomic::{AtomicU8, Ordering},
};

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Pair(usize, usize);
const STRIDE: usize = size_of::<Pair>();
const PER_CARD: usize = 512 / STRIDE;
const _: () = assert!(STRIDE == ALIGNMENT as usize);

fn word(pair: &Pair) -> usize {
    std::ptr::from_ref(pair).expose_provenance() + LIST_TAG as usize
}
fn index(span: &[Pair], v: usize) -> Option<usize> {
    let delta = v.checked_sub(span.as_ptr().addr() + LIST_TAG as usize)?;
    (delta.is_multiple_of(STRIDE) && delta / STRIDE < span.len()).then_some(delta / STRIDE)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Collection {
    pub copied: usize,
    pub promoted: usize,
    pub scanned_cards: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PromotionFailure;

pub struct ConsSpace {
    nil: Box<Pair>,
    young: Box<[Pair]>,
    spare: Box<[Pair]>,
    next: usize,
    // Survivors occupy the first part of the nursery, before fresh cells.
    survivors: usize,
    old: Box<[Pair]>,
    occupied: Vec<bool>,
    free: Vec<usize>,
    cards: Vec<AtomicU8>,
    hashes: HashMap<usize, u32>,
    serial: u32,
}

impl ConsSpace {
    pub fn new(capacity: usize) -> Self {
        Self::with_old_capacity(capacity, capacity.saturating_mul(2))
    }

    pub fn with_old_capacity(capacity: usize, old_size: usize) -> Self {
        let mut nil = Box::<Pair>::default();
        let address = word(&nil);
        *nil = Pair(address, address);
        Self {
            nil,
            young: vec![Pair::default(); capacity].into_boxed_slice(),
            spare: vec![Pair::default(); capacity].into_boxed_slice(),
            next: 0,
            survivors: 0,
            old: vec![Pair::default(); old_size].into_boxed_slice(),
            occupied: vec![false; old_size],
            free: (0..old_size).rev().collect(),
            cards: (0..old_size.div_ceil(PER_CARD))
                .map(|_| AtomicU8::new(0))
                .collect(),
            hashes: HashMap::new(),
            serial: 0,
        }
    }

    pub fn nursery_bytes(&self) -> usize {
        self.next * STRIDE
    }

    pub fn nil(&self) -> usize {
        word(&self.nil)
    }
    pub fn cons(&mut self, car: usize, cdr: usize) -> Option<usize> {
        let pair = self.young.get_mut(self.next)?;
        *pair = Pair(car, cdr);
        self.next += 1;
        Some(word(pair))
    }

    fn nursery(&self, v: usize) -> Option<usize> {
        index(&self.young[..self.next], v)
    }
    fn tenured(&self, v: usize) -> Option<usize> {
        index(&self.old, v).filter(|&i| self.occupied[i])
    }

    pub fn fields(&self, v: usize) -> Option<(usize, usize)> {
        let Pair(a, d) = if v == self.nil() {
            *self.nil
        } else if let Some(i) = self.nursery(v) {
            self.young[i]
        } else {
            self.old[self.tenured(v)?]
        };
        Some((a, d))
    }

    pub fn identity_hash(&mut self, v: usize) -> Option<u32> {
        self.fields(v)?;
        Some(*self.hashes.entry(v).or_insert_with(|| {
            self.serial = self.serial.wrapping_add(1).max(1);
            self.serial.wrapping_mul(0x9e3779b9)
        }))
    }

    /// Both words of an aligned pair lie on the same logical 512-byte card.
    pub fn store(&mut self, v: usize, cdr: bool, new: usize) -> bool {
        let old = self.tenured(v);
        let young = self.nursery(new).is_some();
        let pair = if let Some(i) = old {
            &mut self.old[i]
        } else if let Some(i) = self.nursery(v) {
            &mut self.young[i]
        } else {
            return false;
        };
        if cdr {
            pair.1 = new;
        } else {
            pair.0 = new;
        }
        if let Some(i) = old
            && young
        {
            self.cards[i / PER_CARD].store(1, Ordering::Relaxed);
        }
        true
    }

    /// Trace both generations before sweeping old space. A dead young
    /// cell cannot keep an otherwise unreachable old cycle alive.
    fn sweep(&mut self, roots: &[usize]) -> usize {
        let mut marked = vec![false; self.old.len()];
        let mut seen = vec![false; self.next];
        let mut work = roots.to_vec();
        while let Some(v) = work.pop() {
            let Pair(a, d) = if let Some(i) = self.nursery(v) {
                if std::mem::replace(&mut seen[i], true) {
                    continue;
                }
                self.young[i]
            } else if let Some(i) = self.tenured(v) {
                if std::mem::replace(&mut marked[i], true) {
                    continue;
                }
                self.old[i]
            } else {
                continue;
            };
            work.extend([a, d]);
        }
        for card in &self.cards {
            card.store(0, Ordering::Relaxed);
        }
        for (i, live) in marked.into_iter().enumerate() {
            if live {
                let Pair(a, d) = self.old[i];
                if self.nursery(a).is_some() || self.nursery(d).is_some() {
                    self.cards[i / PER_CARD].store(1, Ordering::Relaxed);
                }
            } else if self.occupied[i] {
                self.hashes.remove(&word(&self.old[i]));
                self.occupied[i] = false;
                self.free.push(i);
            }
        }
        seen[..self.survivors].iter().filter(|&&x| x).count()
    }

    pub fn collect(
        &mut self,
        roots: &mut [usize],
        major: bool,
    ) -> Result<Collection, PromotionFailure> {
        // No forwarding or root mutation until every possible promotion fits.
        if major || self.free.len() < self.survivors {
            let needed = self.sweep(roots);
            if needed > self.free.len() {
                return Err(PromotionFailure);
            }
        }
        let mut evacuation = Evacuation {
            forward: vec![0; self.next],
            work: Vec::with_capacity(self.next),
            stats: Collection {
                copied: 0,
                promoted: 0,
                scanned_cards: 0,
            },
        };
        for slot in roots {
            *slot = evacuation.copy(self, *slot);
        }
        for i in 0..self.cards.len() {
            if self.cards[i].swap(0, Ordering::Relaxed) == 0 {
                continue;
            }
            evacuation.stats.scanned_cards += 1;
            for j in i * PER_CARD..((i + 1) * PER_CARD).min(self.old.len()) {
                if self.occupied[j] {
                    evacuation.scan_old(self, j);
                }
            }
        }
        while let Some(dest) = evacuation.work.pop() {
            match dest {
                Destination::Young(i) => self.spare[i] = evacuation.scan(self, self.spare[i]),
                Destination::Old(i) => evacuation.scan_old(self, i),
            }
        }
        // Drop dead hash entries before any address can be reused.
        if !self.hashes.is_empty() {
            for (i, &dest) in evacuation.forward.iter().enumerate() {
                if dest == 0 {
                    self.hashes.remove(&word(&self.young[i]));
                }
            }
        }
        std::mem::swap(&mut self.young, &mut self.spare);
        #[cfg(debug_assertions)]
        self.spare[..self.next].fill(Pair(usize::MAX, usize::MAX));
        self.survivors = evacuation.stats.copied;
        self.next = self.survivors;
        Ok(evacuation.stats)
    }

    pub(crate) fn allocation_range(&mut self) -> (usize, usize) {
        let range = self.young.as_mut_ptr_range();
        (
            range.start.wrapping_add(self.next).expose_provenance(),
            range.end.addr(),
        )
    }

    pub(crate) fn advance(&mut self, next: usize) {
        let (start, end) = self.allocation_range();
        assert!((start..=end).contains(&next) && next.is_multiple_of(STRIDE));
        self.next += (next - start) / STRIDE;
    }
}

enum Destination {
    Young(usize),
    Old(usize),
}
struct Evacuation {
    forward: Vec<usize>,
    work: Vec<Destination>,
    stats: Collection,
}

impl Evacuation {
    fn copy(&mut self, h: &mut ConsSpace, v: usize) -> usize {
        let Some(i) = h.nursery(v) else { return v };
        if self.forward[i] != 0 {
            return self.forward[i];
        }
        let target = if i < h.survivors {
            let j = h.free.pop().expect("preflight reserved old space");
            h.old[j] = h.young[i];
            h.occupied[j] = true;
            self.stats.promoted += 1;
            self.work.push(Destination::Old(j));
            word(&h.old[j])
        } else {
            let j = self.stats.copied;
            h.spare[j] = h.young[i];
            self.stats.copied += 1;
            self.work.push(Destination::Young(j));
            word(&h.spare[j])
        };
        self.forward[i] = target;
        if let Some(hash) = h.hashes.remove(&v) {
            h.hashes.insert(target, hash);
        }
        target
    }

    fn scan(&mut self, h: &mut ConsSpace, Pair(a, d): Pair) -> Pair {
        Pair(self.copy(h, a), self.copy(h, d))
    }
    fn scan_old(&mut self, h: &mut ConsSpace, i: usize) {
        let pair = self.scan(h, h.old[i]);
        h.old[i] = pair;
        let survivors = &h.spare[..self.stats.copied];
        if index(survivors, pair.0).is_some() || index(survivors, pair.1).is_some() {
            h.cards[i / PER_CARD].store(1, Ordering::Relaxed);
        }
    }
}
