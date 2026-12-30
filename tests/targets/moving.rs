// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Cross-linked against the runtime library, with no host Lisp in the
// process. Installs the production AArch64 objects from assigned.lisp.
use egcl_runtime::{code::Window, data::rational_parts, object::verify};
use std::fs::read;

fn object(id: usize, kind: &str) -> Option<Vec<u8>> {
    let dir = std::env::args().nth(1).unwrap();
    read(format!("{dir}/unit{id}.{kind}")).ok()
}

mod array;
// CHECK needs an inline path. The AArch64 bridge does not inline.
#[allow(dead_code)]
mod branching;
mod callable;
mod closures;
mod pressure;
mod rotation;
mod single;

/// Install unit ID and return its baseline and its body. A T2 or OSR
/// body is specialized on a fresh copy of the T1 baseline it resumes in.
/// A T1 unit is its own baseline.
fn install_pair(w: &mut Window, id: usize) -> (usize, usize) {
    let body = object(id, "obj").unwrap_or_else(|| panic!("unit {id} is missing"));
    let body = verify(&body).unwrap_or_else(|err| panic!("unit {id}: {err:?}"));
    let Some(base) = object(id, "base") else {
        let body = w.install(body).unwrap_or_else(|err| panic!("unit {id}: {err:?}"));
        return (body, body);
    };
    let base = verify(&base).unwrap_or_else(|err| panic!("baseline {id}: {err:?}"));
    let base = w.install(base).unwrap_or_else(|err| panic!("baseline {id}: {err:?}"));
    let hot = w
        .install_specialized(body, base, &[])
        .unwrap_or_else(|err| panic!("unit {id}: {err:?}"));
    (base, hot)
}

fn install(w: &mut Window, id: usize) -> usize {
    install_pair(w, id).1
}

// The AArch64 assigned bridge emits no return barriers, so a rebinding
// never revokes its bodies (templates.rs checks revocation on x86-64).
// It calls through the slot. A rebinding at a poll inside a call must
// leave the T2 continuation and its moved roots intact.
fn allocation_rebinding() {
    let mut w = Window::reserve(1).unwrap();
    let leaf = install(&mut w, 1);
    let replacement = install(&mut w, 3);
    w.bind(0, leaf).unwrap();
    let (base, active) = install_pair(&mut w, 380);
    let entry = w.entry(active);
    assert_ne!(entry, w.entry(base));
    w.conses = egcl_runtime::heap::ConsSpace::new(2);
    let root = w.conses.cons(22, 44).unwrap();
    w.conses.cons(0, 0).unwrap();
    let (out, changed) =
        unsafe { w.invoke_rebinding(active, &[root; 3], &mut [], active, 0, replacement) }.unwrap();
    assert!(changed);
    assert_eq!(w.entry(active), entry);
    assert_eq!(w.last_deopts, 0);
    let values = out.unwrap();
    assert_eq!(values.len(), 2);
    let moved = values[0];
    assert_ne!(moved, root);
    assert_eq!(w.conses.fields(moved), Some((22, 44)));
    assert_eq!(w.conses.fields(values[1]), Some((moved, moved)));
    assert_eq!(w.conses.nursery_bytes(), 32);
    println!("AArch64 rebinding at an allocation poll passed");
}

// Checked list reads keep the second argument live. Masked fixnums
// join after an equal-input branch.
fn static_probes() {
    let mut w = Window::reserve(1).unwrap();
    let nil = w.conses.nil();
    for id in 600..604 {
        let body = install(&mut w, id);
        for tail in [nil, 42] {
            let rest = w.conses.cons(18, tail).unwrap();
            let list = w.conses.cons(14, rest).unwrap();
            let out = unsafe { w.invoke_values(body, &[list, 66], Some(&mut [])) }.unwrap();
            assert_eq!(out, [14, if tail == nil { 18 } else { nil }, 66], "unit {id}");
        }
    }
    for id in 610..613 {
        let body = install(&mut w, id);
        for first in [0, 2, 64, 254, 256] {
            for last in [0, 64, 254] {
                let out = unsafe { w.invoke(body, &[first, 0, 0, 0, 0, 0, last]) }.unwrap();
                let masked = first & 254;
                assert_eq!(out, [3, masked.wrapping_sub(last) << 1, masked, last], "unit {id}");
            }
        }
    }
    println!("AArch64 assigned list reads and masks across register banks passed");
}

