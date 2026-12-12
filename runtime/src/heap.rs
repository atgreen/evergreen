//! Fixed, single-owner cons allocation span for noncollecting bootstrap calls.
//! No references into this span may coexist with an active mutator.
use crate::abi::{ALIGNMENT, LIST_TAG};

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Pair(usize, usize);

const _: () = assert!(size_of::<Pair>() == ALIGNMENT as usize);

pub struct ConsSpace {
    pairs: Box<[Pair]>,
    next: usize,
}

impl ConsSpace {
    pub fn new(capacity: usize) -> Self {
        let mut pairs = vec![Pair::default(); capacity.checked_add(1).unwrap()].into_boxed_slice();
        let nil = pairs.as_ptr().addr() + LIST_TAG as usize;
        pairs[0] = Pair(nil, nil);
        Self { pairs, next: 1 }
    }

    pub fn nil(&self) -> usize {
        self.pairs.as_ptr().addr() + LIST_TAG as usize
    }

    pub fn cons(&mut self, car: usize, cdr: usize) -> Option<usize> {
        let pair = self.pairs.get_mut(self.next)?;
        *pair = Pair(car, cdr);
        self.next += 1;
        Some(std::ptr::from_mut(pair).addr() + LIST_TAG as usize)
    }

    pub fn fields(&self, value: usize) -> Option<(usize, usize)> {
        let offset = value.checked_sub(self.nil())?;
        if !offset.is_multiple_of(size_of::<Pair>()) {
            return None;
        }
        let &Pair(car, cdr) = self.pairs[..self.next].get(offset / size_of::<Pair>())?;
        Some((car, cdr))
    }

    pub(crate) fn allocation_range(&mut self) -> (usize, usize) {
        let range = self.pairs.as_mut_ptr_range();
        (
            range.start.wrapping_add(self.next).expose_provenance(),
            range.end.addr(),
        )
    }

    pub(crate) fn advance(&mut self, next: usize) {
        let (start, end) = self.allocation_range();
        assert!((start..=end).contains(&next) && next.is_multiple_of(size_of::<Pair>()));
        self.next += (next - start) / size_of::<Pair>();
    }
}
