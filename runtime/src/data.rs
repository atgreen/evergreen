//! Pinned bootstrap storage for simple vectors and immutable ratios.
//! The handle owner must outlive every native use of its words.
use crate::{abi::*, verify::header};

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Words([usize; 2]);

/// Pinned, private simple-vector storage for argument seven onward.
/// Only initialized elements are roots. The tagged pointer becomes
/// visible to managed code once the entire vector has been written.
#[derive(Default)]
pub(crate) struct ArgumentVector {
    storage: Vec<Words>,
    initialized: usize,
    start: usize,
}

impl ArgumentVector {
    pub fn begin(&mut self, len: usize) -> Result<(), std::collections::TryReserveError> {
        self.storage.clear();
        self.initialized = 0;
        self.start = 0;
        self.storage.try_reserve(1 + len.div_ceil(2))?;
        self.storage.push(Words([
            header(SIMPLE_VECTOR_LAYOUT, (len + 2) as u32).unwrap() as usize,
            len << 1,
        ]));
        Ok(())
    }

    pub fn push(&mut self, word: usize) {
        if self.initialized.is_multiple_of(2) {
            self.storage.push(Words([word, 0]));
        } else {
            self.storage.last_mut().unwrap().0[1] = word;
        }
        self.initialized += 1;
    }

    pub fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        self.storage
            .iter_mut()
            .skip(1)
            .flat_map(|pair| &mut pair.0)
            .take(self.initialized)
            .skip(self.start)
    }

    // After the entry takes ownership the vector is private again. Only
    // the undrained suffix represents roots, even across a moving poll.
    pub fn retain_rest(&mut self, skip: usize) {
        self.start = skip.min(self.initialized);
    }

    pub fn pop_rest(&mut self) -> Option<usize> {
        if self.initialized == self.start {
            return None;
        }
        self.initialized -= 1;
        Some(self.storage[1 + self.initialized / 2].0[self.initialized % 2])
    }

    pub fn tagged(&self) -> usize {
        assert_eq!(self.initialized << 1, self.storage[0].0[1]);
        self.storage.as_ptr().expose_provenance() + HEAP_TAG as usize
    }
}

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

/// Decode a tagged character for the bootstrap printer and FORMAT.
pub fn character_text(value: usize, escape: bool) -> Option<String> {
    if value & TAG_MASK as usize != CHARACTER_TAG as usize {
        return None;
    }
    let ch = char::from_u32(u32::try_from(value >> 4).ok()?)?;
    if !escape {
        return Some(ch.to_string());
    }
    let name = match ch {
        ' ' => "Space",
        '\n' => "Newline",
        '\t' => "Tab",
        '\r' => "Return",
        '\x0c' => "Page",
        '\x08' => "Backspace",
        '\x7f' => "Rubout",
        _ => return Some(format!("#\\{ch}")),
    };
    Some(format!("#\\{name}"))
}

/// Literal and generated strings contain a tagged length and packed Unicode
/// scalar values. No scanned references occur in the payload.
#[derive(Clone)]
pub(crate) struct PackedString(Box<[Words]>);

impl PackedString {
    pub fn bytes(&self) -> usize {
        size_of_val(&*self.0)
    }
    /// General CHARACTER arrays reserve enough room for any replacement.
    pub fn new(s: &str) -> Option<Self> {
        Self::pack::<32>(s, STRING_LAYOUT)
    }

    /// Compiled constants cannot be mutated. Pick the smallest width
    /// covering every scalar without introducing surrogate pairs.
    pub fn literal(s: &str) -> Option<Self> {
        match s.chars().max().unwrap_or_default() as u32 {
            0..=0xff => Self::pack::<8>(s, LATIN1_STRING_LAYOUT),
            0x100..=0xffff => Self::pack::<16>(s, BMP_STRING_LAYOUT),
            _ => Self::new(s),
        }
    }

    fn pack<const BITS: usize>(s: &str, layout: u32) -> Option<Self> {
        let len = s.chars().count();
        let per_word = 64 / BITS;
        let logical = u32::try_from(2 + len.div_ceil(per_word)).ok()?;
        let mut storage = vec![Words::default(); (logical as usize).div_ceil(2)].into_boxed_slice();
        storage[0] = Words([header(layout, logical).ok()? as usize, len << 1]);
        for (i, ch) in s.chars().enumerate() {
            let word = i / per_word;
            storage[1 + word / 2].0[word % 2] |= (ch as usize) << (BITS * (i % per_word));
        }
        Some(Self(storage))
    }

    pub fn tagged(&self) -> usize {
        self.0.as_ptr().expose_provenance() + HEAP_TAG as usize
    }

    pub fn text(&self) -> String {
        match self.0[0].0[0] as u32 {
            LATIN1_STRING_LAYOUT => self.unpack::<8>(),
            BMP_STRING_LAYOUT => self.unpack::<16>(),
            STRING_LAYOUT => self.unpack::<32>(),
            _ => unreachable!("invalid string layout"),
        }
    }

    fn unpack<const BITS: usize>(&self) -> String {
        let per_word = 64 / BITS;
        (0..self.0[0].0[1] >> 1)
            .map(|i| {
                let word = i / per_word;
                let bits = self.0[1 + word / 2].0[word % 2] >> (BITS * (i % per_word));
                char::from_u32((bits & ((1 << BITS) - 1)) as u32).unwrap()
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_string_layout_literals() {
        for (unit, layout, width) in [
            ("a", LATIN1_STRING_LAYOUT, 1),
            ("é", LATIN1_STRING_LAYOUT, 1),
            ("λ", BMP_STRING_LAYOUT, 2),
            ("😀", STRING_LAYOUT, 4),
        ] {
            for n in 1..=64 {
                let text = unit.repeat(n);
                let s = PackedString::literal(&text).unwrap();
                assert_eq!(s.bytes(), 16 + (n * width).next_multiple_of(16));
                assert_eq!(s.0[0].0[0] as u32, layout);
                assert_eq!(s.0[0].0[0] >> 32, 2 + (n * width).div_ceil(8));
                assert_eq!(s.0[0].0[1], n << 1);
                assert_eq!(s.text(), text);
            }
        }
        for text in ["", "abcdefg\0ÿ", "ÿĀ\u{ffff}", "aλ\u{10000}😀\u{10ffff}"] {
            assert_eq!(PackedString::literal(text).unwrap().text(), text);
        }
    }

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
