// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Cross-linked against the runtime library, with no host Lisp in the process.
use egcl_runtime::{code::Window, data::rational_parts};
use std::fs::read;

fn unit(id: usize) -> (Vec<u8>, Vec<u8>) {
    let dir = std::env::args().nth(1).unwrap();
    let load = |suffix: &str| read(format!("{dir}/unit{id}.{suffix}")).unwrap();
    (load("text"), load("maps"))
}

mod array;
mod branching;
mod callable;
mod closures;
mod pressure;
mod publication;
mod rotation;
mod single;

fn reject_bad_recovery() {
    let (text, maps) = unit(371);
    let word = |bytes: &[u8]| u32::from_le_bytes(bytes[..4].try_into().unwrap());
    let split = maps[44..]
        .chunks_exact(12)
        .filter(|r| word(&r[4..]) == 0)
        .nth(1)
        .map(word)
        .unwrap() as usize;
    assert_ne!(word(&text[8..]), word(&text[split + 8..]));
    let branch = (0..split)
        .step_by(4)
        .find(|&pc| {
            let op = word(&text[pc..]);
            op >> 26 == 5 && pc as i64 + ((op << 6) as i32 >> 4) as i64 >= split as i64
        })
        .unwrap();
    let mut w = Window::reserve(1).unwrap();
    w.install_arm64(&text, &maps).unwrap();
    let mut bad = text.clone();
    bad[branch - 4..branch].copy_from_slice(&0xd503201fu32.to_le_bytes());
    assert!(
        w.install_arm64(&bad, &maps).is_err(),
        "missing frame resize"
    );
    let dest = branch + ((word(&text[branch..]) & 0x03ffffff) as usize * 4);
    let at = 44
        + 12 * maps[44..]
            .chunks_exact(12)
            .position(|r| word(r) as usize == dest && word(&r[4..]) == 22)
            .unwrap();
    let other = maps[at + 12..]
        .chunks_exact(12)
        .find(|r| word(&r[4..]) == 22 && word(r) as usize != dest)
        .unwrap();
    for (pc, op) in [
        (branch - 4, word(&text[branch - 4..]) ^ (16 << 10)),
        (branch, 0x14000000 | ((word(other) - branch as u32) / 4)),
    ] {
        let mut bad = text.clone();
        bad[pc..pc + 4].copy_from_slice(&op.to_le_bytes());
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    for (offset, value) in [(0, dest as u32 + 4), (4, 23), (8, u32::MAX)] {
        let mut bad = maps.clone();
        bad[at + offset..at + offset + 4].copy_from_slice(&value.to_le_bytes());
        assert!(w.install_arm64(&text, &bad).is_err());
    }
    let mut missing = maps.clone();
    missing.drain(at..at + 12);
    assert!(w.install_arm64(&text, &missing).is_err());
    let mut duplicate = maps.clone();
    duplicate.extend_from_slice(&maps[at..at + 12]);
    assert!(w.install_arm64(&text, &duplicate).is_err());
    println!("AArch64 deopt frame size and recovery identity checks passed");
}

fn reject_bad_poll_saves() {
    let (text, maps) = unit(229);
    let words: Vec<_> = text.chunks_exact(4)
        .map(|b| u32::from_le_bytes(b.try_into().unwrap())).collect();
    let poll = words.iter().position(|&op| op == 0xf9402b89).unwrap();
    let saves = poll + 2;
    let count = words[saves..].iter()
        .take_while(|&&op| op & 0xffe00fe0 == 0xf80003a0).count();
    assert!(count >= 2);
    let loads = saves + count + 6;
    assert_eq!(words[loads], words[saves] | 0x00400000);
    let mut w = Window::reserve(1).unwrap();
    for (at, value) in [
        (poll + 1, words[poll + 1] ^ 32), // disabled edge lands inside reloads
        (loads, words[loads] ^ 1),        // wrong register
        (saves, words[saves] & !0x1ff000), // writes saved FP
        (saves + 1, words[saves]),        // duplicate root
    ] {
        let mut bad = text.clone();
        bad[4 * at..4 * at + 4].copy_from_slice(&value.to_le_bytes());
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    w.install_arm64(&text, &maps).unwrap();
}

fn allocation_revocation() {
    let mut w = Window::reserve(1).unwrap();
    let leaf = install(&mut w, 1);
    let replacement = install(&mut w, 3);
    w.bind(0, leaf).unwrap();
    let (text, maps) = unit(380);
    let active = w.install_arm64(&text, &maps).unwrap();
    let baseline = w.entry(active + 1);
    assert_ne!(w.entry(active), baseline);
    w.conses = egcl_runtime::heap::ConsSpace::new(2);
    let root = w.conses.cons(22, 44).unwrap();
    w.conses.cons(0, 0).unwrap();
    let (out, changed) =
        unsafe { w.invoke_rebinding(active, &[root; 3], &mut [], active, 0, replacement) }.unwrap();
    assert!(changed);
    assert_eq!(w.entry(active), baseline);
    assert_eq!(w.last_deopts, 1);
    let values = out.unwrap();
    assert_eq!(values.len(), 2);
    let moved = values[0];
    assert_ne!(moved, root);
    assert_eq!(w.conses.fields(moved), Some((22, 44)));
    assert_eq!(w.conses.fields(values[1]), Some((moved, moved)));
    assert_eq!(w.conses.nursery_bytes(), 32);

    // Erase just the poll barrier and its relocation. Preserve the call
    // barrier, mapped poll, helper and offsets of all later instructions.
    let mut bad = text.clone();
    let mut records = maps.clone();
    let record = (44..records.len())
        .step_by(12)
        .find(|&i| records[i + 4..i + 8] == 2u32.to_le_bytes())
        .unwrap();
    let pc = u32::from_le_bytes(records[record..record + 4].try_into().unwrap()) as usize;
    assert_eq!(pc, w.metadata(active).unwrap().polls[0] as usize + 8);
    records.drain(record..record + 12);
    let cbz = u32::from_le_bytes(bad[pc + 8..pc + 12].try_into().unwrap());
    let skip = 0x14000000 | ((cbz >> 5) & 0x7ffff);
    for word in bad[pc..pc + 8].chunks_exact_mut(4) {
        word.copy_from_slice(&0xd503201fu32.to_le_bytes());
    }
    bad[pc + 8..pc + 12].copy_from_slice(&skip.to_le_bytes());
    assert!(w.install_arm64(&bad, &records).is_err());
    println!("AArch64 allocation poll revocation passed");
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
    if std::env::args().nth(2).as_deref() == Some("snapshot") {
        // The paired T2 and T1 bodies share unit-relative map offsets.
        use std::io::Write;
        let mut w = Window::reserve(2).unwrap();
        let leaf = install(&mut w, 1);
        w.bind(0, leaf).unwrap();
        let (raw, maps) = unit(2);
        let caller = w.install_arm64(&raw, &maps).unwrap();
        let text = [w.text(caller).unwrap(), w.text(caller + 1).unwrap()].concat();
        assert_eq!(text.len(), raw.len());
        assert_ne!(text, raw);
        std::io::stdout().lock().write_all(&text).unwrap();
        return;
    }
    if std::env::args().nth(2).as_deref() == Some("train") {
        return train();
    }
    reject_bad_poll_saves();
    callable::check();
    closures::check(install);
    println!("AArch64 moving closures passed");
    reject_bad_recovery();
    allocation_revocation();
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
    let floats = [363, 364].map(|id| install(&mut loops, id));
    let exit = install(&mut loops, 365);
    single::check(&mut loops, &floats, exit);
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
    let entries = [227,228,229].map(|id| install(&mut loops,id));
    rotation::entry_guards(&mut loops,entries);
    let [high, spill] = [230, 231].map(|id| install(&mut loops, id));
    rotation::entry_guards(&mut loops, [entries[0], high, spill]);
    println!("AArch64 hoisted vector and fixnum guards passed");
    println!("AArch64 SSA rotation, grouping, side exits and recovery passed");
    osr();
    keywords();
    profiles();
    inline_recovery();
    process_environment();
    transfers();
    packets();
    let mut w = Window::reserve(2).unwrap();
    let (text, maps) = unit(1);
    let leaf = w.install_arm64(&text, &maps).unwrap();
    w.bind(0, leaf).unwrap();
    let (text, maps) = unit(3);
    let replacement = w.install_arm64(&text, &maps).unwrap();
    let (text, maps) = unit(2);
    for at in [0, 4, 8, 12] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    let mut extra = maps.clone();
    extra[52] = 6; // five initialized words plus an uninitialized alignment word
    assert!(w.install_arm64(&text, &extra).is_err());
    for i in (44..maps.len()).step_by(12) {
        let mut bad = maps.clone();
        bad[i] ^= 4;
        assert!(w.install_arm64(&text, &bad).is_err());
    }
    let caller = w.install_arm64(&text, &maps).unwrap();
    let canonical = caller + 1;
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
    assert_eq!(w.entry(canonical), original);
    assert_eq!(w.entry(caller), original);
    assert_eq!(values.unwrap(), [roots[0], roots[0], 6]);
    assert_eq!(w.last_deopts, 1);
    let [n, x, y, z] =
        unsafe { w.invoke_with_gc(caller, &[roots[0], 4, 2], Some(&mut roots)) }.unwrap();
    assert_eq!([n, x, y, z], [3, 34, roots[0], 6]);
    assert_eq!(w.last_deopts, 0);
    // Rebind at the active poll before the call. The seventh incoming
    // argument and first argument alias a moving object across recovery.
    w.bind(0, leaf).unwrap();
    let (text, maps) = unit(4);
    let active = w.install_arm64(&text, &maps).unwrap();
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
    assert_eq!(w.last_deopts, 1);
    println!("AArch64 installed calls, moving GC, arithmetic fallback and redefinition passed");
}

fn install(w: &mut Window, id: usize) -> usize {
    let (text, maps) = unit(id);
    w.install_arm64(&text, &maps).unwrap_or_else(|err| panic!("unit {id}: {err:?}"))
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
    let (text, maps) = unit(6);
    let record = (44..maps.len())
        .step_by(12)
        .find(|&i| maps[i + 4] == 5)
        .unwrap();
    let pc = u32::from_le_bytes(maps[record..record + 4].try_into().unwrap()) as usize;
    for at in [pc, pc + 4, pc + 8] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    let mut bad = maps.clone();
    bad[record + 4] = 3;
    assert!(w.install_arm64(&text, &bad).is_err());
    let saved = w.install_arm64(&text, &maps).unwrap();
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
    assert_eq!(w.last_deopts, 1);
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
        let file = format!("{}/unit{id}.text", std::env::args().nth(1).unwrap());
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
    let (text, maps) = unit(13);
    let owner_move = text
        .chunks_exact(4)
        .position(|insn| insn == 0xaa1d03e1u32.to_le_bytes())
        .unwrap()
        * 4;
    for offset in [owner_move, owner_move + 4] {
        let mut bad = text.clone();
        bad[offset] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    let owner = w.install_arm64(&text, &maps).unwrap();
    let cell = w.conses.cons(10, 10).unwrap();
    let (res, changed) =
        unsafe { w.invoke_rebinding(owner, &[cell], &mut [], old, 0, new) }.unwrap();
    assert!(changed);
    assert_eq!(w.last_deopts, 1);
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
        assert_eq!(w.last_deopts, 1, "exceptional return bypassed revocation");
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

fn inline_recovery() {
    let mut w = Window::with_symbols(3, 1).unwrap();
    for id in [341, 342] {
        let mut window = Window::with_symbols(1, 1).unwrap();
        let child = install(&mut window, 340);
        window.bind(0, child).unwrap();
        let parent = install(&mut window, id);
        let replacement = install(&mut window, 343);
        let (text, maps) = unit(id + 10);
        let hot = window.install_arm64_path(&text, &maps, &[parent, child]).unwrap();
        branching::check(&mut window, hot, replacement, id == 342);
    }
    let leaf = install(&mut w, 33);
    w.bind(1, leaf).unwrap();
    let middle = install(&mut w, 32);
    w.bind(0, middle).unwrap();
    let root = install(&mut w, 31);
    let new_middle = install(&mut w, 37);
    let new_leaf = install(&mut w, 38);
    let half = w.numbers.rational(1, 2).unwrap();
    let caller = install(&mut w, 131);
    let (text, maps) = unit(132);
    let selected = w.install_arm64_path(&text, &maps, &[caller, leaf]).unwrap();
    publication::check(&mut w, caller, leaf, new_leaf, selected);
    assert!(w.metadata(selected).unwrap().returns.is_empty());
    for (arg, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
        let result = unsafe { w.invoke_values(selected, &[arg], None) }.unwrap();
        assert_eq!(unsafe { rational_parts(result[0]) }, Some(expected));
        assert_eq!(&result[1..], &[2]);
        assert_eq!(w.last_deopts, exits);
    }
    w.bind(1, new_leaf).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(selected, &[4], None) }.unwrap(),
        [84, 0]
    );
    assert_eq!(w.last_deopts, 1);
    w.bind(1, leaf).unwrap();
    for id in 34..=36 {
        let (text, maps) = unit(id);
        let originals = [root, middle, leaf];
        assert!(
            w.install_arm64_path(&text, &maps, &[root, middle, new_leaf])
                .is_err()
        );
        assert!(
            w.install_arm64_path(&text, &maps, &[root, leaf, middle])
                .is_err()
        );
        let record = |kind| {
            (44..maps.len())
                .step_by(12)
                .find(|&i| maps[i + 4] == kind)
                .unwrap()
        };
        let jump =
            u32::from_le_bytes(maps[record(11)..record(11) + 4].try_into().unwrap()) as usize;
        // ADR, page pair, branch, child frame link, FP adjustment and SP.
        for at in (jump - 4..=jump + 20).step_by(4) {
            let mut bad = text.clone();
            bad[at] ^= 1;
            assert!(
                w.install_arm64_path(&bad, &maps, &originals).is_err(),
                "offset {at}"
            );
        }
        for at in [
            record(7),
            record(8) + 8,
            record(9) + 8,
            record(11) + 4,
            record(12) + 8,
        ] {
            let mut bad = maps.clone();
            bad[at] ^= 1;
            assert!(
                w.install_arm64_path(&text, &bad, &originals).is_err(),
                "record {at}"
            );
        }
        let hot = w
            .install_arm64_path(&text, &maps, &[root, middle, leaf])
            .unwrap();
        assert!(w.metadata(hot).unwrap().returns.is_empty());
        for (input, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
            let old = w.conses.cons(22, 44).unwrap();
            let values = unsafe { w.invoke_values(hot, &[input, old], Some(&mut [])) }.unwrap();
            assert_eq!(w.last_deopts, exits);
            assert_eq!(values.len(), 4);
            assert_eq!(unsafe { rational_parts(values[0]) }, Some(expected));
            assert_ne!(values[1], old);
            assert_eq!(values[1], values[3]);
            assert_eq!(w.conses.fields(values[1]), Some((22, 44)));
            assert_eq!(values[2], 2);
        }
        // MOST-POSITIVE-FIXNUM + 1 deopts and resumes with a bignum.
        let result = unsafe { w.invoke(hot, &[isize::MAX as usize - 1, 0]) }.unwrap();
        let sum = unsafe { egcl_runtime::data::exact(result[1]) }.unwrap();
        assert_eq!(sum.num.to_i128(), Some(1 << 62));
        assert_eq!(w.last_deopts, 1);
        // Rebind inside the recovered leaf. Suspended T1 callers must
        // keep their original continuations until this invocation returns.
        let old = w.conses.cons(30, 32).unwrap();
        let (res, changed) =
            unsafe { w.invoke_rebinding(hot, &[half, old], &mut [], leaf, 1, new_leaf) }.unwrap();
        assert!(changed);
        let values = res.unwrap();
        assert_eq!(unsafe { rational_parts(values[0]) }, Some((3, 2)));
        assert_eq!(values[1], values[3]);
        assert_eq!(w.conses.fields(values[1]), Some((30, 32)));
        assert_eq!(values[2], 2);
        assert_eq!(w.last_deopts, 1);
        assert_eq!(
            unsafe { w.invoke_values(hot, &[4, 6], Some(&mut [])) }.unwrap(),
            [84, 6, 0, 6]
        );
        assert_eq!(w.last_deopts, 1);
        w.bind(1, leaf).unwrap();
        w.bind(0, new_middle).unwrap();
        assert_eq!(
            unsafe { w.invoke_values(hot, &[4, 6], Some(&mut [])) }.unwrap(),
            [6, 4, 0, 6]
        );
        assert_eq!(w.last_deopts, 1);
        w.bind(0, middle).unwrap();
    }
    println!("AArch64 three-frame inline recovery and guard misses passed");
}

#[path = "../osr.rs"]
mod activation;

fn osr() {
    let mut w = Window::with_symbols(1, 1).unwrap();
    let (text, maps) = unit(301);
    let mut adjustments = 0;
    for (i, word) in text.chunks_exact(4).enumerate() {
        if word == 0xf94003e9u32.to_le_bytes() {
            adjustments += 1;
            for at in [4 * i, 4 * i + 4, 4 * i + 8] {
                let mut bad = text.clone();
                bad[at] ^= 1;
                assert!(w.install_arm64(&bad, &maps).is_err(), "resize at {at}");
            }
        }
    }
    assert!(adjustments >= 2);
    for at in [12, 16, 20, 24, 28, 32, 36, 40] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err(), "entry at {at}");
    }
    let hot = install(&mut w, 301);
    let base = w.arm64_osr_baseline(hot).unwrap();
    assert!(w.metadata(hot).unwrap().frame.size > w.metadata(base).unwrap().frame.size);
    let site = w.metadata(base).unwrap().osr_sources[0].operation;
    let (out, stats) = unsafe { w.invoke_osr(base, &[20], hot, site, 3) }.unwrap();
    assert_eq!(out.unwrap(), [40]);
    assert_eq!((stats.entries, w.last_deopts), (1, 0));
    let half = w.numbers.rational(1, 2).unwrap();
    let (out, stats) = unsafe { w.invoke_osr(base, &[20, half], hot, site, 3) }.unwrap();
    assert_eq!(unsafe { rational_parts(out.unwrap()[0]) }, Some((5, 1)));
    assert_eq!((stats.entries, w.last_deopts), (9, 8));

    let hot = install(&mut w, 302);
    let base = w.arm64_osr_baseline(hot).unwrap();
    let site = w.metadata(base).unwrap().osr_sources[0].operation;
    let args = [20, 0, 0, 0, 0, 0, 6, 14];
    for (argc, expected) in [(6, 42), (7, 62), (8, 74)] {
        let (out, stats) = unsafe { w.invoke_osr(base, &args[..argc], hot, site, 3) }.unwrap();
        assert_eq!(out.unwrap(), [expected]);
        assert_eq!((stats.entries, w.last_deopts), (1, 0));
    }
    println!("AArch64 optional register and stack arguments across OSR and deopt passed");
    let hot = install(&mut w, 303);
    let base = w.arm64_osr_baseline(hot).unwrap();
    w.bind(0, base).unwrap();
    let caller = install(&mut w, 304);
    activation::rest(&mut w, base, hot, caller);
    let (text, maps) = unit(305);
    let save = text
        .chunks_exact(4)
        .position(|x| x == 0xd100c3ffu32.to_le_bytes())
        .unwrap();
    for i in save..=save + 12 {
        let mut bad = text.clone();
        bad[4 * i] ^= 1;
        assert!(
            w.install_arm64(&bad, &maps).is_err(),
            "rest helper word {i}"
        );
    }
    let hot = install(&mut w, 305);
    let base = w.arm64_osr_baseline(hot).unwrap();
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
        let (text, maps) = unit(id);
        let record = |kind| {
            (44..maps.len())
                .step_by(12)
                .find(|&i| maps[i + 4] == kind)
                .unwrap()
        };
        let pc = |kind| {
            let i = record(kind);
            u32::from_le_bytes(maps[i..i + 4].try_into().unwrap()) as usize
        };
        let branch = (pc(14)..text.len())
            .step_by(4)
            .find(|&at| text[at + 3] >> 2 == 5)
            .unwrap();
        for at in [pc(14), pc(14) + 4, pc(14) + 8, branch, pc(15), pc(15) + 16] {
            let mut bad = text.clone();
            bad[at] ^= 1;
            assert!(w.install_arm64(&bad, &maps).is_err(), "byte {at}");
        }
        for kind in [13, 14, 15] {
            let mut bad = maps.clone();
            bad[record(kind) + 8] ^= 1;
            assert!(w.install_arm64(&text, &bad).is_err());
        }
        let mut bad = text.clone();
        bad[pc(15) + 16] ^= 32; // valid MOVZ, wrong packet depth
        assert!(w.install_arm64(&bad, &maps).is_err());
        let hot = install(&mut w, id);
        let base = w.arm64_osr_baseline(hot).unwrap();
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
    let hot = install(&mut w, 44);
    let base = w.arm64_osr_baseline(hot).unwrap();
    let other = install(&mut w, 44);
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
    let hot = install(&mut w, 42);
    let base = w.arm64_osr_baseline(hot).unwrap();
    w.bind(0, base).unwrap();
    let callers = [45, 46, 48].map(|id| install(&mut w, id));
    activation::protected(&mut w, base, hot, callers);

    let hot = install(&mut w, 49);
    let base = w.arm64_osr_baseline(hot).unwrap();
    activation::local(&mut w, base, hot);
    let hot = install(&mut w, 50);
    let base = w.arm64_osr_baseline(hot).unwrap();
    activation::lexical(&mut w, base, hot);
    println!("AArch64 protected GO and RETURN-FROM through OSR passed");
    println!("AArch64 local catch and cleanup through OSR passed");
    let (text, maps) = unit(47);
    assert!(w.install_arm64_recursive(&text, &maps, 0).is_err());
    let mut w = Window::reserve(1).unwrap();
    assert!(w.install_arm64(&text, &maps).is_err());
    let hot = w.install_arm64_recursive(&text, &maps, 0).unwrap();
    let base = w.arm64_osr_baseline(hot).unwrap();
    activation::recursive(&mut w, base, hot);
    println!("AArch64 recursive activation selection and protected OSR passed");
    println!("AArch64 loop imports, moving packets and 128 OSR/deopt round trips passed");
}