fn main() {
    if let Some(id @ (812 | 813)) = std::env::args().nth(2).and_then(|s| s.parse().ok()) {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, id);
        let result = unsafe { w.invoke_values(body, &[], None) }.unwrap();
        assert_eq!(result, [result[0], result[0], result[0], (-1isize as usize) << 1]);
        assert_eq!(w.string_value(result[0]).as_deref(), Some("λ\n"));
        return;
    }
    static_probes();
    callable::check();
    closures::check(install);
    println!("AArch64 moving closures passed");
    allocation_rebinding();
    array::check(&mut Window::reserve(1).unwrap(), install);
    println!("AArch64 profiled array layouts and recovery passed");
    let mut loops = Window::reserve(1).unwrap();
    let mut bindings = Window::with_symbols(1, 1).unwrap();
    let scopes = [393, 394].map(|id| install(&mut bindings, id));
    single::progv(&mut bindings, &scopes);
    let reads = [399, 400].map(|id| install(&mut loops, id));
    single::u16le(&mut loops, &reads);
    let products = [397, 398].map(|id| install(&mut loops, id));
    single::products(&mut loops, &products);
    let shifts = [395, 396].map(|id| install(&mut loops, id));
    single::right_shifts(&mut loops, &shifts);
    let chars = [391, 392].map(|id| install(&mut loops, id));
    single::characters(&mut loops, &chars);
    let sum = install(&mut loops, 923);
    single::generic_sum(&mut loops, &[sum]);
    let ratios = [389, 390].map(|id| install(&mut loops, id));
    single::rationals(&mut loops, &ratios);
    let complexes = [387, 388].map(|id| install(&mut loops, id));
    single::complexes(&mut loops, &complexes);
    let doubles = [385, 386].map(|id| install(&mut loops, id));
    single::doubles(&mut loops, &doubles);
    let casts = [383, 384].map(|id| install(&mut loops, id));
    single::casts(&mut loops, &casts);
    // The x86-64 harness leaves MXCSR masked, and single.rs expects quiet
    // results. Here T1 honors the enabled traps, so disable them.
    let mut quiet = Window::reserve(1).unwrap();
    quiet.set_fp_traps(0);
    let floats = [363, 364].map(|id| install(&mut quiet, id));
    let exit = install(&mut quiet, 365);
    single::check(&mut quiet, &floats, exit);
    let pressure = [366, 367, 368, 369].map(|id| install(&mut loops, id));
    single::pressure(&mut loops, &pressure);
    let reuse = [374, 375, 376, 377, 378, 379].map(|id| install(&mut loops, id));
    single::reuse(&mut loops, &reuse);
    let prefix = [372, 373].map(|id| install(&mut loops, id));
    pressure::prefix(&mut loops, prefix);
    let chain = [370, 371].map(|id| install(&mut loops, id));
    pressure::check(&mut loops, chain);
    let weighted = [360, 361, 362].map(|id| install(&mut loops, id));
    branching::pressure(&mut loops, weighted);
    let bodies = [220, 221, 222].map(|id| install(&mut loops, id));
    rotation::check(&mut loops, bodies);
    let bodies = [223, 224].map(|id| install(&mut loops, id));
    rotation::grouped(&mut loops, bodies, false);
    let profiled = install(&mut loops, 225);
    rotation::grouped(&mut loops, [bodies[0], profiled], true);
    let changing = [234, 235].map(|id| install(&mut loops, id));
    rotation::changing_bound(&mut loops, changing);
    let extremes = [232, 233].map(|id| install(&mut loops, id));
    rotation::extremes(&mut loops, extremes);
    let entries = [227, 228, 229].map(|id| install(&mut loops, id));
    rotation::entry_guards(&mut loops, entries);
    let [high, spill] = [230, 231].map(|id| install(&mut loops, id));
    rotation::entry_guards(&mut loops, [entries[0], high, spill]);
    println!("AArch64 hoisted vector and fixnum guards passed");
    println!("AArch64 SSA rotation, grouping, side exits and recovery passed");
    osr();
    keywords();
    profiles();
    process_environment();
    transfers();
    packets();
    let mut w = Window::reserve(2).unwrap();
    let leaf = install(&mut w, 1);
    w.bind(0, leaf).unwrap();
    let replacement = install(&mut w, 3);
    let (canonical, caller) = install_pair(&mut w, 2);
    let original = w.entry(canonical);
    w.bind(1, canonical).unwrap();
    let job = w.begin_compilation(1, canonical, &[(0, leaf)]).unwrap();
    w.promote(job, caller).unwrap();
    assert_eq!(w.entry(canonical), w.entry(caller));
    let half = w.numbers.rational(1, 2).unwrap();
    for (x, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
        let old = w.conses.cons(42, 44).unwrap();
        let mut roots = [old];
        let [count, a, b, c] =
            unsafe { w.invoke_with_gc(caller, &[old, x, 2], Some(&mut roots)) }.unwrap();
        assert_eq!(count, 3);
        assert_eq!(a, b);
        assert_eq!(a, roots[0]);
        assert_ne!(a, old);
        assert_eq!(w.conses.fields(a), Some((42, 44)));
        assert_eq!(unsafe { rational_parts(c) }, Some(expected));
        assert_eq!(w.last_deopts, exits);
    }
    let mut roots = [w.conses.cons(22, 24).unwrap()];
    let (values, changed) = unsafe {
        w.invoke_rebinding(
            canonical,
            &[roots[0], 4, 2],
            &mut roots,
            leaf,
            0,
            replacement,
        )
    }
    .unwrap();
    assert!(changed);
    assert_eq!(w.entry(canonical), w.entry(caller));
    assert_ne!(w.entry(canonical), original);
    assert_eq!(values.unwrap(), [roots[0], roots[0], 6]);
    assert_eq!(w.last_deopts, 0);
    let [n, x, y, z] =
        unsafe { w.invoke_with_gc(caller, &[roots[0], 4, 2], Some(&mut roots)) }.unwrap();
    assert_eq!([n, x, y, z], [3, 34, roots[0], 6]);
    assert_eq!(w.last_deopts, 0);
    // Rebind at the active poll before the call. The seventh incoming
    // argument and first argument alias a moving object across recovery.
    w.bind(0, leaf).unwrap();
    let active = install(&mut w, 4);
    let old = w.conses.cons(12, 16).unwrap();
    let (values, changed) = unsafe {
        w.invoke_rebinding(
            active,
            &[old, 2, 4, 6, 8, 10, old],
            &mut [],
            active,
            0,
            replacement,
        )
    }
    .unwrap();
    assert!(changed);
    let values = values.unwrap();
    assert_eq!(values.len(), 3);
    assert_eq!(values[0], 34);
    assert_eq!(values[1], values[2]);
    assert_ne!(values[1], old);
    assert_eq!(w.conses.fields(values[1]), Some((12, 16)));
    assert_eq!(w.last_deopts, 0);
    println!("AArch64 installed calls, moving GC, arithmetic fallback and redefinition passed");
}

