// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use egcl_runtime::{code::Window, data::rational_parts};

pub fn check(w: &mut Window, hot: usize, replacement: usize, packet: bool) {
    assert!(w.metadata(hot).unwrap().returns.is_empty());
    let nil = w.conses.nil();
    let run = |w: &mut Window, args: &[usize]| unsafe {
        w.invoke_values(hot, args, Some(&mut [])).unwrap()
    };
    assert_eq!(run(w, &[nil, 2, 4]), [nil]);
    assert_eq!(run(w, &[0, 2, 4]), [nil, nil, 4, 0]);
    let half = w.numbers.rational(1, 2).unwrap();
    for (input, expected, exits) in [(4, (5, 1), 0), (half, (7, 2), 1)] {
        let cell = w.conses.cons(22, 44).unwrap();
        let out = run(w, &[6, input, cell]);
        assert_eq!(w.last_deopts, exits);
        assert_eq!(unsafe { rational_parts(out[0]) }, Some(expected));
        assert_eq!(out[3], 8); // child wrote the final counter before the guard
        assert_ne!(cell, out[2]);
        assert_eq!(w.conses.fields(out[2]), Some((22, 44)));
        assert_eq!(out[1], if packet { out[2] } else { out[0] });
    }
    w.bind(0, replacement).unwrap();
    assert_eq!(run(w, &[nil, 2, 4]), [nil]);
    assert_eq!(w.last_deopts, 0);
    assert_eq!(run(w, &[6, 2, 4]), [4, if packet { 2 } else { 4 }, 4, 6]);
    assert_eq!(w.last_deopts, 1);
}

// Each T2 variant has one register and saw only one outcome in training.
// Force relocation on both arms, including the zero-sample alternative.
pub fn pressure<const N: usize>(w: &mut Window, bodies: [usize; N]) {
    for body in bodies {
        for equal in [true, false] {
            let cell = w.conses.cons(22, 44).unwrap();
            let args = [cell, if equal { cell } else { 2 }];
            let out = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
            assert_eq!(out.len(), 2);
            assert_eq!(out[1], if equal { 2 } else { 0 });
            assert_ne!(cell, out[0]);
            assert_eq!(w.conses.fields(out[0]), Some((22, 44)));
        }
    }
}