fn keywords() {
    // Straddle a page boundary so both the ADRP and scaled LDR matter.
    let mut w = Window::with_symbols(511, 5).unwrap();
    let [truth, x, second, allow, other] = [0, 1, 2, 3, 4].map(|i| w.symbol(i).unwrap());
    let nil = w.conses.nil();
    let (text, maps) = unit(306);
    let record = (44..maps.len())
        .step_by(12)
        .find(|&i| maps[i + 4] == 16)
        .unwrap();
    let pc = u32::from_le_bytes(maps[record..record + 4].try_into().unwrap()) as usize;
    for at in [pc, pc + 4] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    for (field, value) in [(4, 1u32), (8, 5)] {
        let mut bad = maps.clone();
        bad[record + field..record + field + 4].copy_from_slice(&value.to_le_bytes());
        assert!(w.install_arm64(&text, &bad).is_err());
    }
    let [probe, strict, permissive, empty, named_allow] =
        [306, 307, 308, 309, 310].map(|id| install(&mut w, id));
    let base = w.arm64_osr_baseline(probe).unwrap();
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

    let mut check = |hot, args: &[usize], expected: Result<&[usize], usize>| {
        for body in [w.arm64_osr_baseline(hot).unwrap(), hot] {
            let result = unsafe { w.invoke_values(body, args, Some(&mut [])) };
            assert_eq!(result.as_deref().map_err(|e| *e), expected);
        }
    };
    check(probe, &[6], Ok(&[8, nil, 12, nil, 20, nil]));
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
    let (text, maps) = unit(311);
    let record = (44..maps.len())
        .step_by(12)
        .find(|&i| maps[i + 4] == 18)
        .unwrap();
    let pc = u32::from_le_bytes(maps[record..record + 4].try_into().unwrap()) as usize;
    for at in (pc..pc + 40).step_by(4) {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    for (field, value) in [(4, 17u32), (8, 0)] {
        let mut bad = maps.clone();
        bad[record + field..record + field + 4].copy_from_slice(&value.to_le_bytes());
        assert!(w.install_arm64(&text, &bad).is_err());
    }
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
    let trips = counts(PROFILE_TRIPS);
    assert_eq!(trips.heat, 1024);
    assert_eq!(trips.keys, [0, 2, 0, 4]);
    assert!(trips.hits[1] > 0 && trips.hits[3] > 0);
    let branches = counts(PROFILE_BRANCH);
    assert_eq!(branches.heat, 10240);
    assert!((683..=1280).contains(&branches.hits.iter().sum::<u32>()));
    assert!((22..=64).contains(&trips.hits.iter().sum::<u32>()));
    assert_eq!(branches.keys, [1, 2, 0, 0]);
    assert!(branches.hits[0] > 0 && branches.hits[1] > 0);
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
        .map(|(s, row)| (s.operation, row.heat, row.keys))
        .collect();
    assert_eq!(loops, [(11, 5, [0, 2, 0, 0])]);
    println!("AArch64 recursive T1 trip and branch sampling passed");
}

fn train() {
    use egcl_runtime::abi::{PROFILE_CALL, PROFILE_TAGS};
    let mut w = Window::with_symbols(2, 1).unwrap();
    let leaf = install(&mut w, 33);
    w.bind(1, leaf).unwrap();
    for (id, kind) in [(131, 19), (33, 20)] {
        let (text, maps) = unit(id);
        let record = (44..maps.len())
            .step_by(12)
            .find(|&i| maps[i + 4] == kind)
            .unwrap();
        let pc = u32::from_le_bytes(maps[record..record + 4].try_into().unwrap()) as usize;
        let mut bad = maps.clone();
        bad[record + 8] ^= 64;
        assert!(
            w.install_arm64(&text, &bad).is_err(),
            "wrong Core sample site"
        );
        for at in [pc + 8, pc + 36, pc + 40] {
            let mut bad = text.clone();
            bad[at] ^= 1;
            assert!(
                w.install_arm64(&bad, &maps).is_err(),
                "damaged sampler {id} at {at}"
            );
        }
    }
    let caller = install(&mut w, 131);
    let invoke = |w: &mut Window, n| {
        for i in 0..n {
            let out = unsafe { w.invoke_values(caller, &[i * 2], None) }.unwrap();
            assert_eq!(out, [i * 2 + 2, 2]);
        }
    };
    invoke(&mut w, 12000);
    println!("{}", w.drain_profile_batch());
    let revisions = [33, 322, 323, 324, 325, 326].map(|id| install(&mut w, id));
    for body in revisions {
        w.bind(1, body).unwrap();
        invoke(&mut w, 2000);
    }
    println!("{}", w.drain_profile_batch());

    for id in [341, 342] {
        let mut window = Window::with_symbols(1, 1).unwrap();
        let child = install(&mut window, 340);
        window.bind(0, child).unwrap();
        let parent = install(&mut window, id);
        for _ in 0..12000 {
            let out = unsafe { window.invoke_values(parent, &[6, 4, 8], None) }.unwrap();
            assert_eq!(out, [10, if id == 342 { 8 } else { 10 }, 8, 8]);
        }
        println!("{}", window.drain_profile_batch());
    }

    // Refill all bins in a fresh epoch and check their numeric identities.
    for body in revisions {
        w.bind(1, body).unwrap();
        invoke(&mut w, 100);
    }
    let batch = w.drain_profiles();
    let (_, calls) = batch.iter().find(|(s, _)| s.kind == PROFILE_CALL).unwrap();
    assert_eq!(calls.heat, 600);
    assert_eq!(calls.keys, [1, 2, 3, 4].map(|r| (33u64 << 32) | r));
    assert!(calls.other > 0);
    let (_, tags) = batch
        .iter()
        .find(|(s, _)| s.kind == PROFILE_TAGS && s.operation == 5 && s.revision == 1)
        .unwrap();
    assert_eq!(tags.keys, [1, 0, 0, 0]);

    // The first observation after a drain is always sampled.
    w.bind(1, leaf).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    let out = unsafe { w.invoke_values(caller, &[half], None) }.unwrap();
    assert_eq!(unsafe { rational_parts(out[0]) }, Some((3, 2)));
    assert_eq!(out[1], 2);
    let batch = w.drain_profiles();
    let (_, tags) = batch
        .iter()
        .find(|(s, _)| s.kind == PROFILE_TAGS && s.operation == 5 && s.revision == 1)
        .unwrap();
    assert_eq!(
        tags.keys,
        [1 + (u64::from(egcl_runtime::abi::HEAP_TAG) << 4), 0, 0, 0]
    );
}
