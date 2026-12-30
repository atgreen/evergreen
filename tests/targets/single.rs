// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use egcl_runtime::code::Window;

pub fn u16le(w: &mut Window, bodies: &[usize]) {
    let nil = w.conses.nil();
    let bytes = w.conses.octets(17, 0xfe).unwrap();
    let empty = w.conses.octets(0, 0).unwrap();
    let words = w.conses.vector(3, 2).unwrap();
    for &id in bodies {
        for index in [0, 2, 14, 30] {
            let result = unsafe { w.invoke(id, &[bytes, index]) }.unwrap();
            assert_eq!(result, [3, 0xfefe << 1, bytes, index]);
        }
        for args in [
            [empty, 0],
            [words, 0],
            [nil, 0],
            [bytes, nil],
            [bytes, 32],
            [bytes, 34],
            [bytes, usize::MAX - 1],
            [bytes, isize::MAX as usize - 1],
        ] {
            let result = unsafe { w.invoke(id, &args) }.unwrap();
            assert_eq!(result, [3, nil, args[0], args[1]]);
        }
    }
}

pub fn products(w: &mut Window, bodies: &[usize]) {
    let min = -(1i128 << 62);
    let max = -min - 1;
    let cases = [
        min,
        min / 2,
        -2147483648,
        -17,
        -2,
        -1,
        0,
        1,
        2,
        17,
        2147483647,
        2147483648,
        max / 2,
        max,
    ];
    use egcl_runtime::bignum::{Int, Rat};
    let mut exact = |n: i128, d: i128| {
        let r = Rat::new(Int::from_i128(n), Int::from_i128(d)).unwrap();
        w.conses.exact(&mut w.numbers, &r).unwrap()
    };
    let half = exact(1, 2);
    // Components wider than a fixnum are managed bignums.
    let huge = exact(i64::MAX as i128, 3);
    let reciprocal = exact(3, i64::MAX as i128);
    let value = |v: usize| unsafe { egcl_runtime::data::exact(v) }.unwrap();
    for &id in bodies {
        for x in cases {
            for y in cases {
                let args = [(x as usize) << 1, (y as usize) << 1];
                let got = unsafe { w.invoke(id, &args) }.unwrap();
                if (min..=max).contains(&(x * y)) {
                    assert_eq!(got, [3, ((x * y) as usize) << 1, args[0], args[1]], "{x} * {y}");
                } else {
                    // An overflowing product resumes with a bignum.
                    assert_eq!(value(got[1]), Rat::integer(Int::from_i128(x * y)));
                    assert_eq!(&got[2..], &args[..], "{x} * {y}");
                }
            }
        }
        for (x, y, product) in [
            (half, 12, 6),
            (12, half, 6),
            (huge, reciprocal, 2),
            (0, huge, 0),
            (0, single(1.0), single(0.0)),
            (half, single(3.0), single(1.5)),
        ] {
            assert_eq!(unsafe { w.invoke(id, &[x, y]) }, Ok([3, product, x, y]));
        }
        for args in [[w.conses.nil(), 0], [0, single(1.0) | 0x100]] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(4));
        }
        let square = unsafe { w.invoke(id, &[huge, huge]) }.unwrap()[1];
        let third = Int::from_i128(i64::MAX as i128);
        assert_eq!(value(square), Rat::new(third.mul(&third), Int::from_i128(9)).unwrap());
    }
}

pub fn right_shifts(w: &mut Window, bodies: &[usize]) {
    for &id in bodies {
        for value in [-(1isize << 62), -257, -3, -1, 0, 1, 3, 257, (1 << 62) - 1] {
            for n in 0..=62 {
                let args = [(value as usize) << 1, n << 1];
                let expected = ((value >> n) as usize) << 1;
                let result = unsafe { w.invoke(id, &args) }.unwrap();
                assert_eq!(result, [3, expected, args[0], args[1]]);
            }
        }
        // Counts beyond the word width shift out every bit exactly.
        for args in [[2, 126], [2, 128], [(-2isize) as usize, 128]] {
            let expected = if args[0] == 2 { 0 } else { (-2isize) as usize };
            assert_eq!(unsafe { w.invoke(id, &args) }, Ok([3, expected, args[0], args[1]]));
        }
        let nil = w.conses.nil();
        for args in [[nil, 2], [2, nil], [2, usize::MAX - 1]] {
            assert!(unsafe { w.invoke(id, &args) }.is_err());
        }
    }
}

