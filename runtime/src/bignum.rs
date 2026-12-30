// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Arbitrary-precision integers and exact rationals for the noncollecting
//! arithmetic helpers. Values live in Rust memory while a helper runs and
//! become Lisp objects only through the canonicalizing constructors in
//! `data`. Limb algorithms adapted from Evergreen crates/egcl-rt/src/bignum.rs.
use std::cmp::Ordering;

/// Sign and little-endian magnitude. Zero has an empty magnitude and is
/// never negative, so derived equality and hashing follow numeric value.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct Int {
    pub neg: bool,
    pub mag: Vec<u64>,
}

fn trim(mut m: Vec<u64>) -> Vec<u64> {
    while m.last() == Some(&0) {
        m.pop();
    }
    m
}

fn mag_cmp(a: &[u64], b: &[u64]) -> Ordering {
    a.len()
        .cmp(&b.len())
        .then_with(|| a.iter().rev().cmp(b.iter().rev()))
}

fn mag_add(a: &[u64], b: &[u64]) -> Vec<u64> {
    let (a, b) = if a.len() < b.len() { (b, a) } else { (a, b) };
    let mut out = Vec::with_capacity(a.len() + 1);
    let mut carry = false;
    for (i, &x) in a.iter().enumerate() {
        let (s, c1) = x.overflowing_add(b.get(i).copied().unwrap_or(0));
        let (s, c2) = s.overflowing_add(carry as u64);
        out.push(s);
        carry = c1 || c2;
    }
    if carry {
        out.push(1);
    }
    out
}

/// `a - b`, requiring `a >= b`.
fn mag_sub(a: &[u64], b: &[u64]) -> Vec<u64> {
    let mut out = Vec::with_capacity(a.len());
    let mut borrow = false;
    for (i, &x) in a.iter().enumerate() {
        let (d, b1) = x.overflowing_sub(b.get(i).copied().unwrap_or(0));
        let (d, b2) = d.overflowing_sub(borrow as u64);
        out.push(d);
        borrow = b1 || b2;
    }
    debug_assert!(!borrow);
    trim(out)
}

fn mag_mul(a: &[u64], b: &[u64]) -> Vec<u64> {
    if a.is_empty() || b.is_empty() {
        return Vec::new();
    }
    let mut out = vec![0u64; a.len() + b.len()];
    for (i, &x) in a.iter().enumerate() {
        let mut carry = 0u128;
        for (j, &y) in b.iter().enumerate() {
            let cur = out[i + j] as u128 + x as u128 * y as u128 + carry;
            out[i + j] = cur as u64;
            carry = cur >> 64;
        }
        out[i + b.len()] = carry as u64;
    }
    trim(out)
}

/// Shift `m` left by `shift` (< 64) bits into exactly `len` limbs.
fn shl_exact(m: &[u64], shift: u32, len: usize) -> Vec<u64> {
    let mut out = vec![0u64; len];
    let mut carry = 0u64;
    for (i, &limb) in m.iter().enumerate() {
        out[i] = (limb << shift) | carry;
        carry = if shift == 0 { 0 } else { limb >> (64 - shift) };
    }
    if m.len() < len {
        out[m.len()] = carry;
    }
    out
}

fn mag_shl(m: &[u64], shift: usize) -> Vec<u64> {
    if m.is_empty() {
        return Vec::new();
    }
    // One allocation: the zero limbs, then the shifted magnitude.
    let (words, bits) = (shift / 64, (shift % 64) as u32);
    let mut out = vec![0; words + m.len() + 1];
    let mut carry = 0u64;
    for (i, &limb) in m.iter().enumerate() {
        out[words + i] = (limb << bits) | carry;
        carry = if bits == 0 { 0 } else { limb >> (64 - bits) };
    }
    out[words + m.len()] = carry;
    trim(out)
}

/// Truncating right shift of a magnitude.
fn mag_shr(m: &[u64], shift: usize) -> Vec<u64> {
    let words = shift / 64;
    if words >= m.len() {
        return Vec::new();
    }
    let bits = (shift % 64) as u32;
    let src = &m[words..];
    let mut out = vec![0u64; src.len()];
    for i in 0..src.len() {
        let high = if bits == 0 {
            0
        } else {
            src.get(i + 1).copied().unwrap_or(0) << (64 - bits)
        };
        out[i] = (src[i] >> bits) | high;
    }
    trim(out)
}

