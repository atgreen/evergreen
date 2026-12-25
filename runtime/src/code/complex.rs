// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Complex operands on the generic arithmetic path.
use super::{
    Execution, Real, SINGLE_TAG, allocation_result, complex_key, rational_value, real_arithmetic,
};
use crate::bignum::{Int, Rat};
use crate::heap::objects::Objects;

// Keep a real operand distinct from a complex with imaginary zero. For
// example, scaling a complex by -1 must flip both signed zeros.
fn calculate(
    (a, b): (Real, Option<Real>),
    (c, d): (Real, Option<Real>),
    operation: usize,
    traps: u32,
) -> Result<[Real; 2], u32> {
    let op = |x: &Real, y: &Real, k| real_arithmetic(x, y, k, traps);
    let mul = |x: &Real, y: &Real| op(x, y, 5);
    match (operation, b, d) {
        (0 | 1, b, d) => {
            let re = op(&a, &c, operation)?;
            let im = match (b, d) {
                (Some(x), Some(y)) => op(&x, &y, operation)?,
                (Some(x), None) => x,
                (None, Some(y)) if operation == 0 => y,
                (None, Some(y)) => match y {
                    Real::Rational(mut r) => {
                        r.num = r.num.negate();
                        Real::Rational(r)
                    }
                    Real::Single(bits) => Real::Single(bits ^ (1 << 31)),
                    Real::Double(bits) => Real::Double(bits ^ (1 << 63)),
                },
                _ => unreachable!(),
            };
            Ok([re, im])
        }
        (2, Some(b), None) => {
            if matches!(&c, Real::Rational(r) if r.num.is_zero()) && matches!(a, Real::Rational(_))
            {
                return Err(4);
            }
            Ok([op(&a, &c, 2)?, op(&b, &c, 2)?])
        }
        (2, b, Some(d)) => divide(a, b, c, d, traps),
        (5, Some(b), Some(d)) => Ok([
            op(&mul(&a, &c)?, &mul(&b, &d)?, 1)?,
            op(&mul(&a, &d)?, &mul(&b, &c)?, 0)?,
        ]),
        (5, Some(b), None) => Ok([mul(&a, &c)?, mul(&b, &c)?]),
        (5, None, Some(d)) => Ok([mul(&a, &c)?, mul(&a, &d)?]),
        _ => unreachable!(),
    }
}

// Infinities and NaNs have no rational representation. Use Smith's
// ratio form and the same trap-aware operations as scalar arithmetic.
// A single infinite divisor component then gives a signed zero ratio.
fn divide_special(parts: [&Real; 4], double: bool, traps: u32) -> Result<[Real; 2], u32> {
    let [a, b, c, d] = parts.map(|v| {
        if double {
            Real::Double(v.widened(true))
        } else {
            Real::Single(v.widened(false) as u32)
        }
    });
    let op = |x: &Real, y: &Real, k| real_arithmetic(x, y, k, traps);
    let magnitude = |v: &Real| f64::from_bits(v.widened(true)).abs();
    let real_larger = magnitude(&c) > magnitude(&d);
    let (large, small) = if real_larger { (&c, &d) } else { (&d, &c) };
    let ratio = op(small, large, 2)?;
    let scaled = |v| op(v, &ratio, 5);
    let denominator = op(large, &scaled(small)?, 0)?;
    let (re, im) = if real_larger {
        (op(&a, &scaled(&b)?, 0)?, op(&b, &scaled(&a)?, 1)?)
    } else {
        (op(&b, &scaled(&a)?, 0)?, op(&scaled(&b)?, &a, 1)?)
    };
    Ok([op(&re, &denominator, 2)?, op(&im, &denominator, 2)?])
}