fn single(f: f32) -> usize {
    ((f.to_bits() as usize) << 32) | egcl_runtime::abi::SINGLE_TAG as usize
}

pub fn check(w: &mut Window, bodies: &[usize], exit: usize) {
    let epsilon = 1.0f32 / 8192.0;
    let tiny = f32::from_bits(1);
    let payload = f32::from_bits(0xffc0abcd);
    let nan = f32::from_bits(0x7fc00000);
    let half = w.numbers.rational(1, 2).unwrap();
    for &id in bodies.iter().chain([&exit]) {
        for (a, b, c, product, sum) in [
            (1.0 + epsilon, 1.0 - epsilon, -1.0, 1.0, 0.0),
            (-0.0, 2.0, -0.0, -0.0, -0.0),
            (tiny, 1.0, tiny, tiny, tiny + tiny),
            (payload, 1.0, 0.0, nan, nan),
            (f32::INFINITY, 0.0, 1.0, nan, nan),
        ] {
            // Invalid 0 * inf fails where traps are derived; see TRAPS.
            if SOFTWARE_TRAPS && a.is_infinite() {
                continue;
            }
            let args = [single(a), single(b), single(c), half];
            let count = if id == exit { 4 } else { 3 };
            let actual = unsafe { w.invoke(id, &args[..count]) }.unwrap();
            assert_eq!(w.last_deopts, usize::from(id == exit));
            assert_eq!(actual, [3, single(sum), single(product), single(a)]);
            if id == exit {
                // The successful integer guard keeps the raw product live.
                let fast = unsafe { w.invoke(id, &[args[0], args[1], args[2], 2]) }.unwrap();
                assert_eq!(w.last_deopts, 0);
                assert_eq!(fast, actual);
            }
        }
        if id == exit {
            continue;
        }
        // Require the whole low word to match, including on the second operation.
        for bad in [0, single(1.0) | 0x100] {
            for i in 0..3 {
                let mut args = [single(1.0); 3];
                args[i] = bad;
                assert_eq!(unsafe { w.invoke(id, &args) }, Err(4));
            }
        }
    }
}

/// The Window enables the invalid, division and overflow traps. x86-64
/// leaves them to MXCSR, which a Window does not configure, so its sums
/// and products keep the IEEE result. The other ports derive them in
/// software and fail as T1 does.
const SOFTWARE_TRAPS: bool = cfg!(not(target_arch = "x86_64"));

pub fn traps(w: &mut Window, bodies: &[usize]) {
    let inf = f32::INFINITY;
    for &id in bodies {
        // An overflowing product, an overflowing sum, and invalid 0 * inf.
        for (a, b, c) in [(3e38, 10.0, 0.0), (3e38, 1.0, 3e38), (inf, 0.0, 1.0)] {
            let result = unsafe { w.invoke(id, &[single(a), single(b), single(c)]) };
            if SOFTWARE_TRAPS {
                assert_eq!(result, Err(4));
            } else {
                assert!(result.is_ok());
            }
        }
        // An infinite operand raises nothing.
        for (a, b, c) in [(inf, 2.0, 1.0), (1.0, 1.0, -inf)] {
            let result = unsafe { w.invoke(id, &[single(a), single(b), single(c)]) };
            assert_eq!(result, Ok([3, single(a * b + c), single(a * b), single(a)]));
        }
    }
}

pub fn pressure(w: &mut Window, bodies: &[usize]) {
    for &body in bodies {
        let args = [2.0, 3.0, 4.0, 1.0].map(single);
        let out = unsafe { w.invoke(body, &args) }.unwrap();
        assert_eq!(out, [3, single(43.0), single(31.0), single(6.0)]);
        let out = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
        assert_eq!(out, [43.0, 31.0, 6.0].map(single));
        // Matching only the low tag bits must not pass a tag check.
        for i in 0..args.len() {
            let mut invalid = args;
            invalid[i] |= 0x100;
            assert_eq!(unsafe { w.invoke(body, &invalid) }, Err(4));
        }
    }
}