fn bit_length(m: &[u64]) -> usize {
    m.last()
        .map_or(0, |top| 64 * m.len() - top.leading_zeros() as usize)
}

/// A one-limb divisor with its reciprocal, so that each step of a long
/// division multiplies instead of calling the 128-by-64-bit divide.
/// This is the multiply-high idea of Hacker's Delight chapter 10 in the
/// two-word form of Moller and Granlund, "Improved division by
/// invariant integers" (2011).
struct LimbDivisor {
    /// The divisor shifted left until its top bit is set.
    d: u64,
    shift: u32,
    /// floor((2^128 - 1) / d) - 2^64.
    v: u64,
}

impl LimbDivisor {
    fn new(divisor: u64) -> Self {
        debug_assert!(divisor != 0);
        let shift = divisor.leading_zeros();
        let d = divisor << shift;
        let v = ((((!d) as u128) << 64) | u64::MAX as u128) / d as u128;
        Self { d, shift, v: v as u64 }
    }

    /// Divide the two-limb value (HIGH, LOW) by the normalized divisor.
    /// HIGH must be below it, so the quotient fits one limb.
    #[inline]
    fn divide(&self, high: u64, low: u64) -> (u64, u64) {
        debug_assert!(high < self.d);
        let product = (self.v as u128 * high as u128)
            .wrapping_add(((high as u128 + 1) << 64) | low as u128);
        let mut q = (product >> 64) as u64;
        let mut r = low.wrapping_sub(q.wrapping_mul(self.d));
        if r > product as u64 {
            q = q.wrapping_sub(1);
            r = r.wrapping_add(self.d);
        }
        if r >= self.d {
            q += 1;
            r -= self.d;
        }
        (q, r)
    }
}

/// Divide by one nonzero limb: (quotient, remainder).
fn mag_divrem_limb(a: &[u64], d: u64) -> (Vec<u64>, u64) {
    let divisor = LimbDivisor::new(d);
    // Shifting the dividend as far as the divisor keeps the quotient.
    let u = shl_exact(a, divisor.shift, a.len() + 1);
    let mut q = vec![0u64; u.len()];
    let mut rem = 0u64;
    for i in (0..u.len()).rev() {
        (q[i], rem) = divisor.divide(rem, u[i]);
    }
    (trim(q), rem >> divisor.shift)
}

/// Truncating division of magnitudes with a nonzero, trimmed divisor.
/// Knuth TAOCP 4.3.1 Algorithm D, one limb per step.
fn mag_divrem(a: &[u64], b: &[u64]) -> (Vec<u64>, Vec<u64>) {
    if mag_cmp(a, b) == Ordering::Less {
        return (Vec::new(), a.to_vec());
    }
    let n = b.len();
    if n == 1 {
        let (q, r) = mag_divrem_limb(a, b[0]);
        return (q, trim(vec![r]));
    }
    // D1. Normalize so the divisor's top limb has its high bit set.
    let shift = b[n - 1].leading_zeros();
    let v = shl_exact(b, shift, n);
    let mut u = shl_exact(a, shift, a.len() + 1);
    let m = a.len() - n;
    let mut q = vec![0u64; m + 1];
    const BASE: u128 = 1 << 64;
    let leading = LimbDivisor::new(v[n - 1]);
    for j in (0..=m).rev() {
        // D3. Estimate the quotient limb from the top two limbs. The top
        // limb never exceeds the divisor's, and only equality can give
        // an estimate of BASE or more.
        let (mut qhat, mut rhat) = if u[j + n] < v[n - 1] {
            let (q, r) = leading.divide(u[j + n], u[j + n - 1]);
            (q as u128, r as u128)
        } else {
            let top = ((u[j + n] as u128) << 64) | u[j + n - 1] as u128;
            (top / v[n - 1] as u128, top % v[n - 1] as u128)
        };
        while qhat >= BASE || qhat * v[n - 2] as u128 > (rhat << 64) | u[j + n - 2] as u128 {
            qhat -= 1;
            rhat += v[n - 1] as u128;
            if rhat >= BASE {
                break;
            }
        }
        // D4. Multiply and subtract.
        let mut borrow = 0u64;
        let mut carry = 0u128;
        for i in 0..n {
            let product = qhat * v[i] as u128 + carry;
            carry = product >> 64;
            let (d, b1) = u[i + j].overflowing_sub(product as u64);
            let (d, b2) = d.overflowing_sub(borrow);
            u[i + j] = d;
            borrow = b1 as u64 + b2 as u64;
        }
        let (d, b1) = u[j + n].overflowing_sub(carry as u64);
        let (d, b2) = d.overflowing_sub(borrow);
        u[j + n] = d;
        // D5/D6. The estimate was one too large: add the divisor back.
        if b1 || b2 {
            qhat -= 1;
            let mut carry = false;
            for i in 0..n {
                let (s, c1) = u[i + j].overflowing_add(v[i]);
                let (s, c2) = s.overflowing_add(carry as u64);
                u[i + j] = s;
                carry = c1 || c2;
            }
            u[j + n] = u[j + n].wrapping_add(carry as u64);
        }
        q[j] = qhat as u64;
    }
    // D8. Undo the normalizing shift on the remainder.
    (trim(q), mag_shr(&u[..n], shift as usize))
}

