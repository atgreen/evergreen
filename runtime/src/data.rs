//! Pinned bootstrap storage for simple vectors and immutable ratios.
//! The handle owner must outlive every native use of its words.
use crate::{abi::*, verify::header};

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Words([usize; 2]);

/// A mutable, one-dimensional vector of tagged words.
pub struct SimpleVector(Box<[Words]>);
impl SimpleVector {
    pub fn new(len: usize) -> Self {
        let logical = u32::try_from(len).unwrap().checked_add(2).unwrap();
        let mut storage = vec![Words::default(); 1 + len.div_ceil(2)].into_boxed_slice();
        storage[0] = Words([
            header(SIMPLE_VECTOR_LAYOUT, logical).unwrap() as usize,
            len << 1,
        ]);
        Self(storage)
    }
    pub fn set(&mut self, i: usize, word: usize) {
        assert!(i < self.0[0].0[1] >> 1);
        self.0[1 + i / 2].0[i % 2] = word;
    }
    pub fn tagged(&self) -> usize {
        self.0.as_ptr().expose_provenance() + HEAP_TAG as usize
    }
}

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Ratio {
    header: u64,
    numerator: i64,
    denominator: i64,
}

#[derive(Default)]
pub struct Numbers {
    blocks: Vec<Box<[Ratio]>>,
    used: usize,
}

impl Numbers {
    pub fn allocated_bytes(&self) -> usize {
        (self.blocks.len().saturating_sub(1) * 4096 + self.used) * size_of::<Ratio>()
    }

    /// Canonicalize over the bootstrap range. A larger number requires
    /// general bignum support and leaves through the numeric failure path.
    pub fn rational(&mut self, n: i128, d: i128) -> Option<usize> {
        if d <= 0 {
            return None;
        }
        let (mut a, mut b) = (n.unsigned_abs(), d as u128);
        while b != 0 {
            (a, b) = (b, a % b);
        }
        let n = i64::try_from(n / (a as i128)).ok()?;
        let d = i64::try_from(d / (a as i128)).ok()?;
        if d == 1 {
            return Some(n.checked_mul(2)? as usize);
        }
        if self
            .blocks
            .last()
            .is_none_or(|block| self.used == block.len())
        {
            self.blocks
                .push(vec![Ratio::default(); 4096].into_boxed_slice());
            self.used = 0;
        }
        let slot = &mut self.blocks.last_mut()?[self.used];
        self.used += 1;
        *slot = Ratio {
            header: header(RATIO_LAYOUT, 3).ok()?,
            numerator: n,
            denominator: d,
        };
        Some(std::ptr::from_mut(slot).expose_provenance() + HEAP_TAG as usize)
    }
}

/// # Safety
/// Every heap word must refer to a live, aligned EGCL object with a valid
/// header. A ratio object must retain its complete immutable payload.
pub unsafe fn rational_parts(v: usize) -> Option<(i128, i128)> {
    if v & 1 == 0 {
        return Some(((v as i64 >> 1) as i128, 1));
    }
    if v & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let p = std::ptr::with_exposed_provenance::<Ratio>(v - HEAP_TAG as usize);
    // Read only the header until the layout proves the payload size.
    if unsafe { p.cast::<u64>().read() } != header(RATIO_LAYOUT, 3).ok()? {
        return None;
    }
    let ratio = unsafe { p.read() };
    Some((ratio.numerator as i128, ratio.denominator as i128))
}

/// Literal and generated strings contain a tagged length and packed Unicode
/// scalar values. No scanned references occur in the payload.
#[derive(Clone)]
pub(crate) struct PackedString(Box<[Words]>);

impl PackedString {
    pub fn bytes(&self) -> usize {
        size_of_val(&*self.0)
    }
    pub fn new(s: &str) -> Option<Self> {
        let len = s.chars().count();
        let logical = u32::try_from(2 + len.div_ceil(2)).ok()?;
        let mut storage = vec![Words::default(); 1 + len.div_ceil(4)].into_boxed_slice();
        storage[0] = Words([header(STRING_LAYOUT, logical).ok()? as usize, len << 1]);
        for (i, ch) in s.chars().enumerate() {
            storage[1 + i / 4].0[i / 2 % 2] |= (ch as usize) << (32 * (i % 2));
        }
        Some(Self(storage))
    }

    pub fn tagged(&self) -> usize {
        self.0.as_ptr().expose_provenance() + HEAP_TAG as usize
    }

    pub fn text(&self) -> String {
        (0..self.0[0].0[1] >> 1)
            .map(|i| {
                let ch = (self.0[1 + i / 4].0[i / 2 % 2] >> (32 * (i % 2))) as u32;
                char::from_u32(ch).unwrap()
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_string_layout() {
        for unit in ["a", "é", "λ", "😀"] {
            for (n, bytes) in [(0, 16), (5, 48), (64, 272)] {
                let text = unit.repeat(n);
                let s = PackedString::new(&text).unwrap();
                assert_eq!(size_of_val(&*s.0), bytes);
                assert_eq!(s.0[0].0[1], n << 1);
                assert_eq!(s.text(), text);
            }
        }
    }
}