fn check_order(values: &[usize]) {
    assert_eq!(values.len(), 130);
    for (i, &v) in values.iter().enumerate() {
        assert_eq!(v, [values[0], 22, 44, 66, 88][i % 5], "result {i}");
    }
}

fn packets() {
    let mut w = Window::reserve(1).unwrap();
    for id in [814, 815] {
        let extremes = install(&mut w, id);
        let values = unsafe { w.invoke_values(extremes, &[], None) }.unwrap();
        assert_eq!(values, [1 << 63, (1 << 63) - 2, (1 << 63) - 2]);
    }
    let many = install(&mut w, 5);
    let none = install(&mut w, 7);
    w.bind(0, many).unwrap();
    let saved = install(&mut w, 6);
    let forward = install(&mut w, 10);
    let half = w.numbers.rational(1, 2).unwrap();
    for (id, args, exits) in [
        (forward, &[][..], 0),
        (saved, &[4, 2][..], 0),
        (saved, &[half, 2][..], 1),
    ] {
        let old = w.conses.cons(18, 24).unwrap();
        let mut argv = vec![old];
        argv.extend(args);
        let returned = unsafe { w.invoke_values(id, &argv, Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, exits);
        assert_eq!(returned.len(), 130);
        assert_ne!(returned[0], old);
        assert_eq!(w.conses.fields(returned[0]), Some((18, 24)));
        check_order(&returned);
    }
    // Revoke during the producer. Capture the complete original packet
    // before entering the canonical caller and collecting again.
    let old = w.conses.cons(42, 22).unwrap();
    let (returned, changed) =
        unsafe { w.invoke_rebinding(saved, &[old, 4, 2], &mut [], many, 0, none) }.unwrap();
    assert!(changed);
    let values = returned.unwrap();
    assert_eq!(w.last_deopts, 0);
    assert_eq!(values.len(), 130);
    assert_eq!(w.conses.fields(values[0]), Some((42, 22)));
    check_order(&values);
    assert!(
        unsafe { w.invoke_values(saved, &[2, 4, 2], Some(&mut [])) }
            .unwrap()
            .is_empty()
    );
    let bind = install(&mut w, 8);
    let nil = w.conses.nil();
    assert_eq!(
        unsafe { w.invoke_values(bind, &[2], Some(&mut [])) }.unwrap(),
        [nil; 5]
    );
    w.bind(0, many).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(bind, &[42], Some(&mut [])) }.unwrap(),
        [42, 22, 44, 66, 88]
    );
    let wrong_arity = install(&mut w, 12);
    w.bind(0, wrong_arity).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(bind, &[2], Some(&mut [])) },
        Err(1)
    );
    let tail_only = install(&mut w, 11);
    let old = w.conses.cons(6, 10).unwrap();
    let values = unsafe { w.invoke_values(tail_only, &[old], Some(&mut [])) }.unwrap();
    assert_eq!(values, [24, 24, 24, values[3]]);
    assert_ne!(old, values[3]);
    assert_eq!(w.conses.fields(values[3]), Some((6, 10)));
    let nested = install(&mut w, 9);
    let old = w.conses.cons(16, 18).unwrap();
    let values = unsafe { w.invoke_values(nested, &[old], Some(&mut [])) }.unwrap();
    assert_eq!(w.conses.fields(values[1]), Some((16, 18)));
    assert_ne!(values[1], old);
    assert_eq!(values, [18, values[1], values[1], values[1]]);
    println!("AArch64 saved packets, forwarding, tail relocation and nested values passed");
}