/// Two's-complement limbs of `x`, sign-extended to `len` limbs.
fn twos(x: &Int, len: usize) -> Vec<u64> {
    let mut v = x.mag.clone();
    v.resize(len, 0);
    if x.neg {
        let mut carry = true;
        for w in &mut v {
            let (y, c) = (!*w).overflowing_add(carry as u64);
            *w = y;
            carry = c;
        }
    }
    v
}

fn from_twos(mut v: Vec<u64>) -> Int {
    let neg = v.last().is_some_and(|w| w >> 63 != 0);
    if neg {
        let mut carry = true;
        for w in &mut v {
            let (y, c) = (!*w).overflowing_add(carry as u64);
            *w = y;
            carry = c;
        }
    }
    Int::new(neg, v)
}

/// GCD of two machine words by shifts and subtraction (Stein's
/// algorithm, with Hacker's Delight 5-4 for the trailing zeros).
pub fn binary_gcd(mut a: u64, mut b: u64) -> u64 {
    if a == 0 || b == 0 {
        return a | b;
    }
    let shift = (a | b).trailing_zeros();
    a >>= a.trailing_zeros();
    loop {
        b >>= b.trailing_zeros();
        if a > b {
            std::mem::swap(&mut a, &mut b);
        }
        b -= a;
        if b == 0 {
            return a << shift;
        }
    }
}

/// Divide machine integers as `Int::divide` does, without allocating.
/// `b` is nonzero. Fixnum operands cannot overflow i128.
pub fn divide_small(a: i128, b: i128, mode: Round) -> (i128, i128) {
    let (mut q, mut r) = (a / b, a % b);
    let away = match mode {
        Round::Truncate => false,
        Round::Floor => r != 0 && (r < 0) != (b < 0),
        Round::Ceiling => r != 0 && (r < 0) == (b < 0),
        Round::Nearest => {
            let (twice, d) = (2 * r.unsigned_abs(), b.unsigned_abs());
            twice > d || (twice == d && q & 1 != 0)
        }
    };
    if away {
        // Step the quotient away from zero in the direction of a/b.
        if (a < 0) == (b < 0) {
            q += 1;
            r -= b;
        } else {
            q -= 1;
            r += b;
        }
    }
    (q, r)
}

/// Rounding for the CL integer division family.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Round {
    Floor,
    Ceiling,
    Truncate,
    Nearest,
}

impl Int {
    pub fn new(neg: bool, mag: Vec<u64>) -> Self {
        let mag = trim(mag);
        Self {
            neg: neg && !mag.is_empty(),
            mag,
        }
    }

    pub fn zero() -> Self {
        Self::default()
    }

    pub fn from_i128(n: i128) -> Self {
        let m = n.unsigned_abs();
        Self::new(n < 0, vec![m as u64, (m >> 64) as u64])
    }

    pub fn to_i128(&self) -> Option<i128> {
        if self.mag.len() > 2 {
            return None;
        }
        let m = self.mag.first().copied().unwrap_or(0) as u128
            | (self.mag.get(1).copied().unwrap_or(0) as u128) << 64;
        if self.neg {
            0i128.checked_sub_unsigned(m)
        } else {
            i128::try_from(m).ok()
        }
    }

    pub fn is_zero(&self) -> bool {
        self.mag.is_empty()
    }

    pub fn is_one(&self) -> bool {
        !self.neg && self.mag == [1]
    }

    pub fn negate(&self) -> Self {
        Self::new(!self.neg, self.mag.clone())
    }