pub fn reuse(w: &mut Window, bodies: &[usize]) {
    let nan = f32::from_bits(0x7fc00000);
    for &body in bodies {
        for (a, b, expected) in [
            (3.0, 2.0, [11.0, 9.0, 5.0]),
            (-0.0, -0.0, [0.0, 0.0, -0.0]),
            (f32::from_bits(0xffc0abcd), 1.0, [nan; 3]),
        ] {
            let args = [single(a), single(b)];
            let out = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
            assert_eq!(out, expected.map(single));
        }
        for bad in [0, single(3.0) | 0x100] {
            for args in [[bad, single(2.0)], [single(3.0), bad]] {
                assert_eq!(unsafe { w.invoke(body, &args) }, Err(4));
            }
        }
    }
}

pub fn casts(w: &mut Window, bodies: &[usize]) {
    for &id in bodies {
        for bits in [
            0usize, 1, 0x80000000, 0x3f800000, 0x7f800000, 0xff800000, 0x7f801234, 0xffc05678,
            0xffffffff,
        ] {
            let other = bits ^ 0x80000000;
            let args = [bits << 1, single(f32::from_bits(other as u32))];
            let actual = unsafe { w.invoke(id, &args) }.unwrap();
            assert_eq!(
                actual,
                [
                    3,
                    single(f32::from_bits(bits as u32)),
                    other << 1,
                    bits << 1
                ]
            );
        }
        let one = single(1.0);
        for args in [
            [one, one],
            [usize::MAX - 1, one],
            [1 << 33, one],
            [0, 0],
            [0, one | 0x100],
        ] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(2));
        }
    }
}

pub fn doubles(w: &mut Window, bodies: &[usize]) {
    for &id in bodies {
        for words in [
            [0usize, 0],
            [0, 0x80000000],
            [1, 0],
            [0x89abcdef, 0x7ff00001],
            [0xdeadbeef, 0xfff80123],
        ] {
            let args = words.map(|word| word << 1);
            let values = unsafe { w.invoke_values(id, &args, Some(&mut [])) }.unwrap();
            assert_eq!(values, [args[0], args[1], args[1]]);
        }
        for args in [[1 << 33, 0], [0, usize::MAX - 1], [single(1.0), 0]] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(2));
        }
    }
}

pub fn progv(w: &mut Window, bodies: &[usize]) {
    let name = w.symbol(0).unwrap();
    for &id in bodies {
        // Reject missing counts and dangling names before binding a prefix.
        for len in [0, 2, 4] {
            let bad = w.conses.vector(len, name).unwrap();
            assert_eq!(unsafe { w.invoke(id, &[bad, 66]) }, Err(2));
        }
        let args = w.conses.vector(5, 0).unwrap();
        for (i, value) in [4, name, 22, name, 44].into_iter().enumerate() {
            assert!(w.conses.store_element(args, i, value));
        }
        let actual = unsafe { w.invoke_values(id, &[args, 66], Some(&mut [])) }.unwrap();
        assert_eq!(actual, [44, 66]);
        let missing = w.conses.vector(3, 0).unwrap();
        assert!(w.conses.store_element(missing, 1, name));
        assert_eq!(unsafe { w.invoke(id, &[missing, 66]) }, Err(7));
    }
}

pub fn characters(w: &mut Window, bodies: &[usize]) {
    let ch = |n: usize| (n << 4) | egcl_runtime::abi::CHARACTER_TAG as usize;
    for &id in bodies {
        for n in [0, 255, 0xd7ff, 0xe000, 0x10000, 0x10ffff] {
            let actual = unsafe { w.invoke_values(id, &[2 * n, ch(n)], Some(&mut [])) }.unwrap();
            assert_eq!(actual, [ch(n), 2 * n]);
        }
        for n in [0xd800, 0xdfff] {
            assert_eq!(
                unsafe { w.invoke(id, &[2 * n, ch(0)]) }.unwrap()[1],
                w.conses.nil()
            );
        }
        for args in [
            [0x220000, ch(0)],
            [usize::MAX - 1, ch(0)],
            [ch(1), ch(2)],
            [0, 0],
        ] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(2));
        }
    }
}