// For finite floats, compute the products and sums as exact dyadics.
// Squaring a large or tiny denominator in its input format can overflow
// or underflow even when the result is 1. Round only the final components.
fn divide(a: Real, b: Option<Real>, c: Real, d: Real, traps: u32) -> Result<[Real; 2], u32> {
    let b = b.unwrap_or_else(|| Real::Rational(Rat::integer(Int::zero())));
    let parts = [&a, &b, &c, &d];
    let double = parts.iter().any(|v| matches!(v, Real::Double(_)));
    let floating = double || parts.iter().any(|v| matches!(v, Real::Single(_)));
    if parts.iter().any(|v| match v {
        Real::Rational(_) => false,
        Real::Single(bits) => !f32::from_bits(*bits).is_finite(),
        Real::Double(bits) => !f64::from_bits(*bits).is_finite(),
    }) {
        return divide_special(parts, double, traps);
    }
    let [sa, sb, sc, sd] = parts.map(|v| match v {
        Real::Rational(r) => r.num.neg,
        Real::Single(bits) => bits >> 31 != 0,
        Real::Double(bits) => bits >> 63 != 0,
    });
    if floating
        && traps & 4 == 0
        && [&c, &d].iter().all(|v| match v {
            Real::Rational(r) => r.num.is_zero(),
            _ => f64::from_bits(v.widened(true)) == 0.0,
        })
    {
        return divide_special(parts, double, traps);
    }
    let exact = |v: Real| match v {
        Real::Rational(r) => Ok(r),
        Real::Single(bits) => Rat::from_float_bits(bits.into(), false).ok_or(1u32),
        Real::Double(bits) => Rat::from_float_bits(bits, true).ok_or(1u32),
    };
    let (a, b, c, d) = (exact(a)?, exact(b)?, exact(c)?, exact(d)?);
    let (cc, dd) = (c.mul(&c), d.mul(&d));
    let norm = cc.add(&dd);
    let component = |numerator: Rat, left_sign, right_sign| {
        let q = numerator.div(&norm).ok_or(4u32)?;
        if !floating {
            return Ok(Real::Rational(q));
        }
        // Exact arithmetic loses the sign of zero. Like the ratio form
        // above, cancellation gives +0 divided by the dominant component.
        // Two like-signed zero products preserve their common sign.
        let bits = if q.num.is_zero() {
            let negative = if left_sign == right_sign {
                left_sign
            } else if cc.cmp_value(&dd).is_gt() {
                sc
            } else {
                sd
            };
            u64::from(negative) << if double { 63 } else { 31 }
        } else {
            q.to_float_bits(double)
        };
        let value = if double {
            Real::Double(bits)
        } else {
            Real::Single(bits as u32)
        };
        if traps & 8 != 0 && f64::from_bits(value.widened(true)).is_infinite() {
            return Err(8u32);
        }
        Ok(value)
    };
    Ok([
        component(a.mul(&c).add(&b.mul(&d)), sa ^ sc, sb ^ sd)?,
        component(b.mul(&c).sub(&a.mul(&d)), sb ^ sc, !(sa ^ sd))?,
    ])
}

fn store(objects: &mut Objects, [re, im]: [Real; 2]) -> Option<usize> {
    // Both components acquire the widest float format, even if only
    // one was changed by addition of a scalar.
    let (x, y) = match (&re, &im) {
        (Real::Rational(a), Real::Rational(b)) => {
            let x = rational_value(objects, None, a)?;
            if b.num.is_zero() {
                return Some(x);
            }
            (x, rational_value(objects, None, b)?)
        }
        (Real::Double(_), _) | (_, Real::Double(_)) => (
            objects.double(re.widened(true))?,
            objects.double(im.widened(true))?,
        ),
        _ => {
            let single = |v: Real| ((v.widened(false) as usize) << 32) | SINGLE_TAG as usize;
            (single(re), single(im))
        }
    };
    objects.complex(x, y)
}

/// # Safety
/// Both inputs and their components must remain live until decoded.
pub(super) unsafe fn arithmetic(
    ctx: &mut Execution,
    objects: &mut Objects,
    left: usize,
    right: usize,
    operation: usize,
) -> usize {
    let decode = |v| {
        if let Some([re, im]) = unsafe { complex_key(v) } {
            Some((re, Some(im)))
        } else {
            unsafe { Real::decode(v) }.map(|re| (re, None))
        }
    };
    let Some((x, y)) = decode(left).zip(decode(right)) else {
        ctx.pending = ctx.number_error;
        return 0;
    };
    match calculate(x, y, operation, ctx.fp_traps & super::HARDWARE_FP_TRAPS) {
        Ok(pair) => allocation_result(ctx, store(objects, pair), objects.due()),
        Err(fault) => {
            ctx.fp_fault = fault;
            ctx.pending = ctx.number_error;
            0
        }
    }
}