    pub fn abs(&self) -> Self {
        Self::new(false, self.mag.clone())
    }

    pub fn add(&self, other: &Self) -> Self {
        if self.neg == other.neg {
            return Self::new(self.neg, mag_add(&self.mag, &other.mag));
        }
        match mag_cmp(&self.mag, &other.mag) {
            Ordering::Equal => Self::zero(),
            Ordering::Greater => Self::new(self.neg, mag_sub(&self.mag, &other.mag)),
            Ordering::Less => Self::new(other.neg, mag_sub(&other.mag, &self.mag)),
        }
    }

    pub fn sub(&self, other: &Self) -> Self {
        self.add(&other.negate())
    }

    pub fn mul(&self, other: &Self) -> Self {
        Self::new(self.neg != other.neg, mag_mul(&self.mag, &other.mag))
    }

    /// Truncating division. The remainder takes the dividend's sign.
    pub fn divrem(&self, other: &Self) -> Option<(Self, Self)> {
        if other.is_zero() {
            return None;
        }
        let (q, r) = mag_divrem(&self.mag, &other.mag);
        Some((Self::new(self.neg != other.neg, q), Self::new(self.neg, r)))
    }

    /// Quotient and remainder, `self = q * other + r`, rounded by `mode`.
    pub fn divide(&self, other: &Self, mode: Round) -> Option<(Self, Self)> {
        let (q, r) = self.divrem(other)?;
        if r.is_zero() {
            return Some((q, r));
        }
        let negative = self.neg != other.neg;
        let away = match mode {
            Round::Truncate => false,
            Round::Floor => negative,
            Round::Ceiling => !negative,
            Round::Nearest => match mag_cmp(&mag_shl(&r.mag, 1), &other.mag) {
                Ordering::Less => false,
                Ordering::Greater => true,
                Ordering::Equal => q.mag.first().is_some_and(|w| w & 1 != 0),
            },
        };
        if !away {
            return Some((q, r));
        }
        let one = Self::from_i128(if negative { -1 } else { 1 });
        Some((q.add(&one), r.sub(&other.mul(&one))))
    }

    pub fn gcd(&self, other: &Self) -> Self {
        let (mut a, mut b) = (self.mag.clone(), other.mag.clone());
        while !b.is_empty() {
            let r = mag_divrem(&a, &b).1;
            a = b;
            b = r;
        }
        Self::new(false, a)
    }

    /// Arithmetic shift: left for positive counts, floor division otherwise.
    pub fn ash(&self, count: i64) -> Self {
        if count >= 0 {
            return Self::new(self.neg, mag_shl(&self.mag, count as usize));
        }
        let shift = count.unsigned_abs() as usize;
        let q = Self::new(self.neg, mag_shr(&self.mag, shift));
        // Truncation rounds a negative toward zero. Floor needs one more
        // step down whenever any discarded bit was set.
        let lost = self.neg
            && (shift >= bit_length(&self.mag)
                || self.mag[..shift / 64].iter().any(|&w| w != 0)
                || self.mag[shift / 64] & ((1u64 << (shift % 64)) - 1) != 0);
        if lost {
            q.sub(&Self::from_i128(1))
        } else {
            q
        }
    }

    /// LOGAND, LOGIOR and LOGXOR over infinite two's-complement forms.
    pub fn bitop(&self, other: &Self, op: fn(u64, u64) -> u64) -> Self {
        let len = self.mag.len().max(other.mag.len()) + 1;
        let (a, b) = (twos(self, len), twos(other, len));
        from_twos(a.iter().zip(&b).map(|(&x, &y)| op(x, y)).collect())
    }

    /// INTEGER-LENGTH: bits needed in two's complement, excluding sign.
    pub fn integer_length(&self) -> usize {
        if self.neg {
            bit_length(&self.abs().sub(&Self::from_i128(1)).mag)
        } else {
            bit_length(&self.mag)
        }
    }

    /// LOGCOUNT: set bits of a nonnegative value, clear bits otherwise.
    pub fn logcount(&self) -> usize {
        let m = if self.neg {
            self.abs().sub(&Self::from_i128(1)).mag
        } else {
            self.mag.clone()
        };
        m.iter().map(|w| w.count_ones() as usize).sum()
    }

    pub fn cmp_value(&self, other: &Self) -> Ordering {
        match (self.neg, other.neg) {
            (false, true) => Ordering::Greater,
            (true, false) => Ordering::Less,
            (false, false) => mag_cmp(&self.mag, &other.mag),
            (true, true) => mag_cmp(&other.mag, &self.mag),
        }
    }