fn process_environment() {
    for id in [816, 817] {
        let mut w = Window::reserve(1).unwrap();
        w.enable_compiler().unwrap();
        let body = install(&mut w, id);
        let bytes = w.conses.octets(8, 7).unwrap();
        // Three bytes at [2,5) with seed 11 give A=32 and B=18+25+32.
        let result = unsafe { w.invoke_compiler(body, &[bytes, 4, 10, 22]) }.unwrap();
        assert_eq!(result, [((75 << 16) | 32) << 1, 4, 10, 22]);
    }
    for id in [810, 811] {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, id);
        let dir = format!("{}/empty{id}", std::env::args().nth(1).unwrap());
        std::fs::create_dir(&dir).unwrap();
        let path = w.conses.string(&dir).unwrap();
        let invoke = |w: &mut Window| unsafe { w.invoke_values(body, &[path], None) };
        w.enable_directory_changes();
        assert!(invoke(&mut w).is_err());
        assert!(std::path::Path::new(&dir).is_dir());
        w.enable_directory_removal();
        assert_eq!(invoke(&mut w).unwrap(), [path]);
        assert!(!std::path::Path::new(&dir).exists());
        assert_eq!(invoke(&mut w).unwrap(), [w.conses.nil()]);
    }
    for id in [808, 809] {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, id);
        let file = format!("{}/unit{id}.obj", std::env::args().nth(1).unwrap());
        let first = usize::from(read(&file).unwrap()[0]) << 1;
        let path = w.conses.string(&file).unwrap();
        let result = unsafe { w.invoke_values(body, &[path], None) }.unwrap();
        assert_eq!(result, [0, first, 0, first, 2]);
    }
    for id in [806, 807] {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, id);
        let path = w.conses.string(".").unwrap();
        let invoke = |w: &mut Window| unsafe { w.invoke_values(body, &[path], None) };
        assert!(invoke(&mut w).is_err());
        w.enable_directory_changes();
        let values = invoke(&mut w).unwrap();
        assert_eq!(values[0],path);
        let expected = std::env::current_dir().unwrap();
        let namestring = w.string_value(values[1]).unwrap();
        assert_eq!(std::path::Path::new(&namestring),expected);
        assert!(namestring.ends_with('/'));
    }
    for id in [804, 805] {
        let mut w = Window::reserve(1).unwrap();
        w.set_compiler_id(123);
        let body = install(&mut w, id);
        let values = unsafe { w.invoke_values(body, &[], None) }.unwrap();
        assert_eq!(w.string_value(values[0]), Window::build_fingerprint(123));
        assert!(!w.string_value(values[1]).unwrap().is_empty());
    }
    for id in [802, 803] {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, id);
        let name = w.conses.string("EGCL_ARM64_ENV_TEST").unwrap();
        let value = w.conses.string("abcλ").unwrap();
        let invoke = |w: &mut Window| unsafe { w.invoke_values(body, &[name, value], None) };
        assert!(invoke(&mut w).is_err());
        // SAFETY: This standalone test process has one thread.
        unsafe { w.enable_environment_writes() };
        let result = invoke(&mut w).unwrap();
        assert_eq!(result.len(), 3);
        assert_eq!(result[0], value);
        assert_eq!(w.string_value(result[1]).as_deref(), Some("abcλ"));
        assert_eq!(result[2], w.conses.nil());
        assert!(std::env::var_os("EGCL_ARM64_ENV_TEST").is_none());
    }
    println!("AArch64 T1 and T2 process environment passed");
}

