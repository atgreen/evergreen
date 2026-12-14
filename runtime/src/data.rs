// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Pinned bootstrap storage for argument packets and immutable ratios.
//! The handle owner must outlive every native use of its words.
use crate::{abi::*, verify::header};

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
pub(crate) struct Words(pub(crate) [usize; 2]);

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

    pub fn remaining(&self) -> usize {
        self.initialized - self.start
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

/// # Safety
/// Heap-tagged inputs must reference live managed or pinned objects.
pub unsafe fn double_bits(value: usize) -> Option<u64> {
    if value & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let p = std::ptr::with_exposed_provenance::<u64>(value - HEAP_TAG as usize);
    if unsafe { p.read() } != header(DOUBLE_LAYOUT, 2).ok()? {
        return None;
    }
    Some(unsafe { p.add(1).read() })
}

pub(crate) fn character(value: usize) -> Option<char> {
    if value & TAG_MASK as usize != CHARACTER_TAG as usize {
        return None;
    }
    char::from_u32(u32::try_from(value >> 4).ok()?)
}

/// Decode a tagged character for the bootstrap printer and FORMAT.
pub fn character_text(value: usize, escape: bool) -> Option<String> {
    let ch = character(value)?;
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

/// Bit position of string lane I within its native word. Lane I starts at
/// payload byte I * BITS / 8 on either byte order, where compiled code
/// loads it with a native BITS-wide access.
const fn lane_shift<const BITS: usize>(i: usize) -> usize {
    let per_word = 64 / BITS;
    let lane = i % per_word;
    BITS * if cfg!(target_endian = "big") {
        per_word - 1 - lane
    } else {
        lane
    }
}

/// Literal and generated strings contain a tagged length and packed Unicode
/// scalar values. No scanned references occur in the payload.
#[derive(Clone)]
pub(crate) struct PackedString(pub(crate) crate::heap::storage::Storage<Words>);

impl PackedString {
    pub fn bytes(&self) -> usize {
        size_of_val(&*self.0)
    }
    /// General CHARACTER arrays reserve enough room for any replacement.
    pub fn new(s: &str) -> Option<Self> {
        Self::pack::<32>(s, STRING_LAYOUT)
    }

    pub fn filled(len: usize, ch: char) -> Option<Self> {
        let logical = u32::try_from(2 + len.div_ceil(2)).ok()?;
        let lane = ch as usize;
        let pair = lane | (lane << 32);
        let blocks = (logical as usize).div_ceil(2);
        let mut storage = Vec::new();
        storage.try_reserve_exact(blocks).ok()?;
        storage.push(Words([
            header(STRING_LAYOUT, logical).ok()? as usize,
            len << 1,
        ]));
        storage.resize(blocks, Words([pair; 2]));
        Some(Self(storage.into_boxed_slice().into()))
    }

    pub fn set(&mut self, index: usize, ch: char) -> Option<()> {
        if self.0[0].0[0] as u32 != STRING_LAYOUT || index >= self.0[0].0[1] >> 1 {
            return None;
        }
        let shift = lane_shift::<32>(index);
        let word = &mut self.0[1 + index / 4].0[index / 2 % 2];
        *word = (*word & !(0xffff_ffffusize << shift)) | ((ch as usize) << shift);
        Some(())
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
            storage[1 + word / 2].0[word % 2] |= (ch as usize) << lane_shift::<BITS>(i);
        }
        Some(Self(storage.into()))
    }

    pub fn tagged(&self) -> usize {
        self.0.as_ptr().expose_provenance() + HEAP_TAG as usize
    }

    pub fn text(&self) -> String {
        self.slice(0, self.0[0].0[1] >> 1).unwrap()
    }

    pub(crate) fn slice(&self, start: usize, count: usize) -> Option<String> {
        let end = start.checked_add(count)?;
        if end > self.0[0].0[1] >> 1 {
            return None;
        }
        Some(match self.0[0].0[0] as u32 {
            LATIN1_STRING_LAYOUT => self.unpack::<8>(start, end),
            BMP_STRING_LAYOUT => self.unpack::<16>(start, end),
            STRING_LAYOUT => self.unpack::<32>(start, end),
            _ => unreachable!("invalid string layout"),
        })
    }

    fn unpack<const BITS: usize>(&self, start: usize, end: usize) -> String {
        let per_word = 64 / BITS;
        (start..end)
            .map(|i| {
                let word = i / per_word;
                let bits = self.0[1 + word / 2].0[word % 2] >> lane_shift::<BITS>(i);
                char::from_u32((bits & ((1 << BITS) - 1)) as u32).unwrap()
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn real_order_preserves_exact_boundaries() {
        use Real::{Double, Rational, Single};
        use std::cmp::Ordering::{Equal, Greater, Less};
        for (lhs, rhs, expected) in [
            (
                Rational(16_777_217, 1),
                Single(16_777_216f32.to_bits()),
                Greater,
            ),
            (Rational(1, 10), Double(0.1f64.to_bits()), Less),
            (Rational(-1, 10), Double((-0.1f64).to_bits()), Greater),
            (Rational(1, 2), Single(0.5f32.to_bits()), Equal),
            (Rational(0, 1), Double((-0.0f64).to_bits()), Equal),
            (Rational(1, i64::MAX as i128), Double(1), Greater),
            (
                Rational(i64::MAX as i128, 1),
                Double(f64::MAX.to_bits()),
                Less,
            ),
            (Rational(-1, 3), Rational(-1, 2), Greater),
            (Double(1), Single(1), Less),
        ] {
            assert_eq!(lhs.compare(rhs), Some(expected));
            assert_eq!(rhs.compare(lhs), Some(expected.reverse()));
        }
        assert_eq!(Double(f64::NAN.to_bits()).compare(Rational(0, 1)), None);
    }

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

    /// Compiled code loads character I with a native WIDTH-byte load at
    /// payload offset I * WIDTH, so the packing must follow memory order.
    #[test]
    fn string_lanes_follow_memory_order() {
        for (text, width) in [
            ("abcdefghi\u{e9}", 1),
            ("a\u{3bb}cdef", 2),
            ("a\u{1f600}c", 4),
        ] {
            let s = PackedString::literal(text).unwrap();
            let payload = unsafe {
                std::slice::from_raw_parts(s.0.as_ptr().cast::<u8>().add(16), s.bytes() - 16)
            };
            for (i, ch) in text.chars().enumerate() {
                let lane = &payload[i * width..(i + 1) * width];
                match width {
                    1 => assert_eq!(lane, [ch as u8]),
                    2 => assert_eq!(lane, (ch as u16).to_ne_bytes()),
                    _ => assert_eq!(lane, (ch as u32).to_ne_bytes()),
                }
            }
        }
    }
}

/// Numeric value keys must not retain addresses of movable components.
#[derive(Clone, Copy, Hash, Eq, PartialEq)]
pub(crate) enum Real {
    Rational(i128, i128),
    Single(u32),
    Double(u64),
}

impl Real {
    pub(crate) fn compare(self, other: Self) -> Option<std::cmp::Ordering> {
        use std::cmp::Ordering;
        // Compare n/d with a binary significand times 2^e. The product
        // fits 116 bits. Align only when the leading bits coincide.
        fn mixed(n: i128, d: i128, f: f64) -> Option<Ordering> {
            let sign = f.partial_cmp(&0.0)?;
            if sign != n.cmp(&0) || n == 0 || f.is_infinite() {
                return (n.signum() as f64).partial_cmp(&f);
            }
            let raw = f.abs().to_bits();
            let exp = (raw >> 52) as i32;
            let frac = raw & ((1 << 52) - 1);
            let mantissa = if exp == 0 { frac } else { frac | (1 << 52) };
            let shift = exp.max(1) - 1075;
            let a = n.unsigned_abs();
            let b = d as u128 * mantissa as u128;
            let order = (a.ilog2() as i32)
                .cmp(&(b.ilog2() as i32 + shift))
                .then_with(|| (a << (-shift).max(0)).cmp(&(b << shift.max(0))));
            Some(if n < 0 { order.reverse() } else { order })
        }
        let float = |v: Self| f64::from_bits(v.widened(true));
        match (self, other) {
            (Self::Rational(a, b), Self::Rational(c, d)) => Some((a * d).cmp(&(b * c))),
            (Self::Rational(n, d), f) => mixed(n, d, float(f)),
            (f, Self::Rational(n, d)) => mixed(n, d, float(f)).map(Ordering::reverse),
            (a, b) => float(a).partial_cmp(&float(b)),
        }
    }

    /// # Safety
    /// The argument is a live tagged Lisp value.
    pub(crate) unsafe fn decode(v: usize) -> Option<Self> {
        if v as u32 == SINGLE_TAG {
            Some(Self::Single((v >> 32) as u32))
        } else if let Some((n, d)) = unsafe { rational_parts(v) } {
            Some(Self::Rational(n, d))
        } else {
            unsafe { double_bits(v) }.map(Self::Double)
        }
    }

    /// Same-width values are never converted through FP registers.
    pub(crate) fn widened(self, double: bool) -> u64 {
        match self {
            Self::Double(bits) => bits,
            Self::Single(bits) if !double => bits as u64,
            Self::Single(bits) => {
                let f = f32::from_bits(bits);
                if f.is_nan() {
                    ((bits as u64 >> 31) << 63) | (0x7ff << 52) | ((bits as u64 & 0x7fffff) << 29)
                } else {
                    (f as f64).to_bits()
                }
            }
            Self::Rational(n, d) => ratio_bits(n, d, double),
        }
    }
}

// The current exact components fit signed 64-bit numerator/denominator
// pairs. Every nonzero magnitude is normal in either float format. Scale
// the fraction to one significand and round only once, ties to even.
fn ratio_bits(n: i128, d: i128, double: bool) -> u64 {
    if n == 0 {
        return 0;
    }
    let (fraction, bias, sign) = if double {
        (52, 1023, 63)
    } else {
        (23, 127, 31)
    };
    let a = n.unsigned_abs();
    let b = d as u128;
    let mut exp = b.leading_zeros() as i32 - a.leading_zeros() as i32;
    if (a << (-exp).max(0)) < (b << exp.max(0)) {
        exp -= 1;
    }
    let shift = fraction - exp;
    let dividend = a << shift.max(0);
    let divisor = b << (-shift).max(0);
    let q = dividend / divisor;
    let twice = 2 * (dividend % divisor);
    let round = twice > divisor || (twice == divisor && q & 1 != 0);
    // The leading one supplies the last unit of exponent. A carry out
    // of the significand consequently increments the exponent too.
    let magnitude = (((exp + bias - 1) as u64) << fraction) + q as u64 + u64::from(round);
    ((n < 0) as u64) << sign | magnitude
}

/// # Safety
/// The argument and its fields are live tagged managed values.
pub(crate) unsafe fn complex_key(value: usize) -> Option<[Real; 2]> {
    if value & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let p = std::ptr::with_exposed_provenance::<usize>(value - HEAP_TAG as usize);
    if unsafe { p.read() } != header(COMPLEX_LAYOUT, 3).ok()? as usize {
        return None;
    }
    unsafe {
        Some([
            Real::decode(p.add(1).read())?,
            Real::decode(p.add(2).read())?,
        ])
    }
}