pub fn generic_sum(w: &mut Window, bodies: &[usize]) {
    let half = w.numbers.rational(1, 2).unwrap();
    for &id in bodies {
        for (x, y, z, expected) in [
            (8, 6, 2, (6, 1)),
            (half, 6, 2, (5, 2)),
            (4, half, half, (2, 1)),
            (half, half, 4, (-1, 1)),
            (8, 6, half, (13, 2)),
        ] {
            let [count, result, a, b] = unsafe { w.invoke(id, &[x, y, z]) }.unwrap();
            assert_eq!((count, a, b), (3, x, y));
            assert_eq!(
                unsafe { egcl_runtime::data::rational_parts(result) },
                Some(expected)
            );
            assert_eq!(w.last_deopts, 0);
        }
        for (x, y, z, answer) in [
            (single(1.0), 2, 0, single(2.0)),
            (2, 0, single(1.0), single(0.0)),
            (half, single(1.0), half, single(1.0)),
        ] {
            assert_eq!(unsafe { w.invoke(id, &[x, y, z]) }, Ok([3, answer, x, y]));
        }
        // X + Y - Z past either fixnum limit resumes with a bignum.
        for (args, sum) in [
            ([isize::MAX as usize - 1, 2, 0], 1i128 << 62),
            ([1usize << 63, 0, 2], -(1i128 << 62) - 1),
        ] {
            let result = unsafe { w.invoke(id, &args) }.unwrap()[1];
            let value = unsafe { egcl_runtime::data::exact(result) }.unwrap();
            assert_eq!(value.num.to_i128(), Some(sum));
        }
        for args in [[single(1.0) | 0x100, 2, 0], [2, 0, single(1.0) | 0x100]] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(4));
        }
    }
}

pub fn rationals(w: &mut Window, bodies: &[usize]) {
    let two_thirds = w.numbers.rational(2, 3).unwrap();
    let negative = w.numbers.rational(-4, 9).unwrap();
    // A numerator wider than a fixnum is a managed bignum.
    let wide = egcl_runtime::bignum::Rat::new(
        egcl_runtime::bignum::Int::from_i128(i64::MIN as i128),
        egcl_runtime::bignum::Int::from_i128(3),
    )
    .unwrap();
    let huge = w.conses.exact(&mut w.numbers, &wide).unwrap();
    let min = 1usize << 63;
    let neg = |x: usize| x.wrapping_neg();
    for &id in bodies {
        for (x, y, n, d) in [
            (8, neg(12), neg(4), 6),
            (0, negative, 0, 2),
            (two_thirds, negative, neg(6), 4),
            (huge, huge, 2, 2),
            (min, 2, min, 2),
        ] {
            let actual = unsafe { w.invoke_values(id, &[x, y], Some(&mut [])) }.unwrap();
            assert_eq!(actual, [n, d]);
        }
        // MIN / -1 and a wide numerator need bignums, not failures.
        for (args, numerator, d) in [
            ([min, neg(2)], 1i128 << 62, 2),
            ([huge, 2], i64::MIN as i128, 6),
        ] {
            let actual = unsafe { w.invoke_values(id, &args, Some(&mut [])) }.unwrap();
            let n = unsafe { egcl_runtime::data::exact(actual[0]) }.unwrap();
            assert_eq!((n.num.to_i128(), actual[1]), (Some(numerator), d));
        }
        for args in [[2, 0], [single(1.0), 2]] {
            assert_eq!(unsafe { w.invoke(id, &args) }, Err(4));
        }
    }
}

pub fn complexes(w: &mut Window, bodies: &[usize]) {
    let third = w.numbers.rational(1, 3).unwrap();
    // Just above a binary32 midpoint. Rounding through binary64 would
    // lose the low bit and choose 1.0 instead of its successor.
    let above = w
        .numbers
        .rational((1 << 60) + (1 << 36) + 1, 1 << 60)
        .unwrap();
    for &id in bodies {
        for (x, y, re, im) in [
            (6, 10, 6, 10),
            (third, 6, third, 6),
            (third, single(-0.0), single(1.0 / 3.0), single(-0.0)),
            (
                above,
                single(1.0),
                single(f32::from_bits(0x3f800001)),
                single(1.0),
            ),
            (
                single(f32::from_bits(0x7fc01234)),
                6,
                single(f32::from_bits(0x7fc01234)),
                single(3.0),
            ),
        ] {
            let actual = unsafe { w.invoke_values(id, &[x, y], Some(&mut [])) }.unwrap();
            assert_eq!(actual, [re, im, y]);
        }
        assert_eq!(unsafe { w.invoke(id, &[6, single(1.0) | 0x100]) }, Err(2));
    }
}
