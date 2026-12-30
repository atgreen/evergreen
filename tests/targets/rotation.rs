// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use egcl_runtime::{code::Window, data::rational_parts};

// A noninteger limit is a type error, distinct from overflow (4) of
// the induction variable. AArch64 T2 reports a number error instead
// (eg2-xj59.43).
fn invalid_limit(tier: usize) -> usize {
    if cfg!(target_arch = "aarch64") && tier != 0 { 4 } else { 2 }
}

pub fn check(w: &mut Window, bodies: [usize; 3]) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        // Zero trips, one trip, an odd bound, early exit, and a guard
        // miss after the header poll has moved the live owner.
        for (limit, stop, add, sum, index) in [
            (0, 20, 6, (0, 1), 0),
            (2, 20, 6, (3, 1), 4),
            (18, 20, 6, (15, 1), 20),
            (18, 8, 6, (6, 1), 8),
            (18, 20, half, (5, 2), 20),
        ] {
            let old = w.conses.cons(22, 44).unwrap();
            let result =
                unsafe { w.invoke_values(body, &[0, limit, stop, add, old], Some(&mut [])) }
                    .unwrap();
            assert_eq!(unsafe { rational_parts(result[0]) }, Some(sum));
            assert_eq!(result[1], index);
            assert_ne!(result[2], old);
            assert_eq!(w.conses.fields(result[2]), Some((22, 44)));
            assert_eq!(w.last_deopts, usize::from(tier != 0 && add == half));
        }
        let max = isize::MAX as usize - 1;
        assert_eq!(unsafe { w.invoke(body, &[max - 2, max, 0, 2, 0]) }, Err(4));
        assert_eq!(w.last_deopts, usize::from(tier != 0));
        assert_eq!(unsafe { w.invoke(body, &[0, half, 0, 2, 0]) }, Err(invalid_limit(tier)));
    }
}

pub fn grouped(w: &mut Window, bodies: [usize; 2], profiled: bool) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        for position in 0..4 {
            let owner = w.conses.vector(4, 2).unwrap();
            let seed = isize::MAX as usize - 1 - 2 * position;
            // The overflowing sum resumes with a bignum.
            assert!(unsafe { w.invoke(body, &[0, 8, 10, owner, seed]) }.is_ok());
            assert_eq!(w.last_deopts, tier);

            let short = w.conses.vector(position, 2).unwrap();
            assert_eq!(unsafe { w.invoke(body, &[0, 8, 10, short, 0]) }, Err(2));
            assert_eq!(w.last_deopts, usize::from(tier == 1 && profiled));
        }
        for count in 0..=12 {
            for (stop, change) in [(20, 20), (count, 20), (20, count)] {
                let n = if stop == 20 && change == 20 {
                    count
                } else {
                    13
                };
                let owner = w.conses.vector(13, 2).unwrap();
                if change < n {
                    assert!(w.conses.store_element(owner, change, half));
                }
                let mut root = [owner];
                let result = unsafe {
                    w.invoke_values(body, &[0, n * 2, stop * 2, owner, 6], Some(&mut root))
                }
                .unwrap();
                let trips = n.min(stop);
                let sum = (3 + trips) as i128;
                let expected = if change < trips {
                    (2 * sum - 1, 2)
                } else {
                    (sum, 1)
                };
                assert_eq!(unsafe { rational_parts(result[0]) }, Some(expected));
                assert_eq!(result[1], trips * 2);
                assert_eq!(result[2], root[0]);
                if n == 0 {
                    assert_ne!(result[2], owner);
                }
                assert_eq!(w.last_deopts, usize::from(tier == 1 && change < trips));
            }
        }
    }
}