    /// Digits in RADIX 2..=36, uppercase, with a leading minus sign.
    pub fn to_radix(&self, radix: u32) -> String {
        assert!((2..=36).contains(&radix));
        if self.is_zero() {
            return "0".into();
        }
        // Peel off the largest power of RADIX that fits one limb.
        let (mut chunk, mut width) = (radix as u64, 1);
        while let Some(next) = chunk.checked_mul(radix as u64) {
            chunk = next;
            width += 1;
        }
        let mut groups = Vec::new();
        let mut m = self.mag.clone();
        while !m.is_empty() {
            let (q, r) = mag_divrem_limb(&m, chunk);
            groups.push(r);
            m = q;
        }
        let digit = |d: u64| std::char::from_digit(d as u32, radix).unwrap().to_ascii_uppercase();
        let mut out = String::from(if self.neg { "-" } else { "" });
        // A constant radix lets the compiler divide by multiplication.
        #[inline(always)]
        fn split(mut g: u64, radix: u64, digits: &mut Vec<u64>) {
            while g != 0 {
                digits.push(g % radix);
                g /= radix;
            }
        }
        for (i, &group) in groups.iter().rev().enumerate() {
            let mut values = Vec::with_capacity(width);
            if radix == 10 {
                split(group, 10, &mut values);
            } else {
                split(group, radix as u64, &mut values);
            }
            let mut digits: Vec<char> = values.into_iter().map(digit).collect();
            if i != 0 {
                digits.resize(width, '0');
            }
            out.extend(digits.iter().rev());
        }
        out
    }

    /// Optional sign followed by one or more digits in RADIX.
    pub fn parse(text: &str, radix: u32) -> Option<Self> {
        let (neg, digits) = match text.as_bytes().first()? {
            b'-' => (true, &text[1..]),
            b'+' => (false, &text[1..]),
            _ => (false, text),
        };
        if digits.is_empty() {
            return None;
        }
        let mut mag = Vec::new();
        for ch in digits.chars() {
            let d = ch.to_digit(radix)? as u64;
            let mut carry = d as u128;
            for w in &mut mag {
                let cur = *w as u128 * radix as u128 + carry;
                *w = cur as u64;
                carry = cur >> 64;
            }
            if carry != 0 {
                mag.push(carry as u64);
            }
        }
        Some(Self::new(neg, mag))
    }
}

/// An exact rational in lowest terms with a positive denominator.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Rat {
    pub num: Int,
    pub den: Int,
}

impl Rat {
    pub fn integer(num: Int) -> Self {
        Self {
            num,
            den: Int::from_i128(1),
        }
    }

    /// Reduce NUM/DEN. The denominator must be nonzero.
    pub fn new(num: Int, den: Int) -> Option<Self> {
        if den.is_zero() {
            return None;
        }
        let (num, den) = if den.neg {
            (num.negate(), den.negate())
        } else {
            (num, den)
        };
        if den.is_one() {
            return Some(Self { num, den });
        }
        if num.is_zero() {
            return Some(Self::integer(num));
        }
        let g = num.gcd(&den);
        if g.is_one() {
            return Some(Self { num, den });
        }
        Some(Self {
            num: num.divrem(&g)?.0,
            den: den.divrem(&g)?.0,
        })
    }

    pub fn is_integer(&self) -> bool {
        self.den.is_one()
    }

    pub fn add(&self, o: &Self) -> Self {
        if self.is_integer() && o.is_integer() {
            return Self::integer(self.num.add(&o.num));
        }
        let num = self.num.mul(&o.den).add(&o.num.mul(&self.den));
        Self::new(num, self.den.mul(&o.den)).unwrap()
    }

    pub fn sub(&self, o: &Self) -> Self {
        self.add(&Self {
            num: o.num.negate(),
            den: o.den.clone(),
        })
    }

    pub fn mul(&self, o: &Self) -> Self {
        if self.is_integer() && o.is_integer() {
            return Self::integer(self.num.mul(&o.num));
        }
        Self::new(self.num.mul(&o.num), self.den.mul(&o.den)).unwrap()
    }

    pub fn div(&self, o: &Self) -> Option<Self> {
        Self::new(self.num.mul(&o.den), self.den.mul(&o.num))
    }