fn transfers() {
    for id in [800, 801] {
        let mut window = Window::with_symbols(1, 1).unwrap();
        let body = install(&mut window, id);
        let symbol = window.symbol(0).unwrap();
        let values = unsafe { window.invoke_values(body, &[symbol], None) }.unwrap();
        assert_eq!(values, [84, 0, 84, symbol]);
    }
    let mut w = Window::with_symbols(3, 1).unwrap();
    let old = install(&mut w, 1);
    let new = install(&mut w, 3);
    let escape = install(&mut w, 14);
    w.bind(0, old).unwrap();
    w.bind(1, escape).unwrap();
    let middle = install(&mut w, 15);
    w.bind(2, middle).unwrap();
    let owner = install(&mut w, 13);
    let cell = w.conses.cons(10, 10).unwrap();
    let (res, changed) =
        unsafe { w.invoke_rebinding(owner, &[cell], &mut [], old, 0, new) }.unwrap();
    assert!(changed);
    assert_eq!(w.last_deopts, 0);
    let values = res.unwrap();
    assert_ne!(cell, values[0]);
    assert_eq!(w.conses.fields(values[0]), Some((10, 10)));
    assert_eq!(values[1..], [10, 20]);
    let values = unsafe { w.invoke_values(owner, &[values[0]], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 0);
    assert_eq!(values[1..], [34, 20]);
    let thrower = install(&mut w, 17);
    w.bind(1, thrower).unwrap();
    let catcher = install(&mut w, 16);
    let tag = w.conses.cons(4, 6).unwrap();
    let values = unsafe { w.invoke_values(catcher, &[tag], Some(&mut [])) }.unwrap();
    assert_eq!(values.len(), 2);
    assert_eq!(values[0], values[1]);
    assert_ne!(tag, values[0]);
    assert_eq!(w.conses.fields(values[0]), Some((4, 6)));
    for id in [381, 382] {
        w.bind(1, thrower).unwrap();
        let hot = install(&mut w, id);
        let (values, changed) =
            unsafe { w.invoke_rebinding(hot, &[4], &mut [], thrower, 1, middle) }.unwrap();
        assert!(changed);
        assert_eq!(values.unwrap(), [4, 4]);
        assert_eq!(w.last_deopts, 0);
    }
    let sparse = install(&mut w, 51);
    let cell = w.conses.cons(10, 18).unwrap();
    let out = unsafe { w.invoke_values(sparse, &[cell], Some(&mut [])) }.unwrap();
    assert_eq!(out, [out[0], out[0]]);
    assert_eq!(w.conses.fields(out[0]), Some((10, 18)));
    let tags = install(&mut w, 18);
    assert_eq!(
        unsafe { w.invoke_values(tags, &[], Some(&mut [])) }.unwrap(),
        [46]
    );
    for (id, expected) in [
        (19, vec![44, 66]),
        (20, vec![8, 10]),
        (21, vec![8, 20]),
        (22, vec![8]),
    ] {
        let from_source = install(&mut w, id);
        assert_eq!(
            unsafe { w.invoke_values(from_source, &[8], Some(&mut [])) }.unwrap(),
            expected,
            "source unit {id}"
        );
    }
    println!("AArch64 lexical exits, special restoration, cleanup, throw and GO passed");
}

#[path = "../osr.rs"]
mod activation;

fn osr() {
    let mut w = Window::with_symbols(1, 1).unwrap();
    let (base, hot) = install_pair(&mut w, 301);
    assert!(w.metadata(hot).unwrap().frame.size > w.metadata(base).unwrap().frame.size);
    let site = w.metadata(base).unwrap().osr_sources[0].operation;
    let (out, stats) = unsafe { w.invoke_osr(base, &[20], hot, site, 3) }.unwrap();
    assert_eq!(out.unwrap(), [40]);
    assert_eq!((stats.entries, w.last_deopts), (1, 0));
    let half = w.numbers.rational(1, 2).unwrap();
    let (out, stats) = unsafe { w.invoke_osr(base, &[20, half], hot, site, 3) }.unwrap();
    assert_eq!(unsafe { rational_parts(out.unwrap()[0]) }, Some((5, 1)));
    assert_eq!((stats.entries, w.last_deopts), (9, 8));

    let (base, hot) = install_pair(&mut w, 302);
    let site = w.metadata(base).unwrap().osr_sources[0].operation;
    let args = [20, 0, 0, 0, 0, 0, 6, 14];
    for (argc, expected) in [(6, 42), (7, 62), (8, 74)] {
        let (out, stats) = unsafe { w.invoke_osr(base, &args[..argc], hot, site, 3) }.unwrap();
        assert_eq!(out.unwrap(), [expected]);
        assert_eq!((stats.entries, w.last_deopts), (1, 0));
    }
    println!("AArch64 optional register and stack arguments across OSR and deopt passed");
    let (base, hot) = install_pair(&mut w, 303);
    w.bind(0, base).unwrap();
    let caller = install(&mut w, 304);
    activation::rest(&mut w, base, hot, caller);
    let (base, hot) = install_pair(&mut w, 305);
    let site = w
        .metadata(hot)
        .unwrap()
        .osr_entries
        .iter()
        .find(|e| e.depth == 0)
        .unwrap()
        .operation;
    let nil = w.conses.nil();
    for argc in [6, 7, 8, 256, 257] {
        let mut args = vec![20, 0, 0, 0, 0, 0, 6, 14];
        args.resize(argc, 20);
        let (out, stats) = unsafe { w.invoke_osr(base, &args, hot, site, 3) }.unwrap();
        assert_eq!(
            out.unwrap(),
            [
                if argc == 6 { 40 } else { 60 },
                if argc < 8 { nil } else { 14 }
            ]
        );
        assert_eq!((stats.entries, w.last_deopts), (1, 0));
    }
    println!("AArch64 rest packet aliases and packed arguments across OSR passed");
    for id in 41..=43 {
        let (base, hot) = install_pair(&mut w, id);
        assert!(w.metadata(hot).unwrap().osr_entries[0].imports > 0);
        if id == 41 {
            assert!(w.metadata(hot).unwrap().frame.size > w.metadata(base).unwrap().frame.size);
        }
        let cell = w.conses.cons(22, 44).unwrap();
        let (out, stats) = unsafe { w.invoke_osr(base, &[40, 6, cell], hot, 7, 4) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!((stats.entries, stats.visits, w.last_deopts), (1, 4, 0));
        let values = out.unwrap();
        assert_eq!(values, [40, 120, values[2], 2]);
        assert_eq!(w.conses.fields(values[2]), Some((22, 44)));
        let half = w.numbers.rational(1, 2).unwrap();
        let cell = w.conses.cons(12, 16).unwrap();
        let (out, stats) = unsafe { w.invoke_osr(base, &[256, half, cell], hot, 7, 1) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!(
            (stats.entries, stats.visits, w.last_deopts),
            (128, 128, 128)
        );
        assert!(stats.packet_moves > 0);
        let values = out.unwrap();
        assert_eq!(unsafe { rational_parts(values[1]) }, Some((64, 1)));
        assert_eq!(w.conses.fields(values[2]), Some((12, 16)));
        assert_eq!(values, [256, values[1], values[2], 2]);
    }
    let (base, hot) = install_pair(&mut w, 44);
    let (_, other) = install_pair(&mut w, 44);
    let sites: Vec<_> = w
        .metadata(base)
        .unwrap()
        .osr_sources
        .iter()
        .map(|s| s.operation)
        .collect();
    assert_eq!(sites.len(), 2);
    for site in sites {
        let (out, stats) = unsafe { w.invoke_osr(base, &[10, 6, 22], hot, site, 3) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!((stats.entries, stats.visits), (1, 3));
        assert_eq!(out.unwrap(), [10, 22]);
        let (out, stats) = unsafe { w.invoke_osr(base, &[0, 6, 22], hot, site, 3) }.unwrap();
        assert_eq!(stats.entries, 0);
        assert_eq!(out.unwrap(), [0, 22]);
        let (out, stats) = unsafe { w.invoke_osr(base, &[10, 6, 22], other, site, 1) }.unwrap();
        assert_eq!(
            stats.refused,
            Some(egcl_runtime::code::recovery::Refusal::WrongBaseline)
        );
        assert_eq!(stats.entries, 0);
        assert_eq!(out.unwrap(), [10, 22]);
    }
    let half = w.numbers.rational(1, 2).unwrap();
    for body in [base, hot] {
        assert!(unsafe { w.invoke_values(body, &[half, 6, 22], Some(&mut [])) }.is_err());
        assert_eq!(
            unsafe { w.invoke_values(body, &[(-2isize) as usize, 6, 22], Some(&mut [])) }.unwrap(),
            [0, 22]
        );
    }
    let (base, hot) = install_pair(&mut w, 42);
    w.bind(0, base).unwrap();
    let callers = [45, 46, 48].map(|id| install(&mut w, id));
    activation::protected(&mut w, base, hot, callers);

    let (base, hot) = install_pair(&mut w, 49);
    activation::local(&mut w, base, hot);
    let (base, hot) = install_pair(&mut w, 50);
    activation::lexical(&mut w, base, hot);
    println!("AArch64 protected GO and RETURN-FROM through OSR passed");
    println!("AArch64 local catch and cleanup through OSR passed");
    // The recursive call reaches the baseline through slot zero, which
    // must already hold a callable when the baseline links.
    let bytes = |kind| object(47, kind).unwrap();
    let base = w.install(verify(&bytes("base")).unwrap()).unwrap();
    w.bind(0, base).unwrap();
    let hot = w
        .install_specialized(verify(&bytes("obj")).unwrap(), base, &[])
        .unwrap();
    activation::recursive(&mut w, base, hot);
    println!("AArch64 recursive activation selection and protected OSR passed");
    println!("AArch64 loop imports, moving packets and 128 OSR/deopt round trips passed");
}

fn keywords() {
    // Straddle a page boundary so both the ADRP and scaled LDR matter.
    let mut w = Window::with_symbols(511, 5).unwrap();
    let [truth, x, second, allow, other] = [0, 1, 2, 3, 4].map(|i| w.symbol(i).unwrap());
    let nil = w.conses.nil();
    let [probe, strict, permissive, empty, named_allow] =
        [306, 307, 308, 309, 310].map(|id| install_pair(&mut w, id));
    let (base, probe) = probe;
    let site = w.metadata(base).unwrap().osr_sources[0].operation;
    let check_rest = |w: &Window, out: &[usize], args: &[usize]| {
        assert_eq!(out.len(), 6);
        let mut tail = out[5];
        for expected in &args[2..] {
            let (car, cdr) = w.conses.fields(tail).unwrap();
            assert_eq!(car, *expected);
            tail = cdr;
        }
        assert_eq!(tail, nil);
    };
    let args = [2, 4, second, 18, x, 14, x, 16];
    // Switch in the middle of the reverse scan, while the packet and
    // partial rest list are live and a later duplicate has been seen.
    for visit in [1, 2, 3, 4] {
        let (out, stats) = unsafe { w.invoke_osr(base, &args, probe, site, visit) }.unwrap();
        assert_eq!((stats.entries, stats.refused), (1, None));
        let out = out.unwrap();
        assert_eq!(out[..5], [14, truth, 18, truth, 32]);
        check_rest(&w, &out, &args);
    }
    // Enter while scanning a packed vector, then miss the fixnum guard
    // in the AUX sum. The rebuilt rest list must retain source order.
    let half = w.numbers.rational(1, 2).unwrap();
    let mut packed = vec![2, 4, x, half, second, 6];
    while packed.len() < 258 {
        packed.extend([x, 8]);
    }
    let (out, stats) = unsafe { w.invoke_osr(base, &packed, probe, site, 64) }.unwrap();
    assert_eq!((stats.entries, stats.refused, w.last_deopts), (1, None, 1));
    let out = out.unwrap();
    assert_eq!(out[..4], [half, truth, 6, truth]);
    assert_eq!(unsafe { rational_parts(out[4]) }, Some((7, 2)));
    check_rest(&w, &out, &packed);

    let mut check = |(base, hot), args: &[usize], expected: Result<&[usize], usize>| {
        for body in [base, hot] {
            let result = unsafe { w.invoke_values(body, args, Some(&mut [])) };
            assert_eq!(result.as_deref().map_err(|e| *e), expected);
        }
    };
    check((base, probe), &[6], Ok(&[8, nil, 12, nil, 20, nil]));
    check(strict, &[x, nil, x, 4], Ok(&[nil]));
    check(
        strict,
        &[other, 6, allow, truth, allow, nil, x, 12],
        Ok(&[12]),
    );
    check(strict, &[x, 4, other, nil], Err(1));
    check(permissive, &[other, 2, x, 10], Ok(&[10]));
    check(permissive, &[x], Err(1));
    check(empty, &[allow, nil], Ok(&[84]));
    check(empty, &[other, 2, allow, nil, allow, truth], Err(1));
    check(named_allow, &[allow, 16, other, nil], Ok(&[16]));
    println!("AArch64 keyword binding, symbol relocation and mid-scan OSR passed");
}

fn profiles() {
    use egcl_runtime::abi::{PROFILE_BRANCH, PROFILE_TRIPS};
    let mut w = Window::with_symbols(1, 1).unwrap();
    let initial = install(&mut w, 3);
    w.bind(0, initial).unwrap();
    assert!(w.drain_profiles().is_empty());
    let nested = install(&mut w, 311);
    w.bind(0, nested).unwrap();
    let main = install(&mut w, 312);
    for body in [nested, install(&mut w, 311)] {
        w.bind(0, body).unwrap();
        assert_eq!(
            unsafe { w.invoke_values(main, &[512], None) }.unwrap(),
            [8192]
        );
    }
    let batch = w.drain_profiles();
    let counts = |kind| {
        &batch
            .iter()
            .find(|(s, _)| s.definition == 311 && s.operation == 5 && s.kind == kind)
            .unwrap()
            .1
    };
    // Bins have no fixed order. Each observed key must have hits.
    let bins = |keys: [u64; 4], hits: [u32; 4]| {
        let mut used: Vec<_> = keys.into_iter().zip(hits).filter(|&(k, _)| k != 0).collect();
        used.sort();
        assert!(used.iter().all(|&(_, n)| n > 0), "{used:?}");
        used.into_iter().map(|(k, _)| k).collect::<Vec<_>>()
    };
    let trips = counts(PROFILE_TRIPS);
    assert_eq!(trips.heat, 1024);
    assert_eq!(bins(trips.keys, trips.hits), [2, 4]);
    let branches = counts(PROFILE_BRANCH);
    assert_eq!(branches.heat, 10240);
    assert!((683..=1280).contains(&branches.hits.iter().sum::<u32>()));
    assert!((22..=64).contains(&trips.hits.iter().sum::<u32>()));
    assert_eq!(bins(branches.keys, branches.hits), [1, 2]);
    assert!(
        w.drain_profiles()
            .iter()
            .all(|(_, row)| row.heat == 0 && row.hits == [0; 4])
    );
    let mutated = install(&mut w, 313);
    assert_eq!(
        unsafe { w.invoke_values(mutated, &[20], None) }.unwrap(),
        [20]
    );
    let batch = w.drain_profiles();
    let loops: Vec<_> = batch
        .iter()
        .filter(|(s, _)| s.definition == 313 && s.kind == PROFILE_TRIPS)
        .map(|(s, row)| (s.operation, row.heat, bins(row.keys, row.hits)))
        .collect();
    assert_eq!(loops, [(11, 5, vec![2])]);
    println!("AArch64 recursive T1 trip and branch sampling passed");
}
