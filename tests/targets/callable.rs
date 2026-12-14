// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use super::{install, unit};
use egcl_runtime::code::Window;

fn reject_corruption(w: &mut Window, id: usize) {
    let (text, maps) = unit(id);
    let word = |bytes: &[u8]| u32::from_le_bytes(bytes[..4].try_into().unwrap());
    let site = |kind| {
        (44..maps.len())
            .step_by(12)
            .find(|&i| word(&maps[i + 4..]) == kind)
            .unwrap()
    };
    let load = site(26);
    let store = word(&maps[load..]) as usize + 8;
    let ret = site(5);
    let pc = word(&maps[ret..]) as usize;
    for at in [store, pc - 24, pc - 20, pc - 16, pc - 12, pc - 8, pc - 4] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err(), "instruction at {at}");
    }
    // A B.NE with the right opcode must still reach the error path.
    let mut bad = text.clone();
    bad[pc - 12] ^= 0x20;
    assert!(w.install_arm64(&bad, &maps).is_err());
    for at in [load, ret] {
        let mut bad = maps.clone();
        bad.drain(at..at + 12);
        assert!(w.install_arm64(&text, &bad).is_err());
    }
}

pub fn check() {
    for (factory, closure) in [(560, 570), (570, 560)] {
        let mut w = Window::reserve(2).unwrap();
        for i in 0..2 {
            let body = install(&mut w, closure + i);
            w.bind(i as u32, body).unwrap();
        }
        let make = install(&mut w, factory + 2);
        let read = install(&mut w, factory + 3);
        let write = install(&mut w, if factory == 560 { 542 } else { 552 });
        let mut roots = unsafe { w.invoke_values(make, &[42], None) }.unwrap();
        assert_eq!(roots.len(), 2);
        for _ in 0..2 {
            w.conses.collect(&mut roots, false).unwrap();
        }
        let young = w.conses.cons(10, 22).unwrap();
        unsafe { w.invoke_values(write, &[roots[0], young], None) }.unwrap();
        let gc = w.conses.collect(&mut roots, false).unwrap();
        assert!(gc.scanned_cards > 0);
        let item = unsafe { w.invoke_values(read, &[roots[1]], Some(&mut roots)) }.unwrap()[0];
        assert_ne!(item, young);
        assert_eq!(w.conses.fields(item), Some((10, 22)));
    }
    println!("AArch64 source closures shared a remembered binding across tiers");
    for (caller, callee) in [(500, 520), (520, 500)] {
        let mut w = Window::with_symbols(14, 6).unwrap();
        let [truth, a, b] = [0, 1, 2].map(|i| w.symbol(i).unwrap());
        let nil = w.conses.nil();
        let mut functions = Vec::new();
        for i in 0..14 {
            let offset = if matches!(i, 0 | 1 | 5 | 7 | 12 | 13) {
                callee
            } else {
                caller
            };
            let body = install(&mut w, offset + i);
            w.bind(i as u32, body).unwrap();
            functions.push(body);
        }
        reject_corruption(&mut w, caller + 3);
        // DELIVER calls the symbol argument at run time. Rebinding
        // must redirect the old symbol without recompiling DELIVER.
        let symbol = w.symbol(3).unwrap();
        w.link_symbol(3, 0).unwrap();
        let via =
            |w: &mut Window, f| unsafe { w.invoke_values(functions[2], &[f, 2, 4], Some(&mut [])) };
        assert_eq!(via(&mut w, symbol).unwrap(), [2, 4]);
        w.bind(0, functions[1]).unwrap();
        assert_eq!(via(&mut w, symbol).unwrap(), [4, 2]);
        w.bind(0, functions[0]).unwrap();
        assert_eq!(via(&mut w, nil), Err(9));
        assert_eq!(via(&mut w, a), Err(9));
        assert_eq!(via(&mut w, 42), Err(2));
        w.link_symbol(4, 12).unwrap();
        w.link_symbol(5, 13).unwrap();
        let list = w.symbol(4).unwrap();
        let values = w.symbol(5).unwrap();
        let result = via(&mut w, list).unwrap();
        let (first, rest) = w.conses.fields(result[0]).unwrap();
        assert_eq!(first, 2);
        assert_eq!(w.conses.fields(rest), Some((4, nil)));
        assert_eq!(via(&mut w, values).unwrap(), [2, 4]);
        let mut call = |i: usize, args: &[usize]| unsafe {
            w.invoke_values(functions[i], args, Some(&mut []))
        };
        let args: Vec<_> = (0..257).map(|x| 2 * x).collect();
        for n in [0, 1, 4, 256, 257] {
            assert_eq!(call(13, &args[..n]).unwrap(), args[..n]);
        }
        assert_eq!(call(3, &[]).unwrap(), [20, 40, 80, truth]);
        assert_eq!(call(4, &[]).unwrap(), [b, a]);
        assert_eq!(call(6, &[]), Err(2));
        assert_eq!(call(9, &[]).unwrap(), [truth, truth, nil, nil, nil]);
        // One fixed argument precedes the spread list. Exercise both
        // stack parities and the first packed argument vector.
        assert_eq!(call(11, &[]).unwrap(), [84, 16, 16, 2]);
        assert_eq!(call(8, &[0]).unwrap(), [84, nil, 0, nil]);
        for n in [1, 5, 6, 7, 255, 256, 300] {
            assert_eq!(call(8, &[2 * n]).unwrap(), [84, 2 * n, 2 * n, 2]);
        }
        // The suspended caller owns the only Lisp reference to this
        // cons. The rest binder polls while materializing its list.
        let pair = w.conses.cons(20, 40).unwrap();
        let mut external = [pair];
        let out = unsafe { w.invoke_values(functions[10], &[pair], Some(&mut external)) }.unwrap();
        assert_ne!(external[0], pair);
        assert_eq!(out, [84, external[0]]);
        assert_eq!(w.conses.fields(out[1]), Some((20, 40)));
    }
    println!("AArch64 computed calls, saved values and packed APPLY passed");
}