    pub fn cmp_value(&self, o: &Self) -> Ordering {
        if self.is_integer() && o.is_integer() {
            return self.num.cmp_value(&o.num);
        }
        self.num.mul(&o.den).cmp_value(&o.num.mul(&self.den))
    }

    /// The exact value of a finite IEEE binary64 or binary32 bit pattern.
    pub fn from_float_bits(bits: u64, double: bool) -> Option<Self> {
        let (frac, bias, width) = if double { (52, 1023, 64) } else { (23, 127, 32) };
        let neg = (bits >> (width - 1)) & 1 != 0;
        let exp = ((bits >> frac) & ((1 << (width - 1 - frac)) - 1)) as i64;
        let mut mantissa = bits & ((1 << frac) - 1);
        if exp == (1 << (width - 1 - frac)) - 1 {
            return None;
        }
        if exp != 0 {
            mantissa |= 1 << frac;
        }
        let scale = exp.max(1) - bias - frac as i64;
        let m = Int::new(neg, vec![mantissa]);
        Some(if scale >= 0 {
            Self::integer(m.ash(scale))
        } else {
            Self::new(m, Int::from_i128(1).ash(-scale)).unwrap()
        })
    }

    /// Round once, ties to even, to binary64 or binary32 bits. Magnitudes
    /// beyond the format's range produce the signed infinity.
    pub fn to_float_bits(&self, double: bool) -> u64 {
        let (frac, bias, width): (i64, i64, u32) = if double { (52, 1023, 64) } else { (23, 127, 32) };
        let sign = (self.num.neg as u64) << (width - 1);
        let infinity = sign | ((2 * bias + 1) as u64) << frac;
        if self.num.is_zero() {
            return 0;
        }
        let (n, d) = (&self.num.mag, &self.den.mag);
        // The bit-length difference is floor(log2(n/d)) or one above it.
        let diff = bit_length(n) as i64 - bit_length(d) as i64;
        if diff > bias + 1 {
            return infinity;
        }
        if diff < -(bias + frac + 1) {
            return sign;
        }
        let mut exponent = diff;
        let below = if exponent >= 0 {
            mag_cmp(n, &mag_shl(d, exponent as usize))
        } else {
            mag_cmp(&mag_shl(n, (-exponent) as usize), d)
        };
        if below == Ordering::Less {
            exponent -= 1;
        }
        if exponent > bias {
            return infinity;
        }
        // Quantize normals to FRAC+1 significant bits and subnormals to the
        // smallest denormal step. The remainder decides one final rounding.
        let shift = frac - exponent.max(1 - bias);
        let (a, b) = if shift >= 0 {
            (mag_shl(n, shift as usize), d.clone())
        } else {
            (n.clone(), mag_shl(d, (-shift) as usize))
        };
        let (q, r) = mag_divrem(&a, &b);
        let mut significand = q.first().copied().unwrap_or(0);
        match mag_cmp(&mag_shl(&r, 1), &b) {
            Ordering::Greater => significand += 1,
            Ordering::Equal if significand & 1 != 0 => significand += 1,
            _ => {}
        }
        if exponent < 1 - bias {
            // A carry into the hidden bit yields the least normal value.
            return sign | significand;
        }
        if significand == 1 << (frac + 1) {
            significand >>= 1;
            exponent += 1;
        }
        if exponent > bias {
            return infinity;
        }
        sign | ((exponent + bias) as u64) << frac | (significand & ((1 << frac) - 1))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limb_divisor_matches_u128_division() {
        let mut x = 0x2545_f491_4f6c_dd1du64;
        let mut next = || {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x
        };
        let mut check = |d: u64, high: u64, low: u64| {
            let divisor = LimbDivisor::new(d);
            let high = high % divisor.d;
            let n = ((high as u128) << 64) | low as u128;
            let expected = ((n / divisor.d as u128) as u64, (n % divisor.d as u128) as u64);
            assert_eq!(divisor.divide(high, low), expected, "{d} {high} {low}");
        };
        for d in [1, 2, 3, 10, 10_000_000_000_000_000_000, u64::MAX, 1 << 63, (1 << 63) + 1] {
            for (high, low) in [(0, 0), (0, u64::MAX), (u64::MAX, u64::MAX), (u64::MAX, 0)] {
                check(d, high, low);
            }
        }
        for i in 0..200_000 {
            let d = (next() >> (i % 64)).max(1);
            check(d, next(), next());
        }
        // Whole dividends against the reference long division.
        for len in 1..6 {
            for _ in 0..200 {
                let a: Vec<u64> = (0..len).map(|_| next()).collect();
                let d = (next() >> (len * 9)).max(1);
                let (q, r) = mag_divrem_limb(&a, d);
                let (eq, er) = reference_divrem(&trim(a.clone()), &[d]);
                assert_eq!((q, trim(vec![r])), (eq, er));
            }
        }
    }

    #[test]
    fn binary_gcd_matches_euclid() {
        fn euclid(mut a: u64, mut b: u64) -> u64 {
            while b != 0 {
                (a, b) = (b, a % b);
            }
            a
        }
        let mut x = 0x9e37_79b9_7f4a_7c15u64;
        let mut next = || {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x
        };
        for (a, b) in [(0, 0), (0, 9), (9, 0), (1 << 62, 1 << 62), (u64::MAX, 3), (48, 1 << 40)] {
            assert_eq!(binary_gcd(a, b), euclid(a, b));
        }
        for i in 0..100_000 {
            let (a, b) = (next() >> (i % 64), next() >> (i % 61));
            assert_eq!(binary_gcd(a, b), euclid(a, b), "{a} {b}");
        }
    }

    #[test]
    fn small_division_matches_int() {
        let values = [0i128, 1, 2, 3, 5, 6, 7, 10, 999, 1000, 1001, (1 << 62) - 1, 1 << 62];
        let signed: Vec<i128> = values.iter().flat_map(|&v| [v, -v]).collect();
        for mode in [Round::Floor, Round::Ceiling, Round::Truncate, Round::Nearest] {
            for &a in &signed {
                for &b in signed.iter().filter(|&&b| b != 0) {
                    let (q, r) = Int::from_i128(a).divide(&Int::from_i128(b), mode).unwrap();
                    let want = (q.to_i128().unwrap(), r.to_i128().unwrap());
                    assert_eq!(divide_small(a, b, mode), want, "{a} {b} {mode:?}");
                }
            }
        }
    }

    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            let mut x = self.0;
            x ^= x >> 12;
            x ^= x << 25;
            x ^= x >> 27;
            self.0 = x;
            x.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }
        fn int(&mut self, limbs: usize) -> Int {
            let neg = self.next() & 1 != 0;
            Int::new(neg, (0..limbs).map(|_| self.next()).collect())
        }
    }

    // Binary long division, slow but obviously correct.
    fn reference_divrem(a: &[u64], b: &[u64]) -> (Vec<u64>, Vec<u64>) {
        let mut rem = Vec::new();
        let mut quot = vec![0u64; a.len()];
        for i in (0..bit_length(a)).rev() {
            rem = mag_shl(&rem, 1);
            if (a[i / 64] >> (i % 64)) & 1 != 0 {
                if rem.is_empty() {
                    rem.push(1);
                } else {
                    rem[0] |= 1;
                }
            }
            if mag_cmp(&rem, b) != Ordering::Less {
                rem = mag_sub(&rem, b);
                quot[i / 64] |= 1 << (i % 64);
            }
        }
        (trim(quot), rem)
    }

    #[test]
    fn divrem_agrees_with_long_division() {
        let mut rng = Rng(0x9E37_79B9_7F4A_7C15);
        for _ in 0..300 {
            for (x, y) in [(1, 1), (2, 1), (4, 2), (8, 3), (9, 4), (16, 7), (5, 5)] {
                let a = rng.int(x);
                let b = rng.int(y);
                if b.is_zero() {
                    continue;
                }
                let (q, r) = mag_divrem(&a.mag, &b.mag);
                assert_eq!((q.clone(), r.clone()), reference_divrem(&a.mag, &b.mag));
                assert_eq!(trim(mag_add(&mag_mul(&q, &b.mag), &r)), a.mag);
            }
        }
        let hard: &[(&[u64], &[u64])] = &[
            (&[0, 0, 1], &[1, 1]),
            (&[0, 0, u64::MAX], &[u64::MAX, u64::MAX]),
            (&[u64::MAX; 3], &[u64::MAX, 1]),
            (&[0, 0, 0, 1], &[1, 0, 1]),
            (&[u64::MAX; 4], &[u64::MAX; 2]),
            (&[0, 0, 0x8000_0000_0000_0000], &[1, 0x8000_0000_0000_0000]),
        ];
        for (a, b) in hard {
            assert_eq!(mag_divrem(a, b), reference_divrem(a, b));
        }
    }

    #[test]
    fn signed_arithmetic_matches_i128() {
        let mut rng = Rng(7);
        for _ in 0..2000 {
            let a = (rng.next() as i64 as i128) >> (rng.next() % 64);
            let b = (rng.next() as i64 as i128) >> (rng.next() % 64);
            let (x, y) = (Int::from_i128(a), Int::from_i128(b));
            assert_eq!(x.add(&y).to_i128(), Some(a + b));
            assert_eq!(x.sub(&y).to_i128(), Some(a - b));
            assert_eq!(x.mul(&y).to_i128(), Some(a * b));
            assert_eq!(x.cmp_value(&y), a.cmp(&b));
            assert_eq!(x.bitop(&y, |p, q| p & q).to_i128(), Some(a & b));
            assert_eq!(x.bitop(&y, |p, q| p | q).to_i128(), Some(a | b));
            assert_eq!(x.bitop(&y, |p, q| p ^ q).to_i128(), Some(a ^ b));
            let s = (rng.next() % 80) as i64;
            assert_eq!(x.ash(-s).to_i128(), Some(a >> s.min(127)));
            if b != 0 {
                let (q, r) = x.divide(&y, Round::Floor).unwrap();
                assert_eq!(q.to_i128(), Some(a.div_euclid(b) - i128::from(b < 0 && a.rem_euclid(b) != 0)));
                assert_eq!(q.mul(&y).add(&r).to_i128(), Some(a));
                let (q, r) = x.divrem(&y).unwrap();
                assert_eq!((q.to_i128(), r.to_i128()), (Some(a / b), Some(a % b)));
            }
            let width = 128 - if a < 0 { (!a).leading_zeros() } else { a.leading_zeros() };
            assert_eq!(x.integer_length(), width as usize);
        }
    }

    #[test]
    fn nearest_rounds_ties_to_even() {
        for (a, b, q) in [(5, 2, 2), (7, 2, 4), (-5, 2, -2), (-7, 2, -4), (8, 3, 3), (-8, 3, -3)] {
            let (got, r) = Int::from_i128(a).divide(&Int::from_i128(b), Round::Nearest).unwrap();
            assert_eq!(got.to_i128(), Some(q));
            assert_eq!(r.to_i128(), Some(a - q * b));
        }
    }

    #[test]
    fn radix_round_trip() {
        let mut rng = Rng(11);
        for limbs in 0..6 {
            for radix in [2, 8, 10, 16, 36] {
                let x = rng.int(limbs);
                let text = x.to_radix(radix);
                assert_eq!(Int::parse(&text, radix), Some(x.clone()), "{text}");
            }
        }
        let big = Int::from_i128(1).ash(100);
        assert_eq!(big.to_radix(10), "1267650600228229401496703205376");
        assert_eq!(big.negate().to_radix(16), "-10000000000000000000000000");
    }

    #[test]
    fn float_conversion_rounds_once() {
        let r = |n: i128, d: i128| Rat::new(Int::from_i128(n), Int::from_i128(d)).unwrap();
        for (n, d) in [(1, 3), (-2, 7), (1, 10), (123456789, 1000), (1 << 100, 3), (-(1 << 120) - 1, 1)] {
            assert_eq!(
                f64::from_bits(r(n, d).to_float_bits(true)),
                n as f64 / d as f64,
                "{n}/{d}"
            );
        }
        // Ties to even at the 53-bit boundary.
        let tie = r((1 << 53) + 1, 1);
        assert_eq!(f64::from_bits(tie.to_float_bits(true)), (1u64 << 53) as f64);
        assert_eq!(f32::from_bits(r(16_777_217, 1).to_float_bits(false) as u32), 16_777_216.0);
        let huge = Rat::integer(Int::from_i128(1).ash(1024));
        assert_eq!(huge.to_float_bits(true), f64::INFINITY.to_bits());
        let tiny = Rat::new(Int::from_i128(1), Int::from_i128(1).ash(1074)).unwrap();
        assert_eq!(tiny.to_float_bits(true), 1);
        for bits in [1u64, 0x3ff0_0000_0000_0001, f64::MAX.to_bits(), (-0.1f64).to_bits()] {
            let x = Rat::from_float_bits(bits, true).unwrap();
            assert_eq!(x.to_float_bits(true), bits);
        }
    }
}