pub fn entry_guards(w: &mut Window, bodies: [usize; 3]) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        // Invalid owners are harmless on zero trips and before the
        // early exit. A failed entry check must resume without signaling.
        for (n, stop) in [(0, 10), (10, 0)] {
            let got = unsafe { w.invoke(body, &[n, 0, 14, stop]) }.unwrap();
            assert_eq!(got, [3, 14, 0, 0]);
            assert_eq!(w.last_deopts, usize::from(tier != 0));
        }
        let text = w.conses.string("abcd").unwrap();
        assert_eq!(
            unsafe { w.invoke(body, &[8, text, 14, 0]) }.unwrap(),
            [3, 14, 0, text]
        );
        assert_eq!(w.last_deopts, usize::from(tier != 0));
        let short = w.conses.vector(2, 4).unwrap();
        assert_eq!(
            unsafe { w.invoke(body, &[16, short, 0, 4]) }.unwrap(),
            [3, 8, 4, short]
        );
        assert_eq!(w.last_deopts, usize::from(tier != 0));
        assert_eq!(unsafe { w.invoke(body, &[16, short, 0, 6]) }, Err(2));
        assert_eq!(w.last_deopts, usize::from(tier != 0));

        for (seed, sum) in [(2, (10, 1)), (half, (19, 2))] {
            let mut root = [w.conses.vector(4, 2).unwrap()];
            let got = unsafe { w.invoke_values(body, &[18, root[0], seed, 42], Some(&mut root)) }
                .unwrap();
            assert_eq!(unsafe { rational_parts(got[0]) }, Some(sum));
            assert_eq!(&got[1..], &[18, root[0]]);
            assert_eq!(w.last_deopts, usize::from(tier != 0 && seed == half));
        }

        // The entry guard establishes shape only. Mutate the same
        // array between invocations and miss at each grouped addition.
        let owner = w.conses.vector(4, 2).unwrap();
        for i in 0..4 {
            assert!(w.conses.store_element(owner, i, half));
            let got = unsafe { w.invoke(body, &[14, owner, 0, 20]) }.unwrap();
            let expected = if i == 3 { (13, 2) } else { (6, 1) };
            assert_eq!(unsafe { rational_parts(got[1]) }, Some(expected));
            assert_eq!(got[2], 14);
            assert_eq!(w.last_deopts, usize::from(tier != 0));
            assert!(w.conses.store_element(owner, i, 2));
        }
        // T2 resumes in T1, which reports the limit.
        assert_eq!(unsafe { w.invoke(body, &[half, owner, 0, 0]) }, Err(invalid_limit(0)));
        assert_eq!(w.last_deopts, usize::from(tier != 0));
        let max = isize::MAX as usize - 1;
        for position in 0..4 {
            let seed = max - 2 * position;
            assert!(unsafe { w.invoke(body, &[8, owner, seed, 10]) }.is_ok());
            assert_eq!(w.last_deopts, usize::from(tier != 0));
        }
    }
}

pub fn extremes(w: &mut Window, bodies: [usize; 2]) {
    // Work in tagged words. Even the largest positive distance fits
    // unsigned, though subtracting the endpoints as signed would overflow.
    let lo = isize::MIN as usize;
    let hi = isize::MAX as usize - 1;
    for body in bodies {
        let mut check = |start, bound, stop, expected| {
            let got = unsafe { w.invoke(body, &[start, bound, stop]) }.unwrap();
            assert_eq!((got[0], got[1]), (1, expected));
            assert_eq!(w.last_deopts, 0);
        };
        for n in 0..=13 {
            for start in [lo, hi - 2 * n, (0usize).wrapping_sub(12)] {
                let bound = start.wrapping_add(2 * n);
                check(start, bound, bound, bound);
                for k in 0..n {
                    let stop = start.wrapping_add(2 * k);
                    check(start, bound, stop, stop);
                }
            }
            check(lo, hi, lo + 2 * n, lo + 2 * n);
        }
        check(hi, lo, 0, hi);
    }
}

pub fn changing_bound(w: &mut Window, bodies: [usize; 2]) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        let owner = w.conses.vector(1, 2).unwrap();
        assert_eq!(unsafe { w.invoke(body, &[0, 6, owner]) }.unwrap()[1], 2);
        assert!(w.conses.store_element(owner, 0, half));
        // A zero-trip invocation never observes the bad element.
        assert_eq!(unsafe { w.invoke(body, &[0, 0, owner]) }.unwrap()[1], 0);
        assert_eq!(w.last_deopts, 0);
        // The first comparison succeeds. The next must reject the new bound.
        assert_eq!(unsafe { w.invoke(body, &[0, 6, owner]) }, Err(invalid_limit(tier)));
        assert_eq!(w.last_deopts, 0);
        assert_eq!(unsafe { w.invoke(body, &[half, 6, owner]) }, Err(4));
        assert_eq!(w.last_deopts, tier);
    }
}
