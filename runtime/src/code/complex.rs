// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Complex operands on the generic arithmetic path.
use super::{
    Execution, Real, SINGLE_TAG, allocation_result, complex_key, rational_value, real_arithmetic,
};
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
        (5, Some(b), Some(d)) => Ok([
            op(&mul(&a, &c)?, &mul(&b, &d)?, 1)?,
            op(&mul(&a, &d)?, &mul(&b, &c)?, 0)?,
        ]),
        (5, Some(b), None) => Ok([mul(&a, &c)?, mul(&b, &c)?]),
        (5, None, Some(d)) => Ok([mul(&a, &c)?, mul(&a, &d)?]),
        _ => unreachable!(),
    }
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
    match calculate(x, y, operation, ctx.fp_traps) {
        Ok(pair) => allocation_result(ctx, store(objects, pair), objects.due()),
        Err(fault) => {
            ctx.fp_fault = fault;
            ctx.pending = ctx.number_error;
            0
        }
    }
}
