// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Pinned bootstrap storage for argument packets and immutable ratios.
//! The handle owner must outlive every native use of its words.
use crate::{
    abi::*,
    bignum::{Int, Rat},
    heap::objects::Objects,
    verify::header,
};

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

/// Fixnums hold signed 63-bit values shifted left one.
pub const FIXNUM_MIN: i128 = -(1 << 62);
pub const FIXNUM_MAX: i128 = (1 << 62) - 1;

/// The value of a tagged fixnum word; None for any other object.
#[inline]
pub fn fixnum_value(word: usize) -> Option<i64> {
    (word & 1 == 0).then_some(word as i64 >> 1)
}

pub fn fixnum(n: i128) -> Option<usize> {
    (FIXNUM_MIN..=FIXNUM_MAX)
        .contains(&n)
        .then_some(((n as i64) << 1) as usize)
}

/// Tagged internal table hash for a tagged fixnum. Use the upper half
/// of the second product of the SplitMix64 mixer. Keep EMIT-FIXNUM-HASH
/// in sync so native lookups find entries created by the runtime.
#[inline]
pub fn fixnum_hash(key: usize) -> usize {
    debug_assert_eq!(key & 1, 0);
    let x = (key ^ (key >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    let y = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    ((y >> 32) + 1) << 1
}

/// # Safety
/// A heap-tagged word must reference a live object with a valid header.
unsafe fn heap_words(v: usize, layout: u32) -> Option<*const usize> {
    if v & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let p = std::ptr::with_exposed_provenance::<usize>(v - HEAP_TAG as usize);
    (unsafe { p.read() } as u32 == layout).then_some(p)
}

/// Decode a fixnum or bignum. A bignum stores its header, a tagged signed
/// limb count and then the magnitude, least significant limb first.
///
/// # Safety
/// Heap-tagged inputs must reference live managed or pinned objects.
pub unsafe fn integer(v: usize) -> Option<Int> {
    if v & 1 == 0 {
        return Some(Int::from_i128((v as i64 >> 1) as i128));
    }
    let p = unsafe { heap_words(v, BIGNUM_LAYOUT) }?;
    let count = unsafe { p.read() } >> SIZE_SHIFT;
    let signed = unsafe { p.add(1).read() } as isize >> 1;
    let n = signed.unsigned_abs();
    if count != n + 2 || n == 0 {
        return None;
    }
    let mag = (0..n)
        .map(|i| unsafe { p.add(2 + i).read() } as u64)
        .collect();
    Some(Int::new(signed < 0, mag))
}

/// The order of two integers, read in place. Decoding a bignum copies
/// its limbs, which costs far more than comparing them. None unless
/// both are fixnums or well-formed bignums.
///
/// # Safety
/// Heap-tagged inputs must reference live managed or pinned objects.
pub(crate) unsafe fn integer_order(l: usize, r: usize) -> Option<std::cmp::Ordering> {
    use std::cmp::Ordering::{Equal, Greater, Less};
    // Sign, least significant limb and limb count.
    let big = |v: usize| {
        let p = unsafe { heap_words(v, BIGNUM_LAYOUT) }?;
        let count = unsafe { p.read() } >> SIZE_SHIFT;
        let signed = unsafe { p.add(1).read() } as isize >> 1;
        let n = signed.unsigned_abs();
        // A zero top limb would make the count say nothing of the size.
        (count == n + 2 && n != 0 && unsafe { p.add(1 + n).read() } != 0)
            .then(|| (signed < 0, unsafe { p.add(2) }, n))
    };
    let mixed = |fixnum: usize, (negative, limbs, n): (bool, *const usize, usize)| {
        if n > 1 {
            // Two limbs are beyond every fixnum, so the sign decides.
            return if negative { Greater } else { Less };
        }
        let magnitude = unsafe { limbs.read() } as u64 as i128;
        ((fixnum as i64 >> 1) as i128).cmp(&if negative { -magnitude } else { magnitude })
    };
    Some(match (l & 1 == 0, r & 1 == 0) {
        (true, true) => (l as i64).cmp(&(r as i64)),
        (true, false) => mixed(l, big(r)?),
        (false, true) => mixed(r, big(l)?).reverse(),
        (false, false) => {
            let (a, b) = (big(l)?, big(r)?);
            if a.0 != b.0 {
                return Some(if a.0 { Less } else { Greater });
            }
            let mut order = a.2.cmp(&b.2);
            if order == Equal {
                for i in (0..a.2).rev() {
                    order = unsafe { a.1.add(i).read().cmp(&b.1.add(i).read()) };
                    if order != Equal {
                        break;
                    }
                }
            }
            if a.0 { order.reverse() } else { order }
        }
    })
}

/// Decode any exact rational: fixnum, bignum or ratio.
///
/// # Safety
/// Heap-tagged inputs and their fields must be live tagged objects.
pub unsafe fn exact(v: usize) -> Option<Rat> {
    if let Some(n) = unsafe { integer(v) } {
        return Some(Rat::integer(n));
    }
    let p = unsafe { heap_words(v, RATIO_LAYOUT) }?;
    if unsafe { p.read() } != header(RATIO_LAYOUT, 3).ok()? as usize {
        return None;
    }
    let (num, den) = unsafe { (integer(p.add(1).read())?, integer(p.add(2).read())?) };
    Some(Rat { num, den })
}

/// Borrow fixnum components of a live exact value without allocating limbs.
///
/// # Safety
/// The input must be a live tagged value.
pub(crate) unsafe fn small_parts(v: usize) -> Option<(i128, i128)> {
    let unpack = |word: usize| (word as i64 >> 1) as i128;
    if v & 1 == 0 {
        return Some((unpack(v), 1));
    }
    let p = unsafe { heap_words(v, RATIO_LAYOUT) }?;
    if unsafe { p.read() } != header(RATIO_LAYOUT, 3).ok()? as usize {
        return None;
    }
    let (n, d) = unsafe { (p.add(1).read(), p.add(2).read()) };
    ((n | d) & 1 == 0 && unpack(d) > 0).then(|| (unpack(n), unpack(d)))
}

/// Exact operands with no heap limbs. The products of two signed
/// 63-bit components and the sum of two such products fit in i128.
///
/// # Safety
/// Both operands must be live tagged values.
#[inline]
pub(crate) unsafe fn small_ratio_op(l: usize, r: usize, op: usize) -> Option<(usize, usize)> {
    let (a, b) = unsafe { small_parts(l) }?;
    let (c, d) = unsafe { small_parts(r) }?;
    let (mut num, mut den) = match op {
        0 => (a * d + b * c, b * d),
        1 => (a * d - b * c, b * d),
        2 if c != 0 => (a * d, b * c),
        5 => (a * c, b * d),
        _ => return None,
    };
    if den < 0 {
        num = -num;
        den = -den;
    }
    // Keep Euclid's loop and the two exact divisions at native width
    // when the intermediate products fit. The denominator is positive.
    if let (Ok(n), Ok(d)) = (i64::try_from(num), i64::try_from(den)) {
        let (mut x, mut y) = (n.unsigned_abs(), d as u64);
        while y != 0 {
            (x, y) = (y, x % y);
        }
        return Some((fixnum((n / x as i64) as i128)?, fixnum((d / x as i64) as i128)?));
    }
    let (mut x, mut y) = (num.abs(), den);
    while y != 0 {
        (x, y) = (y, x % y);
    }
    Some((fixnum(num / x)?, fixnum(den / x)?))
}

/// Numerator and denominator of an exact rational whose components fit
/// i128. Larger values are reported as None, as are non-rationals.
///
/// # Safety
/// Heap-tagged inputs and their fields must be live tagged objects.
pub unsafe fn rational_parts(v: usize) -> Option<(i128, i128)> {
    let r = unsafe { exact(v) }?;
    Some((r.num.to_i128()?, r.den.to_i128()?))
}

/// True for a heap bignum or ratio, whose identity is never its value.
///
/// # Safety
/// Heap-tagged inputs must reference live objects.
pub unsafe fn boxed_exact(v: usize) -> bool {
    unsafe { heap_words(v, BIGNUM_LAYOUT).is_some() || heap_words(v, RATIO_LAYOUT).is_some() }
}

/// Canonical integer: a fixnum when it fits, otherwise a fresh bignum.
pub(crate) fn integer_value(objects: &mut Objects, n: &Int) -> Option<usize> {
    if let Some(word) = n.to_i128().and_then(fixnum) {
        return Some(word);
    }
    objects.bignum(n)
}

/// The host can request pinned fixnum ratios for input arguments.
/// Arithmetic results live in the managed heap. These helpers never
/// collect, so fresh components stay valid throughout construction.
pub(crate) fn rational_value(objects: &mut Objects, pins: Option<&mut Numbers>, r: &Rat) -> Option<usize> {
    if r.is_integer() {
        return integer_value(objects, &r.num);
    }
    if let Some(numbers) = pins
        && let Some(num) = r.num.to_i128().and_then(fixnum)
        && let Some(den) = r.den.to_i128().and_then(fixnum)
    {
        return numbers.pinned(num, den);
    }
    let num = integer_value(objects, &r.num)?;
    let den = integer_value(objects, &r.den)?;
    objects.ratio(num, den)
}

/// The managed and pinned ratio layouts share this shape. Both
/// components are tagged canonical integers, fixnums in the arena.
#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
struct Ratio {
    header: u64,
    numerator: usize,
    denominator: usize,
}

/// Pinned, immortal storage for ratios of fixnums. The collector never
/// moves these, so native code may hold them across any poll.
#[derive(Default)]
pub struct Numbers {
    blocks: Vec<Box<[Ratio]>>,
    used: usize,
}

impl Numbers {
    pub fn allocated_bytes(&self) -> usize {
        (self.blocks.len().saturating_sub(1) * 4096 + self.used) * size_of::<Ratio>()
    }

    /// The canonical value of N/D when it is an integer or a ratio of
    /// fixnums. Other values need managed bignums and return None.
    pub fn rational(&mut self, n: i128, d: i128) -> Option<usize> {
        let r = Rat::new(Int::from_i128(n), Int::from_i128(d))?;
        let num = fixnum(r.num.to_i128()?)?;
        if r.is_integer() {
            return Some(num);
        }
        self.pinned(num, fixnum(r.den.to_i128()?)?)
    }

    fn pinned(&mut self, num: usize, den: usize) -> Option<usize> {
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
            numerator: num,
            denominator: den,
        };
        Some(std::ptr::from_mut(slot).expose_provenance() + HEAP_TAG as usize)
    }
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
    let code = ch as u32;
    let name = match code {
        0..=32 => CONTROL_NAMES[code as usize],
        127 => "Rubout",
        128..=160 => C1_NAMES[code as usize - 128],
        _ => return Some(format!("#\\{ch}")),
    };
    Some(format!("#\\{name}"))
}

/// Character names shared with CHAR-NAME in lisp/strings.lisp.
const CONTROL_NAMES: [&str; 33] = [
    "Nul", "Soh", "Stx", "Etx", "Eot", "Enq", "Ack", "Bel", "Backspace", "Tab", "Newline", "Vt",
    "Page", "Return", "So", "Si", "Dle", "Dc1", "Dc2", "Dc3", "Dc4", "Nak", "Syn", "Etb", "Can",
    "Em", "Sub", "Esc", "Fs", "Gs", "Rs", "Us", "Space",
];

const C1_NAMES: [&str; 33] = [
    "U80",
    "U81",
    "Break-Permitted",
    "No-Break-Permitted",
    "U84",
    "Next-Line",
    "Start-Selected-Area",
    "End-Selected-Area",
    "Character-Tabulation-Set",
    "Character-Tabulation-With-Justification",
    "Line-Tabulation-Set",
    "Partial-Line-Forward",
    "Partial-Line-Backward",
    "Reverse-Linefeed",
    "Single-Shift-Two",
    "Single-Shift-Three",
    "Device-Control-String",
    "Private-Use-One",
    "Private-Use-Two",
    "Set-Transmit-State",
    "Cancel-Character",
    "Message-Waiting",
    "Start-Guarded-Area",
    "End-Guarded-Area",
    "Start-String",
    "U99",
    "Single-Character-Introducer",
    "Control-Sequence-Introducer",
    "String-Terminator",
    "Operating-System-Command",
    "Privacy-Message",
    "Application-Program-Command",
    "NO-BREAK_SPACE",
];

/// Bit position of string lane I within its native word. Lane I starts at
/// payload byte I * BITS / 8 on either byte order, where compiled code
/// loads it with a native BITS-wide access.
pub(crate) const fn lane_shift<const BITS: usize>(i: usize) -> usize {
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

    pub(crate) fn symbol_name(s: &str) -> Option<Self> {
        if s.chars().all(|ch| ch <= '\u{ff}') {
            Self::pack::<8>(s, LATIN1_STRING_LAYOUT)
        } else {
            Self::new(s)
        }
    }

    pub fn filled(len: usize, ch: char) -> Option<Self> {
        let lane = ch as usize;
        Self::filled_words(len, STRING_LAYOUT, 2, lane | (lane << 32))
    }

    pub(crate) fn base(len: usize, byte: u8) -> Option<Self> {
        Self::filled_words(len, LATIN1_STRING_LAYOUT, 8, usize::from_ne_bytes([byte; 8]))
    }

    fn filled_words(len: usize, layout: u32, lanes: usize, pair: usize) -> Option<Self> {
        let logical = u32::try_from(2 + len.div_ceil(lanes)).ok()?;
        if logical & LITERAL_STRING_SIZE != 0 {
            return None;
        }
        let blocks = (logical as usize).div_ceil(2);
        let mut storage = Vec::new();
        storage.try_reserve_exact(blocks).ok()?;
        storage.push(Words([
            header(layout, logical).ok()? as usize,
            len << 1,
        ]));
        storage.resize(blocks, Words([pair; 2]));
        Some(Self(storage.into_boxed_slice().into()))
    }

    pub fn set(&mut self, index: usize, ch: char) -> Option<()> {
        let h = self.0[0].0[0];
        if (h >> SIZE_SHIFT) as u32 & LITERAL_STRING_SIZE != 0
            || index >= self.0[0].0[1] >> 1
        {
            return None;
        }
        if h as u32 == LATIN1_STRING_LAYOUT {
            let byte = u8::try_from(ch as u32).ok()?;
            let shift = lane_shift::<8>(index);
            let word = &mut self.0[1 + index / 16].0[index / 8 % 2];
            *word = (*word & !(0xffusize << shift)) | (usize::from(byte) << shift);
            return Some(());
        }
        if h as u32 != STRING_LAYOUT {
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
        let mut text = match s.chars().max().unwrap_or_default() as u32 {
            0..=0xff => Self::pack::<8>(s, LATIN1_STRING_LAYOUT),
            0x100..=0xffff => Self::pack::<16>(s, BMP_STRING_LAYOUT),
            _ => Self::new(s),
        }?;
        // Pool strings never enter the moving heap. Mark even wide literals
        // so native stores can reject them without consulting the owner map.
        text.0[0].0[0] |= (LITERAL_STRING_SIZE as usize) << SIZE_SHIFT;
        Some(text)
    }

    fn pack<const BITS: usize>(s: &str, layout: u32) -> Option<Self> {
        let len = s.chars().count();
        let per_word = 64 / BITS;
        let logical = u32::try_from(2 + len.div_ceil(per_word)).ok()?;
        if logical & LITERAL_STRING_SIZE != 0 {
            return None;
        }
        let mut storage = vec![Words::default(); (logical as usize).div_ceil(2)].into_boxed_slice();
        storage[0] = Words([header(layout, logical).ok()? as usize, len << 1]);
        // Equal byte and character counts prove ASCII. Fill complete blocks
        // without decoding UTF-8 or updating the same word twice.
        if BITS == 32 && len == s.len() {
            let pair = |a: u8, b: u8| {
                (usize::from(a) << lane_shift::<32>(0)) | (usize::from(b) << lane_shift::<32>(1))
            };
            let (blocks, tail) = s.as_bytes().as_chunks::<4>();
            for (out, &[a, b, c, d]) in storage[1..].iter_mut().zip(blocks) {
                *out = Words([pair(a, b), pair(c, d)]);
            }
            for (i, &byte) in tail.iter().enumerate() {
                storage[1 + blocks.len()].0[i / 2] |= usize::from(byte) << lane_shift::<32>(i);
            }
        } else {
            for (i, ch) in s.chars().enumerate() {
                let word = i / per_word;
                storage[1 + word / 2].0[word % 2] |= (ch as usize) << lane_shift::<BITS>(i);
            }
        }
        Some(Self(storage.into()))
    }

    pub fn tagged(&self) -> usize {
        self.0.as_ptr().expose_provenance() + HEAP_TAG as usize
    }

    pub fn text(&self) -> String {
        string_text(&self.0)
    }
}

/// The whole text of a packed string, wherever its words live.
pub(crate) fn string_text(words: &[Words]) -> String {
    string_slice(words, 0, words[0].0[1] >> 1).unwrap()
}

pub(crate) fn string_slice(words: &[Words], start: usize, count: usize) -> Option<String> {
    let end = start.checked_add(count)?;
    if end > words[0].0[1] >> 1 {
        return None;
    }
    Some(match words[0].0[0] as u32 {
        LATIN1_STRING_LAYOUT => unpack::<8>(words, start, end),
        BMP_STRING_LAYOUT => unpack::<16>(words, start, end),
        STRING_LAYOUT => unpack::<32>(words, start, end),
        _ => unreachable!("invalid string layout"),
    })
}

fn unpack<const BITS: usize>(words: &[Words], start: usize, end: usize) -> String {
    let per_word = 64 / BITS;
    (start..end)
        .map(|i| {
            let word = i / per_word;
            let bits = words[1 + word / 2].0[word % 2] >> lane_shift::<BITS>(i);
            char::from_u32((bits & ((1 << BITS) - 1)) as u32).unwrap()
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mixed_arithmetic_keeps_order_precision_and_rounding() {
        let storage = Words([
            header(DOUBLE_LAYOUT, 2).unwrap() as usize,
            2.5f64.to_bits() as usize,
        ]);
        let double = storage.0.as_ptr().expose_provenance() + HEAP_TAG as usize;
        let single = ((2.5f32.to_bits() as usize) << 32) | SINGLE_TAG as usize;
        for (peer, wide, limit) in [(single, false, 1i128 << 24), (double, true, 1i128 << 53)] {
            for n in [
                0,
                1,
                -1,
                limit,
                -limit,
                limit + 1,
                -limit - 1,
                limit + 3,
                FIXNUM_MIN,
                FIXNUM_MAX,
            ] {
                let word = fixnum(n).unwrap();
                for (l, r) in [(word, peer), (peer, word)] {
                    // SAFETY: STORAGE is live and aligned throughout the test.
                    let (x, y) = unsafe { Real::decode_pair(l, r) }.unwrap();
                    for (v, raw) in [(x, l), (y, r)] {
                        let expected = unsafe { Real::decode(raw) }.unwrap().widened(wide);
                        assert_eq!(v.widened(wide), expected);
                        assert_eq!(
                            matches!(v, Real::Rational(_)),
                            raw == word && n.abs() > limit
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn mixed_comparisons_match_exact_decoding() {
        for f in [
            -0.0,
            0.0,
            0.5,
            -1.5,
            16_777_216.0,
            -16_777_216.0,
            9_007_199_254_740_992.0,
            -9_007_199_254_740_992.0,
            f32::from_bits(1) as f64,
            f64::from_bits(1),
            f64::INFINITY,
            f64::NEG_INFINITY,
            f64::NAN,
        ] {
            let storage = Words([
                header(DOUBLE_LAYOUT, 2).unwrap() as usize,
                f.to_bits() as usize,
            ]);
            let double = storage.0.as_ptr().expose_provenance() + HEAP_TAG as usize;
            let single = (((f as f32).to_bits() as usize) << 32) | SINGLE_TAG as usize;
            for (peer, limit) in [(single, 1i128 << 24), (double, 1i128 << 53)] {
                for n in [
                    0,
                    1,
                    -1,
                    limit,
                    -limit,
                    limit + 1,
                    -limit - 1,
                    FIXNUM_MIN,
                    FIXNUM_MAX,
                ] {
                    let word = fixnum(n).unwrap();
                    for (l, r) in [(word, peer), (peer, word)] {
                        // SAFETY: the boxed double is live and aligned for both decoders.
                        let (x, y) = unsafe { Real::decode_pair(l, r) }.unwrap();
                        let exact =
                            unsafe { Real::decode(l).unwrap().compare(&Real::decode(r).unwrap()) };
                        assert_eq!(x.compare(&y), exact, "integer {n}, float {f}");
                    }
                }
            }
        }
    }

    #[test]
    fn real_order_preserves_exact_boundaries() {
        use Real::{Double, Single};
        use std::cmp::Ordering::{Equal, Greater, Less};
        #[allow(non_snake_case)]
        let Rational = |n: i128, d: i128| {
            Real::Rational(Rat::new(Int::from_i128(n), Int::from_i128(d)).unwrap())
        };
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
            assert_eq!(lhs.compare(&rhs), Some(expected));
            assert_eq!(rhs.compare(&lhs), Some(expected.reverse()));
        }
        assert_eq!(Double(f64::NAN.to_bits()).compare(&Rational(0, 1)), None);
    }

    #[test]
    fn small_ratios_reduce_before_checking_result_width() {
        let mut numbers = Numbers::default();
        let a = numbers.rational(FIXNUM_MAX, 2).unwrap();
        let b = numbers.rational(2, FIXNUM_MAX).unwrap();
        let low = numbers.rational(FIXNUM_MIN, 3).unwrap();
        let one = fixnum(1).unwrap();
        let two = fixnum(2).unwrap();
        // Valid pinned operands stay live for every operation below.
        unsafe {
            assert_eq!(small_ratio_op(a, b, 5), Some((one, one)));
            assert_eq!(small_ratio_op(a, a, 2), Some((one, one)));
            assert_eq!(small_ratio_op(a, a, 1), Some((0, one)));
            // The unreduced numerator is i64::MIN. Its absolute value
            // is unsigned and the reduced result needs a bignum.
            assert_eq!(small_ratio_op(low, two, 5), None);
            assert_eq!(small_ratio_op(low, low, 2), Some((one, one)));
            assert_eq!(small_ratio_op(one, 0, 2), None);
        }
    }

    #[test]
    fn pinned_ratios_share_the_managed_layout() {
        let mut numbers = Numbers::default();
        let third = numbers.rational(-2, 6).unwrap();
        let r = unsafe { exact(third) }.unwrap();
        assert_eq!((r.num.to_i128(), r.den.to_i128()), (Some(-1), Some(3)));
        assert!(unsafe { boxed_exact(third) });
        assert_eq!(numbers.rational(8, 4), fixnum(2));
        // Components beyond the fixnum range need managed bignums.
        assert_eq!(numbers.rational(FIXNUM_MAX + 1, 3), None);
        assert_eq!(numbers.rational(1, 0), None);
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
                let mut s = PackedString::literal(&text).unwrap();
                assert_eq!(s.set(0, 'x'), None);
                assert_eq!(s.bytes(), 16 + (n * width).next_multiple_of(16));
                assert_eq!(s.0[0].0[0] as u32, layout);
                assert_eq!(
                    s.0[0].0[0] >> 32,
                    LITERAL_STRING_SIZE as usize | (2 + (n * width).div_ceil(8))
                );
                assert_eq!(s.0[0].0[1], n << 1);
                assert_eq!(s.text(), text);
            }
        }
        for text in ["", "abcdefg\0ÿ", "ÿĀ\u{ffff}", "aλ\u{10000}😀\u{10ffff}"] {
            assert_eq!(PackedString::literal(text).unwrap().text(), text);
        }
    }

    #[test]
    fn mutable_latin1_layout_and_checked_stores() {
        for n in 0usize..=65 {
            let mut s = PackedString::base(n, 255).unwrap();
            assert_eq!(s.bytes(), 16 + n.next_multiple_of(16));
            assert_eq!(s.0[0].0[0] as u32, LATIN1_STRING_LAYOUT);
            assert_eq!(s.text(), "ÿ".repeat(n));
            for i in 0..n {
                assert_eq!(s.set(i, 'Ā'), None);
                s.set(i, (i as u8) as char).unwrap();
            }
            assert_eq!(s.set(n, 'a'), None);
            assert_eq!(s.text().into_bytes(), (0..n as u8).collect::<Vec<_>>());
        }
    }

    #[test]
    fn ascii_blocks_preserve_character_order_and_wide_stores() {
        let ascii: String = (0..=127u8).map(char::from).collect();
        for len in 0..=ascii.len() {
            let text = &ascii[..len];
            let mut packed = PackedString::new(text).unwrap();
            assert_eq!(packed.text(), text);
            if len > 0 {
                packed.set(len - 1, '😀').unwrap();
                assert_eq!(packed.text(), format!("{}😀", &text[..len - 1]));
            }
            let mixed = format!("{text}λ");
            assert_eq!(PackedString::new(&mixed).unwrap().text(), mixed);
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
#[derive(Clone, Hash, Eq, PartialEq)]
pub(crate) enum Real {
    Rational(Rat),
    Single(u32),
    Double(u64),
}

impl Real {
    pub(crate) fn compare(&self, other: &Self) -> Option<std::cmp::Ordering> {
        use std::cmp::Ordering;
        // A finite float is an exact dyadic rational. Compare exactly so
        // that no rounding of a large integer or ratio can affect order.
        fn mixed(r: &Rat, f: f64) -> Option<Ordering> {
            if f.is_nan() {
                return None;
            }
            if f.is_infinite() {
                return Some(if f > 0.0 { Ordering::Less } else { Ordering::Greater });
            }
            Some(r.cmp_value(&Rat::from_float_bits(f.to_bits(), true)?))
        }
        let float = |v: &Self| f64::from_bits(v.widened(true));
        match (self, other) {
            (Self::Rational(a), Self::Rational(b)) => Some(a.cmp_value(b)),
            (Self::Rational(r), f) => mixed(r, float(f)),
            (f, Self::Rational(r)) => mixed(r, float(f)).map(Ordering::reverse),
            (a, b) => float(a).partial_cmp(&float(b)),
        }
    }

    /// Decode two reals for arithmetic or comparison. A fixnum can use
    /// its peer's float format only when conversion is exact. Outside
    /// that range keep the rational to preserve the exact ordering.
    ///
    /// # Safety
    /// Both arguments are live tagged Lisp values.
    pub(crate) unsafe fn decode_pair(l: usize, r: usize) -> Option<(Self, Self)> {
        let swap = l & 1 == 0;
        let (first, second) = if swap { (r, l) } else { (l, r) };
        let x = unsafe { Self::decode(first) }?;
        let y = if second & 1 == 0 {
            let n = second as i64 >> 1;
            match x {
                Self::Single(_) if n.unsigned_abs() <= 1 << f32::MANTISSA_DIGITS => {
                    Self::Single((n as f32).to_bits())
                }
                Self::Double(_) if n.unsigned_abs() <= 1 << f64::MANTISSA_DIGITS => {
                    Self::Double((n as f64).to_bits())
                }
                _ => unsafe { Self::decode(second) }?,
            }
        } else {
            unsafe { Self::decode(second) }?
        };
        Some(if swap { (y, x) } else { (x, y) })
    }

    /// # Safety
    /// The argument is a live tagged Lisp value.
    pub(crate) unsafe fn decode(v: usize) -> Option<Self> {
        if v as u32 == SINGLE_TAG {
            Some(Self::Single((v >> 32) as u32))
        } else if let Some(r) = unsafe { exact(v) } {
            Some(Self::Rational(r))
        } else {
            unsafe { double_bits(v) }.map(Self::Double)
        }
    }

    /// Same-width values are never converted through FP registers.
    /// Exact values round once and may overflow to an infinity.
    pub(crate) fn widened(&self, double: bool) -> u64 {
        match self {
            Self::Double(bits) => *bits,
            Self::Single(bits) if !double => *bits as u64,
            Self::Single(bits) => {
                let f = f32::from_bits(*bits);
                if f.is_nan() {
                    ((*bits as u64 >> 31) << 63) | (0x7ff << 52) | ((*bits as u64 & 0x7fffff) << 29)
                } else {
                    (f as f64).to_bits()
                }
            }
            Self::Rational(r) => r.to_float_bits(double),
        }
    }
}

/// Borrow the two tagged components without converting their numeric formats.
///
/// # Safety
/// Heap-tagged inputs and their fields must remain live through use of both results.
pub unsafe fn complex_parts(value: usize) -> Option<[usize; 2]> {
    let p = unsafe { heap_words(value, COMPLEX_LAYOUT) }?;
    if unsafe { p.read() } != header(COMPLEX_LAYOUT, 3).ok()? as usize {
        return None;
    }
    Some(unsafe { [p.add(1).read(), p.add(2).read()] })
}

/// # Safety
/// The argument and its fields are live tagged managed values.
pub(crate) unsafe fn complex_key(value: usize) -> Option<[Real; 2]> {
    let [real, imag] = unsafe { complex_parts(value) }?;
    unsafe { Some([Real::decode(real)?, Real::decode(imag)?]) }
}
