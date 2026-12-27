// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#![cfg(all(target_arch = "x86_64", target_os = "linux"))]
use egcl_runtime::{
    abi::FIRST_INSTANCE_LAYOUT,
    code::Window,
    object::{LoadError, Phase, verify},
};
use std::{collections::HashMap, fs, process::Command};

#[path = "../../tests/targets/array.rs"]
mod array;
#[path = "../../tests/targets/branching.rs"]
mod branching;
#[path = "../../tests/targets/closures.rs"]
mod closures;
#[path = "../../tests/targets/pressure.rs"]
mod pressure;
#[path = "../../tests/targets/publication.rs"]
mod publication;
#[path = "../../tests/targets/rotation.rs"]
mod rotation;
#[path = "../../tests/targets/single.rs"]
mod single;

fn fixtures() -> HashMap<String, Vec<u8>> {
    struct FixtureDir(std::path::PathBuf);
    impl Drop for FixtureDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    let nonce = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let path = std::env::temp_dir().join(format!("egcl-test-{}-{nonce}", std::process::id()));
    fs::create_dir(&path).unwrap();
    let _guard = FixtureDir(path.clone());
    let result = Command::new("sbcl")
        .args([
            "--noinform",
            "--no-sysinit",
            "--no-userinit",
            "--load",
            concat!(env!("OUT_DIR"), "/abi.lisp"),
            "--load",
            "../compiler/core.lisp",
            "--load",
            "../compiler/template.lisp",
            "--script",
            "tests/fixtures.lisp",
        ])
        .arg(format!("{}/", path.display()))
        .status()
        .unwrap();
    assert!(result.success());
    let files = fs::read_dir(&path)
        .unwrap()
        .map(|entry| {
            let file = entry.unwrap();
            (
                file.file_name().into_string().unwrap(),
                fs::read(file.path()).unwrap(),
            )
        })
        .collect::<HashMap<_, _>>();
    assert!(!files.contains_key("COMPILE-ONLY"));

    files
}

fn check_type_branch(files: &HashMap<String, Vec<u8>>) {
    for (name, expected) in [("TYPE-TRUE", 16), ("TYPE-FALSE", 18)] {
        let mut w = Window::with_symbols(1, 1).unwrap();
        let base = w.install(verify(&files["TYPE-BRANCH"]).unwrap()).unwrap();
        w.bind(0, base).unwrap();
        for (x, result) in [(4, 16), (100, 18)] {
            assert_eq!(
                unsafe { w.invoke_values(base, &[x, 16, 18], None) }.unwrap(),
                [result]
            );
        }
        let job = w.begin_compilation(0, base, &[]).unwrap();
        let hot = w
            .install_compilation(&job, verify(&files[name]).unwrap())
            .unwrap();
        w.promote(job, hot).unwrap();
        for x in [4, 100] {
            assert_eq!(
                unsafe { w.invoke_values(hot, &[x, 16, 18], None) }.unwrap(),
                [expected]
            );
            assert_eq!(w.last_deopts, 1);
        }
    }
}

#[test]
fn native_pipeline() {
    let files = fixtures();
    check_thread_entry(&files);
    check_parked_parent(&files);
    check_entry_clear(&files);
    check_type_branch(&files);
    check_layout_guard(&files["char-layout"]);
    check_values(&files);
    check_recovery(&files);
    check_control(&files);
    check_bindings(&files);
    check_lexical_transfers(&files);
    check_moving_gc(&files);
    check_split_gc(&files);
    check_register_arguments(&files);
    check_result_list(&files);
    check_values_list(&files);
    check_apply(&files);
    check_rest(&files);
    check_tail_invokes(&files);
    check_tail_calls(&files);
    check_stack_arguments(&files);
    check_argument_ranges(&files);
    check_structure_guard(&files);
    check_packed_reader(&files);
    check_native_cards(&files);
    check_octet_guard(&files);
    array::check(&mut Window::reserve(1).unwrap(), |w, id| {
        let body = |tier| verify(&files[&format!("ARRAY-{tier}-{id}")]).unwrap();
        let base = w.install(body("BASE")).unwrap();
        w.install_specialized(body("HOT"), base, &[]).unwrap()
    });
    check_literal_roots(&files);
    let mut w = Window::reserve(2).unwrap();
    let read = w.install(verify(&files["PARENT-X"]).unwrap()).unwrap();
    let make = w.install(verify(&files["MAKE-CHILD"]).unwrap()).unwrap();
    let child = unsafe { w.invoke(make, &[8, 10]) }.unwrap()[1];
    assert_eq!(unsafe { w.invoke(read, &[child]) }.unwrap()[1], 8);
    check_argument_vectors(&files);
    check_allocation_poll(&files["STACK-ONLY"], None);
    check_allocation_poll(&files["STACK-ONLY"], Some(&files["STACK-ONLY-T2"]));
    check_mixed_packing(&files);
    check_profile(&files);
    check_pruned_ssa(&files);
    check_assigned(&files);
    check_list_leaves(&files);
    check_borrowed_aggregates(&files);
    check_rooted_pair(&files);
    check_shared_pair(&files);
    check_rest_homes(&files);
    check_double_arrays(&files);
    check_double_arithmetic(&files);
    check_double_recovery(&files);
    check_live_graph(&files);
    check_graph_exit(&files);
    check_downward_capture(&files);
    check_borrowed_instances(&files);
    check_borrowed_buffers(&files);
    check_inline_recovery(&files);
    check_grouped_inline(&files, "GROUP-INLINE", 4);
    check_grouped_inline(&files, "GROUP-VECTOR", 2);
    check_osr(&files);
    check_suspended_callers(&files);
    check_dynamic_exit(&files);
    check_revoked_catch(&files);
    {
        let mut w = Window::reserve(1).unwrap();
        let base = w.install(verify(&files["DECLARED-BASE"]).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(&files["DECLARED-HOT"]).unwrap(), base, &[])
            .unwrap();
        for id in [base, hot] {
            let sum = unsafe { w.invoke_values(id, &[6, 4, 8], None) }.unwrap();
            assert_eq!(sum, [28]);
            // Overflow on the second iteration. The accumulator must resume
            // at the failed addition, with the first iteration complete.
            let start = isize::MAX as usize - 3;
            let big = unsafe { w.invoke_values(id, &[6, start, 2], None) }.unwrap()[0];
            assert_eq!(integer_value(big), Some((1i128 << 62) + 1));
            // A bignum on entry must take the baseline path.
            let next = unsafe { w.invoke_values(id, &[2, big, 4], None) }.unwrap()[0];
            assert_eq!(integer_value(next), Some((1i128 << 62) + 3));
        }
    }
    {
        use std::arch::asm;
        let mut w = Window::reserve(1).unwrap();
        let base = w.install(verify(&files["MIXED-BASE"]).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(&files["MIXED-HOT"]).unwrap(), base, &[])
            .unwrap();
        // Round down and flush subnormals in the host. Lisp must still
        // round ties to even, preserve subnormals and restore host flags.
        let hostile = 0xbfa1u32;
        let tag = egcl_runtime::abi::SINGLE_TAG as usize;
        for (n, bits, expected) in [(16_777_219, 0, 0x4b800002), (0, 1, 1)] {
            let v = w.conses.vector(2, n * 2).unwrap();
            assert!(w.conses.store_element(v, 1, (bits << 32) | tag));
            let mut saved = 0u32;
            let mut seen = 0u32;
            let values = unsafe {
                asm!("stmxcsr [{}]", "ldmxcsr [{}]", in(reg) &mut saved, in(reg) &hostile);
                let result = w.invoke_values(hot, &[v], None);
                asm!("stmxcsr [{}]", "ldmxcsr [{}]", in(reg) &mut seen, in(reg) &saved);
                result
            };
            assert_eq!(seen, hostile);
            assert_eq!(values.unwrap(), [(expected << 32) | tag, v]);
        }
    }
    let mut loops = Window::reserve(1).unwrap();
    check_spill_publication(&files);
    let base = loops
        .install(verify(&files["SPILL-CHAIN-T1"]).unwrap())
        .unwrap();
    let hot = loops
        .install_specialized(verify(&files["SPILL-CHAIN-T2"]).unwrap(), base, &[])
        .unwrap();
    pressure::check(&mut loops, [base, hot]);
    let base = loops.install(verify(&files["PREFIX-T1"]).unwrap()).unwrap();
    let hot = loops
        .install_specialized(verify(&files["PREFIX-T2"]).unwrap(), base, &[])
        .unwrap();
    pressure::prefix(&mut loops, [base, hot]);
    let base = loops.install(verify(&files["ROTATE-T1"]).unwrap()).unwrap();
    let [off, on] = ["ROTATE-OFF", "ROTATE-ON"].map(|key| {
        loops
            .install_specialized(verify(&files[key]).unwrap(), base, &[])
            .unwrap()
    });
    rotation::check(&mut loops, [base, off, on]);
    let base = loops.install(verify(&files["GROUP-T1"]).unwrap()).unwrap();
    let hot = loops
        .install_specialized(verify(&files["GROUP-T2"]).unwrap(), base, &[])
        .unwrap();
    rotation::grouped(&mut loops, [base, hot], false);
    let profiled = loops
        .install_specialized(verify(&files["GROUP-PROFILE"]).unwrap(), base, &[])
        .unwrap();
    rotation::grouped(&mut loops, [base, profiled], true);
    {
        use iced_x86::{Decoder, DecoderOptions, Mnemonic::*};
        let low = isize::MIN as usize;
        let high = isize::MAX as usize - 1;
        for (id, branch) in [(hot, Ja), (profiled, Jbe)] {
            let ops = Decoder::new(64, loops.text(id).unwrap(), DecoderOptions::NONE)
                .into_iter()
                .map(|i| i.mnemonic())
                .collect::<Vec<_>>();
            assert!(ops.windows(4).any(|s| s == [Sub, Jge, Cmp, branch]));
            // Either direction overflows signed subtraction. Only the
            // ascending interval should enter the body and fault on AREF.
            let v = loops.conses.vector(1, 2).unwrap();
            let got = unsafe { loops.invoke(id, &[high, low, 0, v, 6]) }.unwrap();
            assert_eq!(got, [3, 6, high, v]);
            assert_eq!(unsafe { loops.invoke(id, &[low, high, 0, v, 6]) }, Err(2));
        }
    }
    let base = loops
        .install(verify(&files["SV-ENTRY-BASE"]).unwrap())
        .unwrap();
    for name in ["SV-ENTRY-HOT", "SV-ENTRY-SPILL"] {
        let hot = loops
            .install_specialized(verify(&files[name]).unwrap(), base, &[])
            .unwrap();
        // Exactly one poll on a singleton. Later collections can reuse
        // the original address, so test repeated reads separately.
        for len in [1, 7] {
            let initial = loops.conses.vector(len, 6).unwrap();
            let mut root = [initial];
            let values = unsafe { loops.invoke_values(hot, &[initial], Some(&mut root)) }.unwrap();
            assert_eq!(values, [6 * len, root[0]]);
            if len == 1 {
                assert_ne!(root[0], initial);
            }
            assert_eq!(loops.last_deopts, 0);
        }
        // A zero-trip string is valid even though it misses the guard.
        let empty = loops.conses.string("").unwrap();
        assert_eq!(
            unsafe { loops.invoke_values(hot, &[empty], None) }.unwrap(),
            [0, empty]
        );
        assert_eq!(loops.last_deopts, 1);
    }
    let base = loops
        .install(verify(&files["ENTRY-BASE"]).unwrap())
        .unwrap();
    let [scalar, group, high, spill] = ["ENTRY-SCALAR", "ENTRY-GROUP", "ENTRY-HIGH", "ENTRY-SPILL"]
        .map(|key| {
            loops
                .install_specialized(verify(&files[key]).unwrap(), base, &[])
                .unwrap()
        });
    rotation::entry_guards(&mut loops, [base, scalar, group]);
    rotation::entry_guards(&mut loops, [base, high, spill]);
    let base = loops
        .install(verify(&files["EXTREME-T1"]).unwrap())
        .unwrap();
    let hot = loops
        .install_specialized(verify(&files["EXTREME-T2"]).unwrap(), base, &[])
        .unwrap();
    rotation::extremes(&mut loops, [base, hot]);
    let base = loops.install(verify(&files["BOUND-T1"]).unwrap()).unwrap();
    let hot = loops
        .install_specialized(verify(&files["BOUND-T2"]).unwrap(), base, &[])
        .unwrap();
    rotation::changing_bound(&mut loops, [base, hot]);
    check_callable_identity(&files);
    check_indirect_profiles(&files);
    closures::check(|w, id| {
        w.install(verify(&files[&format!("CLOSURE-{id}")]).unwrap())
            .unwrap()
    });
    check_publication(&files);
    check_active_poll(&files);
    check_outlined_poll(&files["ROTATE-OFF"]);
    check_exit_records(&files);
    check_assigned_guards(&files);
    check_guard_chain(&files);
    check_reader_exit(&files);
    check_ssa(&files["SSA"], &files["ADD"]);
    check_offset(&files["SSA"], &files["ADD"]);
    check_library(&files["WHEN"], &files["UNLESS"]);
    check_kernels(&files);
    check_declared(&files);
    check_loop_codegen(&files);
    check_unroll(&files);
    let mut floats = Window::reserve(1).unwrap();
    let mut bindings = Window::with_symbols(1, 1).unwrap();
    let scopes =
        ["PROGV-T1", "PROGV-T2"].map(|key| bindings.install(verify(&files[key]).unwrap()).unwrap());
    single::progv(&mut bindings, &scopes);
    let reads =
        ["U16LE-T1", "U16LE-T2"].map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::u16le(&mut floats, &reads);
    let products = ["PRODUCT-T1", "PRODUCT-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::products(&mut floats, &products);
    let shifts =
        ["SHIFT-T1", "SHIFT-T2"].map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::right_shifts(&mut floats, &shifts);
    for (reg, sar) in [(2, [0x48, 0xc1, 0xfa, 10]), (8, [0x49, 0xc1, 0xf8, 10])] {
        let file = &files[&format!("SHIFT-TIED-{reg}")];
        let id = floats.install(verify(file).unwrap()).unwrap();
        assert!(floats.text(id).unwrap().windows(4).any(|w| w == sar));
        for x in [-1025i128, 1 << 40, -(1 << 91), 1 << 91] {
            let factors = if x.abs() > 1 << 62 {
                [((x >> 45) as usize) << 1, 1 << 46]
            } else {
                [(x as usize) << 1, 2]
            };
            let word = unsafe { floats.invoke(products[0], &factors) }.unwrap()[1];
            let result = unsafe { floats.invoke(id, &[word]) }.unwrap();
            assert_eq!(integer_value(result[1]), Some(x >> 20));
        }
    }
    for mask in [
        -(1i128 << 30) - 1,
        -(1 << 30),
        -65,
        -64,
        0,
        63,
        64,
        1023,
        (1 << 30) - 1,
        1 << 30,
    ] {
        let file = &files[&format!("MASK-IMMEDIATE-{mask}")];
        let id = floats.install(verify(file).unwrap()).unwrap();
        let text = floats.text(id).unwrap();
        if mask == -64 {
            assert!(text.windows(4).any(|w| w == [0x48, 0x83, 0xe0, 0x80]));
        } else if mask == 1023 {
            assert!(
                text.windows(7)
                    .any(|w| w == [0x48, 0x81, 0xe0, 0xfe, 7, 0, 0])
            );
        }
        for x in [-(1i128 << 91), -1025, -1, 0, 1025, 1 << 91] {
            let word = if x.abs() > 1 << 62 {
                let factors = [((x >> 45) as usize) << 1, 1 << 46];
                unsafe { floats.invoke(products[0], &factors) }.unwrap()[1]
            } else {
                (x as usize) << 1
            };
            let [n, masked, original, neighbour] =
                unsafe { floats.invoke(id, &[word, 82]) }.unwrap();
            assert_eq!((n, original, neighbour), (3, word, 82));
            assert_eq!(integer_value(masked), Some(x & mask));
        }
        let nil = floats.conses.nil();
        assert!(unsafe { floats.invoke(id, &[nil, 82]) }.is_err());
    }
    let id = floats
        .install(verify(&files["WIDE-UNSIGNED"]).unwrap())
        .unwrap();
    for (x, expected) in [
        (0, 1),
        (65535, 1),
        (65536, 2),
        (4294967293, 2),
        (4294967294, 3),
        (4294967295, 4),
        (usize::MAX, 4),
    ] {
        assert_eq!(
            unsafe { floats.invoke(id, &[x << 1]) }.unwrap()[1],
            expected << 1
        );
    }
    let nil = floats.conses.nil();
    assert_eq!(unsafe { floats.invoke(id, &[nil]) }.unwrap()[1], 8);
    let id = floats
        .install(verify(&files["SHIFT-BOUNDED"]).unwrap())
        .unwrap();
    for x in [0i64, 1, 2, -1, -(1 << 62), (1 << 62) - 1] {
        let result = unsafe { floats.invoke(id, &[(x as usize) << 1]) }.unwrap();
        let expected = ((x & ((1 << 62) - 1)) >> 1) + 1;
        assert_eq!(result[1], (expected as usize) << 1);
    }
    let id = floats
        .install(verify(&files["SHIFT-LIVE"]).unwrap())
        .unwrap();
    let text = floats.text(id).unwrap();
    assert!(
        text.windows(5).any(|w| w == [0x4f, 0x8d, 0x64, 0x2d, 0])
            || text.windows(4).any(|w| w == [0x4f, 0x8d, 0x2c, 0x24]),
        "{text:02x?}"
    );
    for x in [0, 1, 255, 256, 511, usize::MAX] {
        let value = unsafe { floats.invoke(id, &[x << 1]) }.unwrap();
        assert_eq!((value[1], value[2]), ((x & 255) << 2, (x & 255) << 1));
    }
    let id = floats
        .install(verify(&files["SHIFT-BYTE"]).unwrap())
        .unwrap();
    for (byte, n, expected) in [
        (255, 54, 510usize << 54),
        (255, 55, nil),
        (1, 55, 2usize << 55),
        (1, 62, nil),
        (0, 62, 0),
        (0, 63, nil),
        (255, -1, 254),
        (255, -63, nil),
    ] {
        let args = [byte << 1, (n as usize) << 1];
        assert_eq!(unsafe { floats.invoke(id, &args) }.unwrap()[1], expected);
    }
    assert_eq!(unsafe { floats.invoke(id, &[510, nil]) }.unwrap()[1], nil);
    let id = floats
        .install(verify(&files["SHIFT-LOOP"]).unwrap())
        .unwrap();
    for x in [0, 1, 2, 3, usize::MAX] {
        let value = unsafe { floats.invoke(id, &[x << 1]) }.unwrap()[1];
        assert_eq!(value, if x & 1 == 0 { 0 } else { 65534 << 1 });
    }
    let id = floats
        .install(verify(&files["SHIFT-LEFT-BOUNDED"]).unwrap())
        .unwrap();
    for x in [0i64, 1, 255, 256, -1, -(1 << 62), (1 << 62) - 1] {
        let tagged = (x as usize) << 1;
        let result = unsafe { floats.invoke(id, &[tagged]) }.unwrap();
        assert_eq!((result[1], result[2]), ((tagged & 510) << 8, tagged));
    }
    for count in [10, 64] {
        let file = &files[&format!("SHIFT-KNOWN-{count}")];
        let id = floats.install(verify(file).unwrap()).unwrap();
        let result = unsafe { floats.invoke(id, &[]) };
        let expected = ((-1025i128 >> count) as usize) << 1;
        assert_eq!(
            result.map(|r| (r[0], r[1])),
            Ok((1, expected)),
            "shift by {count}"
        );
    }
    for count in [0, 1, 10, 62, 63, 64, -1] {
        let file = &files[&format!("SHIFT-IMMEDIATE-{count}")];
        let id = floats.install(verify(file).unwrap()).unwrap();
        if (1..=62).contains(&count) {
            let sar = [0x48, 0xc1, 0xf8, count as u8];
            assert!(floats.text(id).unwrap().windows(4).any(|w| w == sar));
        }
        for x in [
            -(1i128 << 91),
            -(1 << 62),
            -1025,
            -1,
            0,
            1025,
            (1 << 62) - 1,
            1 << 91,
        ] {
            let word = if let Some(word) = floats.numbers.rational(x, 1) {
                word
            } else {
                // Construct the managed bignum by multiplying two fixnums.
                let factors = [((x >> 45) as usize) << 1, 1 << 46];
                unsafe { floats.invoke(products[0], &factors) }.unwrap()[1]
            };
            assert_eq!(integer_value(word), Some(x));
            let result = unsafe { floats.invoke(id, &[word, 82]) };
            if count < 0 {
                assert!(result.is_err());
            } else {
                let [n, shifted, original, neighbour] = result.unwrap();
                assert_eq!((n, original, neighbour), (3, word, 82));
                assert_eq!(integer_value(shifted), Some(x >> count));
            }
        }
        let nil = floats.conses.nil();
        assert!(unsafe { floats.invoke(id, &[nil, 82]) }.is_err());
    }
    let chars = ["CHARACTER-T1", "CHARACTER-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::characters(&mut floats, &chars);
    let sums = ["GENERIC-HOMES", "GENERIC-0", "GENERIC-1", "GENERIC-2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::generic_sum(&mut floats, &sums);
    let before = hit_counts(&floats, sums[0], 3);
    let after = hit_counts(&floats, sums[3], 3);
    eprintln!("Generic +/- (instructions, frame accesses) {before:?} -> {after:?}");
    assert!(after.0 < before.0 && after.1 < before.1);
    // Run unspecialized arithmetic directly, without a guard exit to T1.
    let mut numbers = Window::reserve(1).unwrap();
    // A returning declaration-error helper must still fail closed.
    for name in ["NUMERIC-FAILURE", "NUMERIC-FAILURE-T2"] {
        let body = numbers.install(verify(&files[name]).unwrap()).unwrap();
        assert_eq!(unsafe { numbers.invoke(body, &[]) }, Err(4));
    }
    let nil = numbers.conses.nil();
    let min = 1usize << 63;
    let max = min - 2;
    for (side, name) in ["NUMERIC-LEFT", "NUMERIC-RIGHT"].iter().enumerate() {
        let handler = numbers.install(verify(&files[*name]).unwrap()).unwrap();
        numbers.bind(0, handler).unwrap();
        let id = numbers
            .install(verify(&files["GENERIC-LINKED"]).unwrap())
            .unwrap();
        let big = unsafe { numbers.invoke(id, &[max, 16, 0]) }.unwrap()[1];
        assert_eq!(integer_value(big), Some((1i128 << 62) + 7));
        let homes = numbers
            .install(verify(&files["BIT-AND-HOMES"]).unwrap())
            .unwrap();
        for name in ["BIT-AND-0", "BIT-AND-1", "BIT-AND-2"] {
            let body = numbers.install(verify(&files[name]).unwrap()).unwrap();
            if name == "BIT-AND-2" {
                let before = hit_counts(&numbers, homes, 3);
                let after = hit_counts(&numbers, body, 3);
                eprintln!("Generic LOGAND {before:?} -> {after:?}");
                assert!(after.1 < before.1);
            }
            for inputs in [[14, 6, 2], [big, 6, 2], [14, big, 2], [14, 6, big]] {
                let result = unsafe { numbers.invoke_values(body, &inputs, None) }.unwrap();
                let expected = if inputs[2] == big { 6 } else { 2 };
                assert_eq!(result, [expected, inputs[0], inputs[1]]);
            }
            let minus_one = (-2isize) as usize;
            let args = [minus_one, big, big];
            let result = unsafe { numbers.invoke_values(body, &args, None) }.unwrap();
            assert_eq!(integer_value(result[0]), Some((1i128 << 62) + 7));
            assert_eq!(&result[1..], &args[..2]);
            for (inputs, operands) in [([nil, 6, 2], [nil, 6]), ([12, 6, nil], [4, nil])] {
                let result = unsafe { numbers.invoke_values(body, &inputs, None) }.unwrap();
                assert_eq!(result, [operands[side]]);
            }
        }
        assert_eq!(hit_counts(&numbers, id, 3), after);
        // Overflow no longer reaches the handler. It resumes with a bignum.
        for (inputs, sum) in [([max, 2, 0], 1i128 << 62), ([min, 0, 2], -(1i128 << 62) - 1)] {
            let result = unsafe { numbers.invoke_values(id, &inputs, None) }.unwrap();
            assert_eq!(integer_value(result[0]), Some(sum));
            assert_eq!(&result[1..], &inputs[..2]);
        }
        for (inputs, operands) in [([nil, 6, 0], [nil, 6]), ([4, 6, nil], [10, nil])] {
            // Trusted fixture and tagged fixnums or NIL. The probe returns
            // one of the two original operands instead of signalling.
            let result = unsafe { numbers.invoke_values(id, &inputs, None) }.unwrap();
            assert_eq!(result, [operands[side]]);
        }
    }
    check_seven(&mut numbers, &files);
    let ratios = ["RATIONAL-T1", "RATIONAL-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::rationals(&mut floats, &ratios);
    let complexes = ["COMPLEX-T1", "COMPLEX-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::complexes(&mut floats, &complexes);
    let doubles = ["F64-CAST-T1", "F64-CAST-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::doubles(&mut floats, &doubles);
    let casts = ["F32-CAST-T1", "F32-CAST-T2"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::casts(&mut floats, &casts);
    let ids = ["F32-TEMPLATE", "F32-SSA", "F32-ASSIGNED"]
        .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    let base = floats
        .install(verify(&files["F32-EXIT-T1"]).unwrap())
        .unwrap();
    let exit = floats
        .install_specialized(verify(&files["F32-EXIT-T2"]).unwrap(), base, &[])
        .unwrap();
    single::check(&mut floats, &ids, exit);
    let pressure = [
        "F32-PRESSURE-T1",
        "F32-PRESSURE-0",
        "F32-PRESSURE-1",
        "F32-PRESSURE-2",
    ]
    .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    let reuse = [
        "F32-REUSE-T1",
        "F32-REUSE-0",
        "F32-REUSE-1",
        "F32-REUSE-2",
        "F32-REUSE-3",
        "F32-REUSE-4",
    ]
    .map(|key| floats.install(verify(&files[key]).unwrap()).unwrap());
    single::reuse(&mut floats, &reuse);
    single::pressure(&mut floats, &pressure);
    check_source(
        &files["BIAS-FORM"],
        &files["WITH-BIAS"],
        &files["ADD"],
        &files["EXAMPLE"],
        &files["ENDPOINTS"],
    );
    for (key, compact) in [("caller", false), ("compact-caller", true)] {
        check_linkage(
            &files["add1"],
            &files["add2"],
            files[key].clone(),
            &files["wrong"],
            compact,
        );
    }
    for (key, compact) in [("record65535", true), ("record65536", false)] {
        let object = &files[key];
        assert_eq!(object[51] & 128 != 0, compact);
        verify(object).unwrap();
    }
    let mut changes = Window::reserve(1).unwrap();
    for (body, expected) in [(&files["BEFORE-CHANGE"], 6), (&files["AFTER-CHANGE"], 18)] {
        let f = changes.install(verify(body).unwrap()).unwrap();
        // Constant-returning seed functions with no calls or memory reads.
        unsafe {
            assert_eq!(changes.invoke(f, &[]).unwrap()[1], expected);
        }
    }
}

fn check_parked_parent(files: &HashMap<String, Vec<u8>>) {
    #[cfg(target_arch = "x86_64")]
    {
        let mut w = Window::with_symbols(1, 1).unwrap();
        let child = w.install(verify(&files["FIBER-CHILD"]).unwrap()).unwrap();
        w.bind(0, child).unwrap();
        let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
        let pair = w.install(verify(&files["FIBER-PAIR"]).unwrap()).unwrap();
        let before = [12, 24].map(|n| w.conses.cons(n, 42).unwrap());
        let closures = before.map(|v| unsafe { w.invoke_values(make, &[v], None) }.unwrap()[0]);
        let result = unsafe { w.invoke_values(pair, &closures, Some(&mut [])) }.unwrap();
        assert_eq!(result.len(), 2);
        for i in 0..2 {
            let (payload, carrier) = w.conses.fields(result[i]).unwrap();
            assert_eq!(carrier, 0, "both fibers run on the invoking OS thread");
            assert_ne!(payload, before[i]);
            assert_eq!(w.conses.fields(payload), Some(([12, 24][i], 42)));
        }
    }
    check_handoff(files, "TEAM-CHILD", "TEAM-PARK");
    check_handoff(files, "THREAD-CHILD", "THREAD-PARK");
}

fn check_handoff(files: &HashMap<String, Vec<u8>>, worker: &str, caller: &str) {
    let mut w = Window::with_symbols(1, 1).unwrap();
    let child = w.install(verify(&files[worker]).unwrap()).unwrap();
    w.bind(0, child).unwrap();
    let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
    let parent = w.install(verify(&files[caller]).unwrap()).unwrap();
    let pairs = [2, 4, 6, 8, 10].map(|v| w.conses.cons(v, 42).unwrap());
    let closure = unsafe { w.invoke_values(make, &[pairs[3]], None) }.unwrap()[0];
    let mut outside = [pairs[4]];
    let result = unsafe {
        w.invoke_values(
            parent,
            &[closure, pairs[0], pairs[1], pairs[2]],
            Some(&mut outside),
        )
    }
    .unwrap();
    assert_eq!(result.len(), 5);
    assert_eq!(result[4], 123 << 1);
    for (i, &value) in result[..4].iter().chain(&outside).enumerate() {
        assert_ne!(value, pairs[i]);
        assert_eq!(w.conses.fields(value), Some((2 * (i + 1), 42)));
    }

    // An unmatched transfer on the child cannot bypass parent writeback.
    if caller == "TEAM-PARK" {
        return;
    }
    let escape = w.install(verify(&files["THREAD-ESCAPE"]).unwrap()).unwrap();
    w.bind(0, escape).unwrap();
    let closure = unsafe { w.invoke_values(make, &[12], None) }.unwrap()[0];
    let only = w.conses.cons(24, 30).unwrap();
    let mut roots = [only];
    assert_eq!(
        unsafe { w.invoke_values(parent, &[closure, 2, 4, 6], Some(&mut roots)) },
        Err(5)
    );
    assert_ne!(roots[0], only);
    assert_eq!(w.conses.fields(roots[0]), Some((24, 30)));
}

fn check_thread_entry(files: &HashMap<String, Vec<u8>>) {
    for name in ["THREAD-RETURN", "THREAD-EMPTY"] {
        let mut w = Window::reserve(1).unwrap();
        let body = w.install(verify(&files[name]).unwrap()).unwrap();
        w.bind(0, body).unwrap();
        let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
        let pair = w.conses.cons(12, 42).unwrap();
        let closure = unsafe { w.invoke_values(make, &[pair], None) }.unwrap()[0];
        // In the returning case only the worker's mapped environment
        // keeps the pair alive. The empty case also tests outside roots.
        let hash = w.conses.identity_hash(pair).unwrap();
        let mut roots = if name == "THREAD-EMPTY" {
            vec![pair, closure]
        } else {
            vec![]
        };
        let primary = std::thread::scope(|scope| {
            let handle =
                unsafe { w.spawn_scoped(scope, "test-worker", closure, &mut roots) }.unwrap();
            assert_ne!(handle.thread().id(), std::thread::current().id());
            assert_eq!(handle.thread().name(), Some("test-worker"));
            handle.join().unwrap().unwrap()
        });
        let mut result = if name == "THREAD-RETURN" {
            primary
        } else {
            assert_eq!(primary, w.conses.nil());
            assert_ne!(roots[1], closure);
            roots[0]
        };
        assert_ne!(result, pair);
        assert_eq!(w.conses.fields(result), Some((12, 42)));
        w.conses
            .collect(std::slice::from_mut(&mut result), true)
            .unwrap();
        assert_eq!(w.conses.identity_hash(result), Some(hash));
        assert_eq!(w.conses.fields(result), Some((12, 42)));
    }
}

fn check_entry_clear(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    for n in [7, 8, 9, 382, 383, 384, 385, 1021] {
        let id = w
            .install(verify(&files[&format!("CLEAR-{n}")]).unwrap())
            .unwrap();
        let code = w.text(id).unwrap();
        assert_eq!(code.windows(3).any(|b| b == [0xf3, 0x48, 0xab]), n >= 384);
        assert_eq!(
            code.windows(3).any(|b| b == [0x0f, 0x57, 0xc0]),
            (8..384).contains(&n)
        );
        for args in [&[42, 84][..], &[42][..]] {
            // The poll walks all tagged homes including the unused ones.
            let result = unsafe { w.invoke_values(id, args, Some(&mut [])) }.unwrap();
            assert_eq!(
                result,
                [
                    42,
                    if args.len() == 2 { 84 } else { 0 },
                    args.len() * 2,
                    0,
                    0
                ]
            );
        }
    }
    let rest = w.install(verify(&files["CLEAR-REST"]).unwrap()).unwrap();
    w.bind(0, rest).unwrap();
    let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
    let invoke = w.install(verify(&files["CLOSURE-542"]).unwrap()).unwrap();
    // Capture a value in the home next to the count. The first incoming
    // argument has to survive until the rest packet is saved.
    let closure = unsafe { w.invoke_values(make, &[24], None) }.unwrap()[0];
    let result = unsafe { w.invoke_values(invoke, &[closure, 36], Some(&mut [])) }.unwrap();
    assert_eq!(result, [24, 36, 2, 0]);
}

fn check_packed_reader(files: &HashMap<String, Vec<u8>>) {
    // The guard needs a callable identity that does not exist yet
    // when the caller is installed. Rebinding must take the slow call.
    let caller = verify(&files["PACKED-CALLER"]).unwrap();
    assert_eq!(caller.guard_definitions().collect::<Vec<_>>(), [2]);
    let newer = verify(&files["PACKED-REPLACEMENT"]).unwrap();
    assert!(matches!(
        Window::link_compiler(vec![caller, newer], 0, &[], 0, &[]),
        Err(LoadError::Fixup)
    ));
    let caller = verify(&files["PACKED-CALLER"]).unwrap();
    let reader = verify(&files["PACKED-READER"]).unwrap();
    let mut w = Window::link_compiler(vec![caller, reader], 0, &[], 0, &[]).unwrap();
    check_rx(w.entry(0).unwrap());
    let object = w.conses.instance(FIRST_INSTANCE_LAYOUT, &[22, 44]).unwrap();
    let next = w.install(verify(&files["PACKED-REPLACEMENT"]).unwrap()).unwrap();
    // SAFETY: the caller accepts a tagged instance and both callees are unary.
    unsafe {
        assert_eq!(w.invoke(0, &[object]).unwrap()[1], 44);
        w.bind(1, next).unwrap();
        assert_eq!(w.invoke(0, &[object]).unwrap()[1], object);
        w.bind(1, 1).unwrap();
        assert_eq!(w.invoke(0, &[object]).unwrap()[1], 44);
    }
}

fn check_mixed_packing(files: &HashMap<String, Vec<u8>>) {
    // Give these fixtures consecutive definition numbers in the unit.
    let objects: Vec<_> = ["add1", "caller", "PROFILE", "add1", "caller"]
        .iter()
        .enumerate()
        .map(|(slot, key)| {
            let mut bytes = files[*key].clone();
            bytes[28..32].copy_from_slice(&(slot as u32 + 1).to_le_bytes());
            bytes
        })
        .collect();
    let bodies = objects.iter().map(|obj| verify(obj).unwrap()).collect();
    let mut w = Window::link_compiler(bodies, 0, &[], 0, &[]).unwrap();
    for slot in [0, 3] {
        let first = w.entry(slot).unwrap();
        assert_eq!(first % 4096, 0);
        assert_eq!(
            w.entry(slot + 1).unwrap() - first,
            w.text(slot).unwrap().len().next_multiple_of(16)
        );
        assert!(!w.has_entry_profile(slot));
        check_rx(first);
    }
    assert!(w.has_entry_profile(2));
    check_rx(w.entry(2).unwrap());
    // SAFETY: Both callers use the verified fixnum leaf in slot zero.
    unsafe {
        assert_eq!(w.invoke(2, &[0, 20]).unwrap()[..3], [2, 20, 20]);
        assert_eq!(w.invoke(4, &[80]), Ok([3, 84, 82, 80]));
    }
    assert!(w.hot_sites().is_empty());
    assert!(w.drain_profiles().iter().any(|(site, counts)| {
        site.definition == 3 && site.kind == egcl_runtime::abi::PROFILE_ENTRY && counts.heat == 1
    }));
}

fn check_linkage(one: &[u8], two: &[u8], caller: Vec<u8>, wrong: &[u8], compact: bool) {
    // Fresh compiler units share RX pages. A later live install must start
    // on its own page and preserve both the old code and the linkage cell.
    let mut packed = Window::link_compiler(
        vec![verify(one).unwrap(), verify(&caller).unwrap()],
        0,
        &[],
        0,
        &[],
    )
    .unwrap();
    let first = packed.entry(0).unwrap();
    let second = packed.entry(1).unwrap();
    assert_eq!(
        second - first,
        packed.text(0).unwrap().len().next_multiple_of(16)
    );
    assert_eq!(first / 4096, second / 4096);
    check_rx(second);
    // SAFETY: These fixtures only call the verified fixnum leaf in slot 0.
    unsafe {
        assert_eq!(packed.invoke(1, &[80]), Ok([3, 84, 82, 80]));
        let next = packed.install(verify(two).unwrap()).unwrap();
        assert_eq!(packed.entry(next).unwrap() % 4096, 0);
        packed.bind(0, next).unwrap();
        assert_eq!(packed.invoke(1, &[80]), Ok([3, 88, 84, 80]));
        assert_eq!(packed.invoke(0, &[80]).unwrap()[1], 82);
    }
    drop(packed);
    for end in 0..caller.len() {
        assert!(verify(&caller[..end]).is_err());
    }
    assert_eq!(caller[51] & 128 != 0, compact);
    for index in [0, 1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14] {
        let mut bad = caller.clone();
        bad[index * 4..][..4].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(verify(&bad).is_err(), "word {index}");
    }
    let word = |i: usize| u32::from_le_bytes(caller[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
    if compact {
        let first_return = 60 + 5 * (word(12) & 0x7fff_ffff);
        let first_resume = first_return + 4 * word(13);
        for at in [51, 60, 62, first_return, first_resume + 2, first_resume + 8] {
            let mut bad = caller.clone();
            bad[at] ^= if at == 51 { 128 } else { 255 };
            assert!(verify(&bad).is_err(), "byte {at}");
        }
    } else {
        let first_return = 15 + 3 * word(12);
        let first_resume = first_return + word(13);
        for (index, value) in [
            (15, u32::MAX as usize),
            (16, u32::MAX as usize),
            (17, u32::MAX as usize),
            (18, word(15)), // overlapping patch fields
            (first_return, word(first_return) + 1),
            (first_resume + 1, 3),                          // unsupported phase
            (first_resume + 5, word(first_resume + 5) - 1), // before the store completes
            (first_resume + 6, word(first_resume)),         // duplicate resume key
        ] {
            let mut bad = caller.clone();
            bad[index * 4..][..4].copy_from_slice(&(value as u32).to_le_bytes());
            assert!(verify(&bad).is_err(), "word {index}");
        }
    }
    let mut window = Window::reserve(1).unwrap();
    assert_eq!(
        window.install(verify(&caller).unwrap()),
        Err(LoadError::Undefined(0))
    );
    let first = window.install(verify(one).unwrap()).unwrap();
    window.bind(0, first).unwrap();
    let id = window.install(verify(&caller).unwrap()).unwrap();
    let meta = window.metadata(id).unwrap();
    assert_eq!(meta.definition, 2);
    assert_eq!(meta.returns.len(), 2);
    assert_eq!(
        meta.resumes
            .iter()
            .filter(|s| s.phase == Phase::AfterCall)
            .map(|s| s.operation)
            .collect::<Vec<_>>(),
        [10, 11]
    );
    check_rx(window.entry(id).unwrap());
    let fail = window.install(verify(wrong).unwrap()).unwrap();
    // The test emitter produces only bounded leaf arithmetic and two calls
    // with tagged fixnums. No fixture can collect or escape the test window.
    unsafe {
        assert_eq!(window.invoke(id, &[80]), Ok([3, 84, 82, 80]));
        assert_eq!(window.invoke(id, &[]), Err(1));
        assert_eq!(window.invoke(fail, &[]), Err(1));
        assert_eq!(
            window.invoke(first, &[i64::MAX as usize - 1]).unwrap()[1],
            (-2isize) as usize
        );
        let second = window.install(verify(two).unwrap()).unwrap();
        window.bind(0, second).unwrap();
        assert_eq!(window.invoke(id, &[80]), Ok([3, 88, 84, 80]));
        assert_eq!(window.invoke(first, &[80]).unwrap()[1], 82);
    }
}

fn check_rx(pc: usize) {
    let maps = fs::read_to_string("/proc/self/maps").unwrap();
    assert!(maps.lines().any(|line| {
        let (start, end) = line
            .split_whitespace()
            .next()
            .unwrap()
            .split_once('-')
            .unwrap();
        (usize::from_str_radix(start, 16).unwrap()..usize::from_str_radix(end, 16).unwrap())
            .contains(&pc)
            && line.contains(" r-xp ")
    }));
}

fn check_source(helper: &[u8], expander: &[u8], add: &[u8], example: &[u8], endpoints: &[u8]) {
    let mut w = Window::reserve(2).unwrap();
    let helper = w.install(verify(helper).unwrap()).unwrap();
    w.bind(0, helper).unwrap();
    let expander = w.install(verify(expander).unwrap()).unwrap();
    let add = w.install(verify(add).unwrap()).unwrap();
    w.bind(1, add).unwrap();
    let example = w.install(verify(example).unwrap()).unwrap();
    let endpoints = w.install(verify(endpoints).unwrap()).unwrap();
    let nil = w.conses.nil();
    let last = w.conses.cons(14, nil).unwrap();
    let args = w.conses.cons(90, last).unwrap();
    let form = w.conses.cons(92, args).unwrap();
    // Trusted seed source, acyclic calls, small bounded allocation and
    // initialized tags. The expander copies opaque operator and value words.
    unsafe {
        let expansion = w.invoke(expander, &[form, nil]).unwrap()[1];
        let (op, tail) = w.conses.fields(expansion).unwrap();
        let (value, tail) = w.conses.fields(tail).unwrap();
        assert_eq!((op, value, w.conses.fields(tail)), (90, 14, Some((6, nil))));
        assert_eq!(w.invoke(expander, &[args, nil]), Err(1));
        assert_eq!(w.invoke(example, &[68]).unwrap()[1], 84);
        assert_eq!(w.invoke(example, &[0]).unwrap()[1], 16);
        assert_eq!(w.invoke(example, &[nil]).unwrap()[1], (-14isize) as usize);
        // Overflow resumes with a bignum instead of failing.
        let big = w.invoke(example, &[i64::MAX as usize - 1]).unwrap()[1];
        assert_eq!(integer_value(big), Some((1 << 62) + 7));
        assert_eq!(w.invoke(endpoints, &[0]), Err(2));
        let pair = w.invoke(endpoints, &[nil]).unwrap()[1];
        let (head, tail) = w.conses.fields(pair).unwrap();
        assert_eq!((head, w.conses.fields(tail)), (nil, Some((nil, nil))));
        while w.conses.cons(0, nil).is_some() {}
        assert_eq!(w.invoke(endpoints, &[nil]), Err(3));
    }
}

fn check_library(when: &[u8], unless: &[u8]) {
    let mut missing = Window::reserve(1).unwrap();
    assert_eq!(
        missing.install(verify(when).unwrap()),
        Err(LoadError::Bounds)
    );
    let mut w = Window::with_symbols(0, 2).unwrap();
    let nil = w.conses.nil();
    // Host asserts this pool order from the seed library before writing code.
    let if_symbol = w.symbol(0).unwrap();
    let progn = w.symbol(1).unwrap();
    assert_ne!(if_symbol, progn);
    let end = w.conses.cons(6, nil).unwrap();
    let body = w.conses.cons(4, end).unwrap();
    let args = w.conses.cons(2, body).unwrap();
    let whole = w.conses.cons(nil, args).unwrap();
    for (bytes, inverted) in [(when, false), (unless, true)] {
        let expander = w.install(verify(bytes).unwrap()).unwrap();
        // Each trusted library expander receives a proper list. The operator
        // is unused and all newly constructed lists stay in this window.
        let expansion = unsafe { w.invoke(expander, &[whole, nil]) }.unwrap()[1];
        let (head, rest) = w.conses.fields(expansion).unwrap();
        let (test, rest) = w.conses.fields(rest).unwrap();
        let (yes, rest) = w.conses.fields(rest).unwrap();
        let (no, end) = w.conses.fields(rest).unwrap();
        assert_eq!((head, test, end), (if_symbol, 2, nil));
        let (active, inactive) = if inverted { (no, yes) } else { (yes, no) };
        assert_eq!(inactive, nil);
        assert_eq!(w.conses.fields(active), Some((progn, body)));
    }
}

fn check_offset(bytes: &[u8], add: &[u8]) {
    let mut w = Window::reserve(1).unwrap();
    let leaf = w
        .install_at_offset(verify(add).unwrap(), None, &[], 4095)
        .unwrap();
    w.bind(0, leaf).unwrap();
    assert_eq!(w.entry(leaf).unwrap() % 4096, 4095);
    assert_eq!(
        w.install_at_offset(verify(bytes).unwrap(), None, &[], 4096),
        Err(LoadError::Bounds)
    );
    let base = w.install(verify(bytes).unwrap()).unwrap();
    let id = w
        .install_at_offset(verify(bytes).unwrap(), Some(base), &[], 17)
        .unwrap();
    assert_eq!(w.entry(id).unwrap() - w.entry(base).unwrap(), 4096 + 17);
    // The same trusted caller and callee as check_ssa, crossing an RX page.
    assert_eq!(unsafe { w.invoke(id, &[8]) }.unwrap()[1], 18);
}

/// The value of a tagged fixnum or bignum that fits i128.
fn integer_value(v: usize) -> Option<i128> {
    let r = unsafe { egcl_runtime::data::exact(v) }?;
    if r.is_integer() { r.num.to_i128() } else { None }
}

fn check_grouped_inline(files: &HashMap<String, Vec<u8>>, name: &str, guards: usize) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic, Register};
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::reserve(1).unwrap();
    let leaf = w.install(body("GROUP-LEAF")).unwrap();
    w.bind(0, leaf).unwrap();
    let caller = w.install(body("GROUP-CALLER")).unwrap();
    let hot = w.install_specialized(body(name), caller, &[leaf]).unwrap();
    // Skip the six descriptor words after each inline exit jump.
    // Decoding these data bytes as instructions can consume the start
    // of the next basic block, including its binding check.
    let obj = &files[name];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let mut text = w.text(hot).unwrap().to_vec();
    for fix in (60..60 + 12 * word(48)).step_by(12) {
        let kind = word(fix + 4) as u32;
        if matches!(kind, egcl_runtime::abi::INLINE_CALL | egcl_runtime::abi::INLINE_LEAF) {
            let descriptor = word(fix) + 4;
            text[descriptor..descriptor + 24].fill(0x90);
        }
    }
    let checks = Decoder::new(64, &text, DecoderOptions::NONE)
        .into_iter()
        .filter(|i| {
            i.mnemonic() == Mnemonic::Cmp
                && i.op0_register() == Register::R11
                && i.is_ip_rel_memory_operand()
        })
        .count();
    assert_eq!(checks, guards, "{name}");
    let mut root = [w.conses.vector(12, 2).unwrap()];
    for n in 0..=12 {
        let got = unsafe { w.invoke_values(hot, &[2 * n, root[0], 6], Some(&mut root)) }.unwrap();
        assert_eq!(got, [6 + 2 * n, 2 * n, root[0]]);
        assert_eq!(w.last_deopts, 0);
    }
    let half = w.numbers.rational(1, 2).unwrap();
    for i in 4..8 {
        assert!(w.conses.store_element(root[0], i, half));
        let got = unsafe { w.invoke_values(hot, &[22, root[0], 6], None) }.unwrap();
        assert_eq!(
            unsafe { egcl_runtime::data::rational_parts(got[0]) },
            Some((27, 2))
        );
        assert_eq!(&got[1..], &[22, root[0]]);
        assert_eq!(w.last_deopts, 1);
        assert!(w.conses.store_element(root[0], i, 2));
        let seed = (isize::MAX as usize - 1) - i * 2;
        assert!(unsafe { w.invoke(hot, &[22, root[0], seed]) }.is_ok());
        assert_eq!(w.last_deopts, 1);
    }
    let sub = w.install(body("GROUP-NEW")).unwrap();
    w.bind(0, sub).unwrap();
    for n in [1, 11] {
        let got = unsafe { w.invoke_values(hot, &[2 * n, root[0], 30], None) }.unwrap();
        assert_eq!(got, [30 - 2 * n, 2 * n, root[0]]);
        assert_eq!(w.last_deopts, 1);
    }
}

fn check_double_arrays(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::data::double_bits;
    use iced_x86::{Decoder, DecoderOptions, Mnemonic};
    let mut w = Window::reserve(3).unwrap();
    let object = |name: &str| verify(&files[name]).unwrap();
    let make = w.install(object("F64-VECTOR")).unwrap();
    let write = w.install(object("F64-WRITE")).unwrap();
    let base = w.install(object("F64-DOT")).unwrap();
    let hot = w
        .install_specialized(object("F64-DOT-HOT"), base, &[])
        .unwrap();
    let ops = Decoder::new(64, w.text(hot).unwrap(), DecoderOptions::NONE)
        .into_iter()
        .map(|i| i.mnemonic())
        .collect::<Vec<_>>();
    use Mnemonic::{Add, Addsd, Cmp, Jb, Movsd, Mulsd};
    assert!(ops.windows(6).any(|seq| seq == [Movsd, Mulsd, Addsd, Add, Cmp, Jb]));
    for id in [base, hot] {
        for n in [0, 1, 32, 255, 256, 257, 513] {
            let x = w.conses.double(1.5).unwrap();
            let y = w.conses.double(0.5).unwrap();
            let a = unsafe { w.invoke_values(make, &[2 * n, x], None) }.unwrap()[0];
            let b = unsafe { w.invoke_values(make, &[2 * n, y], None) }.unwrap()[0];
            if n != 0 {
                assert!(unsafe { w.invoke_values(write, &[a, 0, 2], None) }.is_err());
                assert_eq!(
                    unsafe { w.invoke_values(write, &[a, 2 * n - 2, y], None) }.unwrap(),
                    [y]
                );
            }
            let expected = if n == 0 { 0.0 } else { n as f64 * 0.75 - 0.5 };
            let before = w.conses.object_bytes_since_gc();
            let result = unsafe { w.invoke_values(id, &[a, b], None) }.unwrap()[0];
            if id == hot {
                assert_eq!(w.conses.object_bytes_since_gc() - before, 16);
            }
            assert_eq!(unsafe { double_bits(result) }, Some(expected.to_bits()));
            let gc = unsafe { w.invoke_values(id, &[a, b], Some(&mut [])) }.unwrap()[0];
            assert_eq!(unsafe { double_bits(gc) }, Some(expected.to_bits()));
        }
        let x = w.conses.double(f64::MAX).unwrap();
        let a = unsafe { w.invoke_values(make, &[4, x], None) }.unwrap()[0];
        let b = unsafe { w.invoke_values(make, &[2, x], None) }.unwrap()[0];
        assert!(unsafe { w.invoke_values(id, &[a, b], None) }.is_err());
        assert!(unsafe { w.invoke_values(id, &[b, b], None) }.is_err());
    }
}

fn check_double_arithmetic(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::data::double_bits;
    use iced_x86::{Decoder, DecoderOptions, Mnemonic};
    let mut w = Window::reserve(1).unwrap();
    let object = |name: &str| verify(&files[name]).unwrap();
    let base = w.install(object("F64-CHAIN")).unwrap();
    let hot = w.install_specialized(object("F64-HOT"), base, &[]).unwrap();
    let ops = Decoder::new(64, w.text(hot).unwrap(), DecoderOptions::NONE)
        .into_iter()
        .map(|i| i.mnemonic())
        .collect::<Vec<_>>();
    assert_eq!(ops.iter().filter(|&&op| op == Mnemonic::Addsd).count(), 2);
    for (x, y) in [
        (1.5, 2.25),
        (-0.0, -0.0),
        (f64::from_bits(1), f64::from_bits(2)),
        (f64::MAX, f64::MAX),
        (f64::NAN, 1.),
    ] {
        let mut run = |id| {
            let args = [w.conses.double(x).unwrap(), w.conses.double(y).unwrap()];
            unsafe { w.invoke_values(id, &args, Some(&mut [])) }.map(|values| {
                assert_eq!(values.len(), 3);
                assert_eq!(values[1], values[2]);
                values
                    .into_iter()
                    .map(|v| unsafe { double_bits(v) }.unwrap())
                    .collect::<Vec<_>>()
            })
        };
        let result = run(hot);
        assert_eq!(result, run(base));
        if x.is_nan() {
            assert!(result.unwrap().into_iter().all(|b| f64::from_bits(b).is_nan()));
        }
    }
    assert_eq!(
        unsafe { w.invoke_values(hot, &[4, 6], None) }.unwrap(),
        [14, 10, 10]
    );
    let mut w = Window::reserve(2).unwrap();
    let poll = w.install(object("F64-POLL")).unwrap();
    w.bind(0, poll).unwrap();
    let base = w.install(object("F64-SUM")).unwrap();
    let hot = w
        .install_specialized(object("F64-SUM-HOT"), base, &[])
        .unwrap();
    for id in [base, hot] {
        let x = w.conses.double(-0.).unwrap();
        let y = w.conses.double(0.25).unwrap();
        let before = w.conses.object_bytes_since_gc();
        let result = unsafe { w.invoke_values(id, &[64, x, y], None) }.unwrap();
        assert_eq!(unsafe { double_bits(result[0]) }, Some(8_f64.to_bits()));
        let bytes = w.conses.object_bytes_since_gc() - before;
        assert_eq!(bytes, if id == hot { 16 } else { 32 * 16 });
        assert_eq!(
            unsafe { w.invoke_values(id, &[0, x, 2], None) }.unwrap(),
            [x]
        );
        assert_eq!(
            unsafe { w.invoke_values(id, &[10, 4, 6], None) }.unwrap(),
            [34]
        );
        for (n, x, y) in [(32, 1.125, -0.1), (3, -0., -0.), (7, 0., f64::from_bits(1))] {
            let args = [
                n * 2,
                w.conses.double(x).unwrap(),
                w.conses.double(y).unwrap(),
            ];
            let got = unsafe { w.invoke_values(id, &args, Some(&mut [])) }.unwrap();
            assert_eq!(
                unsafe { double_bits(got[0]) },
                Some((0..n).fold(x, |v, _| v + y).to_bits())
            );
        }
    }
    // The second update overflows after the first one succeeded.
    let mut overflow = |id| {
        let y = w.conses.double(f64::MAX).unwrap();
        let x = w.conses.double(0.).unwrap();
        unsafe { w.invoke_values(id, &[4, x, y], Some(&mut [])) }.unwrap_err()
    };
    assert_eq!(overflow(hot), overflow(base));
    let base = w.install(object("F64-ACROSS")).unwrap();
    let hot = w
        .install_specialized(object("F64-ACROSS-HOT"), base, &[])
        .unwrap();
    for id in [base, hot] {
        for mixed in [false, true] {
            let x = w.conses.double(1.125).unwrap();
            let y = if mixed {
                4
            } else {
                w.conses.double(2.).unwrap()
            };
            let before = w.conses.object_bytes_since_gc();
            let got = unsafe { w.invoke_values(id, &[x, y], None) }.unwrap();
            if !mixed {
                assert_eq!(
                    w.conses.object_bytes_since_gc() - before,
                    if id == hot { 0 } else { 16 }
                );
            }
            let moved = unsafe { w.invoke_values(id, &[x, y], Some(&mut [])) }.unwrap();
            assert_eq!(moved[..2], got[..2]);
            let got = moved;
            let bits = 3.125_f64.to_bits();
            assert_eq!(
                got[..2],
                [(bits as u32 as usize) << 1, (bits as usize >> 32) << 1]
            );
            assert_eq!(got[2], got[3]);
            assert_eq!(unsafe { double_bits(got[2]) }, Some(1.125_f64.to_bits()));
        }
    }
    let base = w.install(object("F64-ESCAPE")).unwrap();
    let hot = w
        .install_specialized(object("F64-ESCAPE-HOT"), base, &[])
        .unwrap();
    let delta = 2_f64.powi(-27);
    for id in [base, hot] {
        for (x, y, z) in [(1. + delta, 1. - delta, 1.), (3., 4., 2.)] {
            let args = [x, y, z].map(|v| w.conses.double(v).unwrap());
            let got = unsafe { w.invoke_values(id, &args, Some(&mut [])) }.unwrap();
            assert_eq!(got, [got[0]; 3]);
            assert_eq!(
                unsafe { double_bits(got[0]) },
                Some(((x * y - z) / z).to_bits())
            );
        }
    }
}

fn check_double_recovery(files: &HashMap<String, Vec<u8>>) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic};
    let mut w = Window::reserve(3).unwrap();
    let body = |key: &str| verify(&files[key]).unwrap();
    let read = w.install(body("D-READ")).unwrap();
    w.bind(0, read).unwrap();
    let base = w.install(body("D-PAIR")).unwrap();
    let local = w.install(body("D-LOCAL")).unwrap();
    let hot = w
        .install_specialized(body("D-PAIR-HOT"), base, &[read])
        .unwrap();
    let direct = w
        .install_specialized(body("D-LOCAL-HOT"), local, &[])
        .unwrap();
    // The cons cursor does not count boxed doubles. Check the actual
    // fall-through code for the allocation helper as well.
    let calls = |id| {
        Decoder::new(64, w.text(id).unwrap(), DecoderOptions::NONE)
            .into_iter()
            .take_while(|i| i.mnemonic() != Mnemonic::Ret)
            .filter(|i| i.mnemonic() == Mnemonic::Call)
            .count()
    };
    assert!(calls(local) > 0);
    assert_eq!((calls(direct), calls(hot)), (0, 0));
    let bits = [
        0_u64,
        1,
        0x8000_0000_0000_0000,
        0x7ff0_0000_0000_0000,
        0x7ff0_0000_0000_0001,
        0xfff8_dead_beef_1234,
        u64::MAX,
    ];
    let args = |v: u64| [(v as u32 as usize) << 1, ((v >> 32) as usize) << 1];
    let escape = w.install(body("PAIR-ESCAPE")).unwrap();
    for v in bits {
        let words = args(v);
        w.bind(0, read).unwrap();
        let before = w.conses.nursery_bytes();
        for (id, expected) in [(hot, words[1]), (direct, words[0])] {
            let got = unsafe { w.invoke_values(id, &words, Some(&mut [])) }.unwrap();
            assert_eq!(got, [expected]);
            assert_eq!(w.last_deopts, 0);
        }
        assert_eq!(before, w.conses.nursery_bytes());
        w.bind(0, escape).unwrap();
        let mut pair = unsafe { w.invoke_values(hot, &words, Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        w.conses.collect(&mut pair, false).unwrap();
        let (a, b) = w.conses.fields(pair[0]).unwrap();
        assert_eq!(a, b);
        assert_eq!(unsafe { egcl_runtime::data::double_bits(a) }, Some(v));
    }
    w.bind(0, read).unwrap();
    for invalid in [[1 << 33, 0], [0, usize::MAX - 1], [0, w.conses.nil()]] {
        for (slow, fast) in [(base, hot), (local, direct)] {
            let error = unsafe { w.invoke_values(slow, &invalid, None) }.unwrap_err();
            assert_eq!(unsafe { w.invoke_values(fast, &invalid, None) }, Err(error));
        }
    }
}

fn check_live_graph(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::code::{LiveRequest, LiveWorker};
    struct Worker<'a> {
        bytes: &'a [u8],
        offered: bool,
        accepted: bool,
        published: bool,
    }
    impl LiveWorker for Worker<'_> {
        fn check(&mut self, req: LiveRequest, _: &str) -> Option<Vec<u8>> {
            assert_eq!(req.definition, 2);
            (!std::mem::replace(&mut self.offered, true)).then(|| self.bytes.to_vec())
        }
        fn admitted(&mut self, _: LiveRequest, _: &str) {
            self.accepted = true;
        }
        fn published(&mut self, _: usize, _: u32, _: u32, _: u64) {
            self.published = true;
        }
    }

    for (osr, stale) in [(true, false), (true, true), (false, false), (false, true)] {
        let mut w = Window::reserve(2).unwrap();
        let body = |key: &str| verify(&files[key]).unwrap();
        let read = w.install(body("GRAPH-READ")).unwrap();
        w.bind(0, read).unwrap();
        let base = w
            .install(body(if osr { "GRAPH-BASE" } else { "GRAPH-COUNT" }))
            .unwrap();
        w.name_body(base, "GRAPH", false);
        w.bind(1, base).unwrap();
        let driver = w.install(body("GRAPH-DRIVE")).unwrap();
        let escape = w.install(body("PAIR-ESCAPE")).unwrap();
        if stale {
            w.bind(0, escape).unwrap();
        }
        let mut worker = Worker {
            bytes: &files[if osr { "GRAPH-OSR" } else { "GRAPH-HOT" }],
            offered: false,
            accepted: false,
            published: false,
        };
        let (entry, count) = if osr { (base, 20) } else { (driver, 2 * 32769) };
        let got = unsafe { w.invoke_live(entry, &[42, count], &mut worker, false) }.unwrap();
        assert!(worker.offered);
        assert_eq!(worker.accepted, !stale);
        assert_eq!(worker.published, osr && !stale);
        if stale {
            assert!(w.conses.element(got[0], 0).is_some());
            continue;
        }
        assert_eq!(got, [42]);
        w.bind(0, escape).unwrap();
        let out = unsafe { w.invoke_values(driver, &[44, 2], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        let child = w.conses.element(out[0], 0).unwrap();
        assert_eq!(w.conses.fields(child), Some((44, 2)));
    }
}
fn check_graph_exit(files: &HashMap<String, Vec<u8>>) {
    for osr in [false, true] {
        let mut w = Window::reserve(2).unwrap();
        let body = |key: &str| verify(&files[key]).unwrap();
        let read = w.install(body("GRAPH-READ")).unwrap();
        w.bind(0, read).unwrap();
        let base = w
            .install(body(if osr { "GRAPH-BASE" } else { "GRAPH-CALL" }))
            .unwrap();
        w.bind(1, base).unwrap();
        let hot = w
            .install_specialized(
                body(if osr { "GRAPH-OSR" } else { "GRAPH-HOT" }),
                base,
                &[read],
            )
            .unwrap();
        let run = |w: &mut Window, value| {
            let args = [value, 20];
            if osr {
                let (out, stats) = unsafe { w.invoke_osr(base, &args, hot, 3, 3) }.unwrap();
                assert_eq!(stats.entries, 1);
                out.unwrap()
            } else {
                unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap()
            }
        };
        let before = w.conses.nursery_bytes();
        assert_eq!(run(&mut w, 42), [42]);
        assert_eq!(w.conses.nursery_bytes(), before);
        assert_eq!(w.last_deopts, 0);
        let escape = w.install(body("PAIR-ESCAPE")).unwrap();
        w.bind(0, escape).unwrap();
        // The second allocation exhausts this nursery. The first cell
        // and the captured argument must both move before vector creation.
        if !osr {
            w.conses = egcl_runtime::heap::ConsSpace::new(3);
            w.conses.cons(0, 0).unwrap();
        }
        let input = w.conses.cons(22, 44).unwrap();
        let mut out = run(&mut w, input);
        assert_eq!(w.last_deopts, 1);
        assert_eq!(out.len(), 1);
        for _ in 0..2 {
            let child = w.conses.element(out[0], 0).unwrap();
            let pair = w.conses.element(out[0], 1).unwrap();
            assert_ne!(pair, child);
            assert_eq!(w.conses.fields(pair), Some((child, child)));
            let (moved, count) = w.conses.fields(child).unwrap();
            assert_ne!(moved, input);
            assert_eq!(w.conses.fields(moved), Some((22, 44)));
            assert_eq!(count, 20);
            w.conses.collect(&mut out, false).unwrap();
        }
    }
}

fn check_downward_capture(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(3).unwrap();
    let [sink, body] = ["DOWN-SINK", "DOWN-BODY"]
        .map(|key| w.install(verify(&files[key]).unwrap()).unwrap());
    w.bind(0, sink).unwrap();
    w.bind(1, body).unwrap();
    let caller = w.install(verify(&files["DOWN-CALL"]).unwrap()).unwrap();
    w.bind(2, caller).unwrap();
    let obj = verify(&files["DOWN-HOT"]).unwrap();
    let mut job = w.begin_compilation(2, caller, &[]).unwrap();
    w.capture_linked_guards(&mut job, &obj).unwrap();
    let hot = w.install_compilation(&job, obj).unwrap();
    w.promote(job, hot).unwrap();

    let child = w.conses.cons(42, 44).unwrap();
    let before = w.conses.nursery_bytes();
    let got = unsafe { w.invoke_values(hot, &[child], None) }.unwrap();
    assert_eq!(got, [child]);
    assert_eq!(w.last_deopts, 0);
    assert_eq!(w.conses.nursery_bytes(), before);

    let other = w.install(verify(&files["DOWN-OTHER"]).unwrap()).unwrap();
    w.bind(1, other).unwrap();
    let got = unsafe { w.invoke_values(hot, &[88], Some(&mut [])) }.unwrap();
    assert_eq!(got, [34]);
    assert_eq!(w.last_deopts, 1);

    // A replacement receiver can retain the closure after its creator
    // returns. Invoke it only after moving the entire captured graph.
    w.bind(1, body).unwrap();
    let escape = w.install(verify(&files["BOX-ESCAPE"]).unwrap()).unwrap();
    w.bind(0, escape).unwrap();
    let child = w.conses.cons(66, 88).unwrap();
    let mut result = unsafe { w.invoke_values(hot, &[child], None) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.collect(&mut result, false).unwrap().closure_moves, 1);
    let got = unsafe { w.invoke_values(sink, &result, None) }.unwrap();
    assert_ne!(got[0], child);
    assert_eq!(w.conses.fields(got[0]), Some((66, 88)));
}

fn check_borrowed_instances(files: &HashMap<String, Vec<u8>>) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic};
    let mut calls = Vec::new();
    for name in ["BOX-VIRTUAL", "BOX-BORROW"] {
        let mut w = Window::reserve(3).unwrap();
        let [ctor, reader] = ["BOX-CTOR", "BOX-READ"]
            .map(|key| w.install(verify(&files[key]).unwrap()).unwrap());
        w.bind(0, ctor).unwrap();
        w.bind(1, reader).unwrap();
        let caller = w.install(verify(&files["BOX-CALL"]).unwrap()).unwrap();
        w.bind(2, caller).unwrap();
        let obj = verify(&files[name]).unwrap();
        let mut job = w.begin_compilation(2, caller, &[]).unwrap();
        w.capture_linked_guards(&mut job, &obj).unwrap();
        let hot = w.install_compilation(&job, obj).unwrap();
        w.promote(job, hot).unwrap();
        calls.push(
            Decoder::new(64, w.text(hot).unwrap(), DecoderOptions::NONE)
                .into_iter()
                .filter(|i| i.mnemonic() == Mnemonic::Call)
                .count(),
        );
        let args = [22, 44];
        let got = unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap();
        assert_eq!(got, [44]);
        assert_eq!(w.last_deopts, 0);

        // Both guards must resume before allocation with the original arguments.
        let swap = w.install(verify(&files["BOX-SWAP"]).unwrap()).unwrap();
        w.bind(0, swap).unwrap();
        let got = unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap();
        assert_eq!(got, [22]);
        assert_eq!(w.last_deopts, 1);
        w.bind(0, ctor).unwrap();
        let escape = w.install(verify(&files["BOX-ESCAPE"]).unwrap()).unwrap();
        w.bind(1, escape).unwrap();
        let mut result = unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        let old = result[0];
        w.conses.collect(&mut result, false).unwrap();
        assert_ne!(result[0], old);
        assert_eq!(
            unsafe { w.invoke_values(reader, &result, None) }.unwrap(),
            [44]
        );
    }
    // NOTINLINE retains exactly one extra call, to the checked reader.
    assert_eq!(calls[1], calls[0] + 1);
}

fn check_borrowed_buffers(files: &HashMap<String, Vec<u8>>) {
    for (name, expected) in [("WIDE", (0x1f332 << 4) | 9), ("BYTES", 510), ("BITS", 2)] {
        let mut w = Window::reserve(2).unwrap();
        let reader = w
            .install(verify(&files[&format!("{name}-READ")]).unwrap())
            .unwrap();
        w.bind(0, reader).unwrap();
        let caller = w
            .install(verify(&files[&format!("{name}-CALL")]).unwrap())
            .unwrap();
        w.bind(1, caller).unwrap();
        let obj = verify(&files[name]).unwrap();
        let mut job = w.begin_compilation(1, caller, &[]).unwrap();
        w.capture_linked_guards(&mut job, &obj).unwrap();
        let hot = w.install_compilation(&job, obj).unwrap();
        w.promote(job, hot).unwrap();
        let got = unsafe { w.invoke_values(hot, &[], Some(&mut [])) }.unwrap();
        assert_eq!(got, [expected, expected], "{name}");
        assert_eq!(w.last_deopts, 0);
        let escape = w.install(verify(&files["PAIR-ESCAPE"]).unwrap()).unwrap();
        w.bind(0, escape).unwrap();
        let result = unsafe { w.invoke_values(hot, &[], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        assert_eq!(result.len(), 1);
        let again = unsafe { w.invoke_values(reader, &result, None) }.unwrap();
        assert_eq!(again, got);
    }
}

fn check_rest_homes(files: &HashMap<String, Vec<u8>>) {
    for name in ["ORDERED-REST", "ORDERED-REST-T2"] {
        let mut w = Window::with_symbols(1, 1).unwrap();
        let body = w.install(verify(&files[name]).unwrap()).unwrap();
        let nil = w.conses.nil();
        let args = [2, nil, 16, 4, 10, nil, 14];
        for n in 0..=args.len() {
            let expected = args[..n]
                .iter()
                .fold(2, |acc, &x| 2 * acc + if x == nil { 0 } else { x });
            let got = unsafe { w.invoke_values(body, &args[..n], None) }.unwrap();
            assert_eq!(got, [expected], "{name} length {n}");
        }
    }
    for name in ["LOCAL-REST", "LOCAL-REST-T2"] {
        let mut w = Window::with_symbols(1, 1).unwrap();
        let body = w.install(verify(&files[name]).unwrap()).unwrap();
        // CMP RCX,6 / JA selects the packet fallback beyond the register prefix.
        assert!(
            w.text(body)
                .unwrap()
                .windows(6)
                .any(|bytes| bytes == [0x48, 0x83, 0xf9, 6, 0x0f, 0x87]),
            "{name} lacks the register rest path"
        );
        for n in [0, 1, 2, 3, 4, 5, 6, 12, 13, 31] {
            let args = (0..=n).map(|i| 2 * i).collect::<Vec<_>>();
            let before = w.conses.cons(0, 0).unwrap();
            let result = unsafe { w.invoke_values(body, &args, None) }.unwrap();
            let after = w.conses.cons(0, 0).unwrap();
            assert_eq!(result, [2 * n], "{name} length {n}");
            let allocated = if n <= 12 { 0 } else { n };
            assert_eq!(after - before, (allocated + 1) * 16, "{name} length {n}");
        }
        let args = (0..=12)
            .map(|i| w.conses.cons(i * 2, 22).unwrap())
            .collect::<Vec<_>>();
        let got = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
        assert_ne!(got[0], args[12]);
        assert_eq!(w.conses.fields(got[0]), Some((24, 22)));

        // The last argument is the first cell built. Its nested references
        // must survive every subsequent poll without any external roots.
        for len in [6, 13] {
            let leaf = w.conses.cons(42, 84).unwrap();
            let owner = w.conses.vector(2, leaf).unwrap();
            let mut nested = vec![0; len];
            nested[len - 1] = owner;
            let got = unsafe { w.invoke_values(body, &nested, Some(&mut [])) }.unwrap();
            let moved = w.conses.element(got[0], 0).unwrap();
            // A promoted vector may reuse its original address after two
            // collections. The cons moves into a separate old generation.
            assert_ne!(moved, leaf);
            assert_eq!(w.conses.element(got[0], 1), Some(moved));
            assert_eq!(w.conses.fields(moved), Some((42, 84)));
        }
    }
}

fn check_shared_pair(files: &HashMap<String, Vec<u8>>) {
    for count in [2, 3, 4, 6] {
        let mut w = Window::reserve(4).unwrap();
        let object = |name: &str| verify(&files[&format!("SAME-{name}{count}")]).unwrap();
        let poll = w.install(verify(&files["SAME-POLL"]).unwrap()).unwrap();
        w.bind(0, poll).unwrap();
        let reader = w.install(object("READ")).unwrap();
        w.bind(1, reader).unwrap();
        let caller = w.install(object("CALL")).unwrap();
        w.bind(2, caller).unwrap();
        let before = w.conses.cons(0, 0).unwrap();
        let baseline = unsafe { w.invoke_values(caller, &[42, 84], None) }.unwrap();
        assert_eq!(baseline, [2, 42, 84]);
        assert_eq!(w.conses.cons(0, 0).unwrap() - before, 32);
        let mut job = w.begin_compilation(2, caller, &[]).unwrap();
        let obj = object("HOT");
        w.capture_linked_guards(&mut job, &obj).unwrap();
        let hot = w.install_compilation(&job, obj).unwrap();
        w.promote(job, hot).unwrap();
        let before = w.conses.cons(0, 0).unwrap();
        let got = unsafe { w.invoke_values(hot, &[42, 84], None) }.unwrap();
        assert_eq!(got, [2, 42, 84]);
        assert_eq!(w.conses.cons(0, 0).unwrap() - before, 16);
        let child = w.conses.cons(20, 40).unwrap();
        let tail = w.conses.cons(60, 80).unwrap();
        let got = unsafe { w.invoke_values(hot, &[child, tail], Some(&mut [])) }.unwrap();
        assert_eq!(got[0], 2);
        assert_ne!(got[1], child);
        assert_ne!(got[2], tail);
        assert_eq!(w.conses.fields(got[2]), Some((60, 80)));
        assert_eq!(w.conses.fields(got[1]), Some((20, 40)));

        // A replacement may expose both aliases. Resume at the constructor.
        let escape = w.install(object("ESCAPE")).unwrap();
        w.bind(1, escape).unwrap();
        let got = unsafe { w.invoke_values(hot, &[42, 84], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        assert_eq!(got[0], got[1]);
        assert_eq!(w.conses.fields(got[0]), Some((42, 84)));
    }
}

fn check_rooted_pair(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(3).unwrap();
    let reader = w.install(verify(&files["PAIR-POLL"]).unwrap()).unwrap();
    w.bind(0, reader).unwrap();
    let caller = w.install(verify(&files["PAIR-CALL"]).unwrap()).unwrap();
    w.bind(1, caller).unwrap();
    let obj = verify(&files["PAIR-ROOTED"]).unwrap();
    let mut job = w.begin_compilation(1, caller, &[]).unwrap();
    w.capture_linked_guards(&mut job, &obj).unwrap();
    let hot = w.install_compilation(&job, obj).unwrap();
    w.promote(job, hot).unwrap();
    assert!(w.metadata(hot).unwrap().return_masks.is_empty());
    let a = w.conses.cons(22, 44).unwrap();
    let d = w.conses.cons(66, 88).unwrap();
    let got = unsafe { w.invoke_values(hot, &[a, d], Some(&mut [])) }.unwrap();
    assert_ne!(got[0], a);
    assert_ne!(got[1], d);
    assert_eq!(got[0], got[2]);
    assert_eq!(w.conses.fields(got[0]), Some((22, 44)));
    assert_eq!(w.conses.fields(got[1]), Some((66, 88)));
    assert_eq!(w.last_deopts, 0);
    let child = w.install(verify(&files["ROOTED-CHILD"]).unwrap()).unwrap();
    w.bind(2, child).unwrap();
    let make = w.install(verify(&files["ROOTED-CLOSURE"]).unwrap()).unwrap();
    let pair = w.install(verify(&files["FIBER-PAIR"]).unwrap()).unwrap();
    let closures = got[..2]
        .iter()
        .map(|&v| unsafe { w.invoke(make, &[v]) }.unwrap()[1])
        .collect::<Vec<_>>();
    let results = unsafe { w.invoke_values(pair, &closures, Some(&mut [])) }.unwrap();
    assert_eq!(w.conses.fields(results[0]), Some((22, 44)));
    assert_eq!(w.conses.fields(results[1]), Some((66, 88)));
    let escape = w.install(verify(&files["PAIR-ESCAPE"]).unwrap()).unwrap();
    w.bind(0, escape).unwrap();
    let got = unsafe { w.invoke_values(hot, &[2, 4], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.fields(got[0]), Some((2, 4)));
}

fn check_borrowed_aggregates(files: &HashMap<String, Vec<u8>>) {
    for name in [
        "PAIR-VIRTUAL",
        "PAIR-BORROW",
        "VECTOR-VIRTUAL",
        "VECTOR-BORROW",
    ] {
        let vector = name.starts_with("VECTOR");
        let kind = if vector { "VECTOR" } else { "PAIR" };
        let mut w = Window::reserve(2).unwrap();
        let reader = w
            .install(verify(&files[&format!("{kind}-READ")]).unwrap())
            .unwrap();
        w.bind(0, reader).unwrap();
        let caller = w
            .install(verify(&files[&format!("{kind}-CALL")]).unwrap())
            .unwrap();
        w.bind(1, caller).unwrap();
        let escape = w.install(verify(&files["PAIR-ESCAPE"]).unwrap()).unwrap();
        let obj = verify(&files[name]).unwrap();
        let mut job = w.begin_compilation(1, caller, &[]).unwrap();
        w.capture_linked_guards(&mut job, &obj).unwrap();
        let hot = w.install_compilation(&job, obj).unwrap();
        w.promote(job, hot).unwrap();
        let code = w.text(hot).unwrap();
        let stack = [0x48, 0x8d, 0x7c, 0x24, if vector { 7 } else { 1 }];
        assert_eq!(
            code.windows(stack.len()).any(|s| s == stack),
            name.ends_with("BORROW")
        );
        assert!(!code.windows(5).any(|s| s == [0x49, 0x83, 0x47, 0x28, 16]));
        assert_eq!(
            unsafe { w.invoke(hot, &[42, 84]) }.unwrap()[1],
            if vector { 84 } else { 42 }
        );
        assert_eq!(w.last_deopts, 0);
        w.bind(0, escape).unwrap();
        let result = unsafe { w.invoke(hot, &[42, 84]) }.unwrap()[1];
        assert_eq!(w.last_deopts, 1);
        if vector {
            assert_eq!(w.conses.element(result, 0), Some(42));
            assert_eq!(w.conses.element(result, 1), Some(84));
        } else {
            assert_eq!(w.conses.fields(result), Some((42, 84)));
        }
        let mut stale = w.begin_compilation(1, caller, &[]).unwrap();
        assert_eq!(
            w.capture_linked_guards(&mut stale, &verify(&files[name]).unwrap()),
            Err(LoadError::Stale)
        );
    }
}

fn check_inline_recovery(files: &HashMap<String, Vec<u8>>) {
    let body = |name: &str| verify(&files[name]).unwrap_or_else(|e| panic!("{name}: {e:?}"));
    for id in [341, 342] {
        let mut w = Window::with_symbols(1, 1).unwrap();
        let child = w.install(body("BRANCH-340")).unwrap();
        w.bind(0, child).unwrap();
        let caller = w.install(body(&format!("BRANCH-{id}"))).unwrap();
        let replacement = w.install(body("BRANCH-NEW")).unwrap();
        if id == 342 {
            // The caller consumes a packet on after-call recovery, but
            // no packet is reserved when rebuilding the still-active child.
            let mut bad = files["BRANCH-HOT-342"].clone();
            let word = |i: usize| u32::from_le_bytes(bad[i..i + 4].try_into().unwrap()) as usize;
            let fix = (60..60 + 12 * word(48))
                .step_by(12)
                .find(|i| word(i + 4) == egcl_runtime::abi::INLINE_CALL as usize)
                .unwrap();
            let flags = bad.len() - word(44) + word(fix) + 19;
            assert_eq!(bad[flags], 0x40);
            bad[flags] = 0xc0;
            assert!(verify(&bad).is_err());
            bad[flags] = 0x80;
            assert_eq!(
                w.install_specialized(verify(&bad).unwrap(), caller, &[child]),
                Err(LoadError::Resume)
            );
        }
        let hot = w
            .install_specialized(body(&format!("BRANCH-HOT-{id}")), caller, &[child])
            .unwrap();
        branching::check(&mut w, hot, replacement, id == 342);
    }
    let mut w = Window::with_symbols(3, 1).unwrap();
    // Inline recovery must reenter the exact instrumented parents.
    // The trampoline skips the sampler when resuming the pending CALL.
    let leaf = w.install(body("SAMPLED-33")).unwrap();
    w.bind(1, leaf).unwrap();
    let mid = w.install(body("SAMPLED-32")).unwrap();
    w.bind(0, mid).unwrap();
    let root = w.install(body("SAMPLED-31")).unwrap();
    w.bind(2, root).unwrap();
    let job = w
        .begin_compilation(2, root, &[(0, mid), (1, leaf)])
        .unwrap();
    let hot = w.install_compilation(&job, body("PATH-HOT-0")).unwrap();
    w.promote(job, hot).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    let values = unsafe { w.invoke_values(root, &[half, 6], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(
        unsafe { egcl_runtime::data::rational_parts(values[0]) },
        Some((3, 2))
    );
    assert_eq!(&values[1..], &[6, 2, 6]);
    assert!(
        w.drain_profiles()
            .iter()
            .all(|(site, row)| site.kind != egcl_runtime::abi::PROFILE_CALL || row.heat == 0)
    );

    let mut w = Window::with_symbols(3, 1).unwrap();
    let leaf = w.install(body("PATH-33")).unwrap();
    w.bind(1, leaf).unwrap();
    let middle = w.install(body("PATH-32")).unwrap();
    w.bind(0, middle).unwrap();
    let base = w.install(body("PATH-31")).unwrap();
    let new_mid = w.install(body("PATH-NEW-MIDDLE")).unwrap();
    let new_leaf = w.install(body("PATH-NEW-LEAF")).unwrap();
    let obj = &files["PATH-HOT-0"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let start = obj.len() - word(44);
    // A miss at each depth stages just the active prefix, ending at
    // the final tagged home of the innermost resumed function.
    let mut depths = [false; 3];
    for fix in (60..60 + 12 * word(48)).step_by(12) {
        if word(fix + 4) == egcl_runtime::abi::INLINE_LEAF as usize {
            let jump = start + word(fix);
            let homes = word(jump + 12);
            let base = word(jump + 20);
            assert_eq!(word(jump + 24), base + homes);
            depths[word(jump + 4) - 31] = true;
        }
    }
    assert_eq!(depths, [true; 3]);
    let fix = (60..60 + 12 * word(48))
        .step_by(12)
        .find(|i| word(i + 4) == egcl_runtime::abi::INLINE_CALL as usize)
        .unwrap();
    let jump = start + word(fix);
    let child = jump + 28;
    // Private entry address, child prologue, copy bounds and frame stride.
    for at in [
        jump - 19,
        child,
        child + 8,
        child + 21,
        child + 34,
        jump + 20,
        jump + 24,
    ] {
        let mut bad = obj.clone();
        bad[at] ^= 1;
        assert!(verify(&bad).is_err(), "offset {at}");
    }
    // Valid encoding but wrong revision, continuation, packet shape or arity.
    for at in [jump + 8, fix + 8, jump + 19, jump + 16] {
        let mut bad = obj.clone();
        bad[at] ^= if at == jump + 19 {
            128
        } else if at == jump + 8 {
            2
        } else {
            1
        };
        assert_eq!(
            w.install_specialized(verify(&bad).unwrap(), base, &[middle, leaf]),
            Err(LoadError::Resume)
        );
    }
    assert!(
        w.install_specialized(body("PATH-HOT-0"), base, &[middle, new_leaf])
            .is_err()
    );
    let half = w.numbers.rational(1, 2).unwrap();
    let caller = w.install(body("PROFILE-CALLER")).unwrap();
    let selected = w
        .install_specialized(body("PROFILE-INLINE"), caller, &[leaf])
        .unwrap();
    publication::check(&mut w, caller, leaf, new_leaf, selected);
    assert!(w.metadata(selected).unwrap().returns.is_empty());
    for (arg, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
        let result = unsafe { w.invoke_values(selected, &[arg], None) }.unwrap();
        assert_eq!(
            unsafe { egcl_runtime::data::rational_parts(result[0]) },
            Some(expected)
        );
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
    for key in ["PATH-HOT-0", "PATH-HOT-1", "PATH-HOT-2"] {
        let hot = w
            .install_specialized(body(key), base, &[middle, leaf])
            .unwrap();
        assert!(w.metadata(hot).unwrap().returns.is_empty());
        for (arg, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
            w.conses = egcl_runtime::heap::ConsSpace::new(8);
            let old = w.conses.cons(22, 44).unwrap();
            let values = unsafe { w.invoke_values(hot, &[arg, old], Some(&mut [])) }.unwrap();
            assert_eq!(w.last_deopts, exits, "{key}");
            assert_eq!(values.len(), 4);
            assert_eq!(
                unsafe { egcl_runtime::data::rational_parts(values[0]) },
                Some(expected)
            );
            assert_ne!(values[1], old);
            assert_eq!(values[1], values[3]);
            assert_eq!(w.conses.fields(values[1]), Some((22, 44)));
            assert_eq!(values[2], 2);
        }
        // MOST-POSITIVE-FIXNUM + 1 deopts and resumes with a bignum.
        let result = unsafe { w.invoke(hot, &[isize::MAX as usize - 1, 0]) }.unwrap();
        assert_eq!(
            unsafe { egcl_runtime::data::exact(result[1]) },
            Some(egcl_runtime::bignum::Rat::integer(
                egcl_runtime::bignum::Int::from_i128(1 << 62)
            ))
        );
        assert_eq!(w.last_deopts, 1);
        // A miss before entering either callee resumes its caller's
        // original lookup. The new leaf does not perform the increment.
        w.bind(1, new_leaf).unwrap();
        assert_eq!(
            unsafe { w.invoke_values(hot, &[4, 6], Some(&mut [])) }.unwrap(),
            [84, 6, 0, 6]
        );
        assert_eq!(w.last_deopts, 1);
        w.bind(1, leaf).unwrap();
        w.bind(0, new_mid).unwrap();
        assert_eq!(
            unsafe { w.invoke_values(hot, &[4, 6], Some(&mut [])) }.unwrap(),
            [6, 4, 0, 6]
        );
        assert_eq!(w.last_deopts, 1);
        w.bind(0, middle).unwrap();
    }
}

fn check_spill_publication(files: &HashMap<String, Vec<u8>>) {
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(body("WEIGHT-T1")).unwrap();
    w.bind(0, base).unwrap();
    let left = w.install_specialized(body("WEIGHT-0"), base, &[]).unwrap();
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let right = w.install_compilation(&job, body("WEIGHT-1")).unwrap();
    for id in [left, right] {
        assert!(
            w.metadata(id).unwrap().frame.tagged_end > w.metadata(base).unwrap().frame.tagged_end
        );
    }
    branching::pressure(&mut w, [base, left, right]);
    w.promote(job, right).unwrap();
    assert_eq!(w.entry(base), w.entry(right));
    branching::pressure(&mut w, [base]);
}

fn check_indirect_profiles(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::abi::PROFILE_INVOKE;
    // Symbol resolution must rejoin before the sample, including after
    // rebinding. The two identity functions have distinct code versions.
    let mut w = Window::with_symbols(1, 1).unwrap();
    let symbol = w.symbol(0).unwrap();
    w.link_symbol(0, 0).unwrap();
    let invoke = w
        .install(verify(&files["SAMPLE-PRIMARY"]).unwrap())
        .unwrap();
    for id in [543, 553] {
        let body = w
            .install(verify(&files[&format!("CLOSURE-{id}")]).unwrap())
            .unwrap();
        w.bind(0, body).unwrap();
        for _ in 0..128 {
            assert_eq!(
                unsafe { w.invoke_values(invoke, &[symbol, 36], None) }.unwrap(),
                [36]
            );
        }
        let batch = w.drain_profiles();
        let (_, row) = batch
            .iter()
            .find(|(s, _)| s.kind == PROFILE_INVOKE)
            .unwrap();
        assert_eq!(row.keys, [(id << 32) | 1, 0, 0, 0]);
    }

    for (caller, name) in [(560, "SAMPLE-SAVED"), (561, "SAMPLE-PRIMARY")] {
        let bytes = &files[name];
        let sample = bytes
            .windows(7)
            .position(|b| b == [0x41, 0x3b, 0x5b, 4, 0x72, 5, 0xe8])
            .unwrap();
        for index in [sample - 21, sample, sample + 6, sample + 11] {
            let mut bad = bytes.clone();
            bad[index] ^= 1;
            assert!(verify(&bad).is_err());
        }
        let mut w = Window::reserve(1).unwrap();
        let mut install = |name: &str| w.install(verify(&files[name]).unwrap()).unwrap();
        let body = install("CLOSURE-541");
        let invoke = install(name);
        w.bind(0, body).unwrap();
        let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
        for capture in [24, 42] {
            let mut roots = unsafe { w.invoke_values(make, &[capture], None) }.unwrap();
            for _ in 0..128 {
                let result = unsafe { w.invoke_values(invoke, &[roots[0], 36], None) }.unwrap();
                assert_eq!(result[0], capture);
                if caller == 560 {
                    assert_eq!(result, [capture, 36]);
                }
            }
            w.conses.collect(&mut roots, true).unwrap();
            assert_eq!(
                unsafe { w.invoke_values(invoke, &[roots[0], 36], None) }.unwrap()[0],
                capture
            );
            w.conses.collect(&mut [], true).unwrap();
            assert_eq!(w.conses.identity_hash(roots[0]), None);
        }
        let batch = w.drain_profiles();
        let (site, row) = batch
            .iter()
            .find(|(s, _)| s.kind == PROFILE_INVOKE)
            .unwrap();
        assert_eq!(
            (site.definition, site.operation, row.heat),
            (caller, 1, 258)
        );
        assert_eq!(row.keys, [(541_u64 << 32) | 1, 0, 0, 0]);
        assert!(row.hits[0] > 0);
        for rev in 2..=6 {
            let body = w
                .install(verify(&files[&format!("CAPTURE-REV-{rev}")]).unwrap())
                .unwrap();
            w.bind(0, body).unwrap();
            let closure = unsafe { w.invoke_values(make, &[42], None) }.unwrap()[0];
            for _ in 0..512 {
                assert_eq!(
                    unsafe { w.invoke_values(invoke, &[closure, 36], None) }.unwrap()[0],
                    42
                );
            }
        }
        let batch = w.drain_profiles();
        let (_, row) = batch
            .iter()
            .find(|(s, _)| s.kind == PROFILE_INVOKE)
            .unwrap();
        assert_eq!(row.keys, [2, 3, 4, 5].map(|rev| (541_u64 << 32) | rev));
        assert!(row.other > 0);
    }
}

fn check_callable_identity(files: &HashMap<String, Vec<u8>>) {
    let bytes = &files["INVOKE"];
    let call = bytes.windows(3).position(|b| b == [0xff, 0x50, 5]).unwrap();
    let resolver = bytes
        .windows(4)
        .position(|b| b == [0x49, 0x3b, 0x47, 32])
        .unwrap();
    for index in [
        call - 7,
        call - 6,
        call + 2,
        resolver,
        resolver + 23,
        resolver + 33,
    ] {
        let mut bad = bytes.clone();
        bad[index] ^= 1;
        assert!(verify(&bad).is_err());
    }
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::with_symbols(2, 2).unwrap();
    let symbol = w.symbol(0).unwrap();
    w.link_symbol(0, 1).unwrap();
    assert_eq!(w.link_symbol(0, 0), Err(LoadError::Format));
    assert_eq!(w.link_symbol(1, 2), Err(LoadError::Bounds));
    assert_eq!(w.link_symbol(2, 0), Err(LoadError::Bounds));
    let leaf = w.install(body("add1")).unwrap();
    w.bind(0, leaf).unwrap();
    let base = w.install(body("REBIND-INNER-T1")).unwrap();
    w.bind(1, base).unwrap();
    let load = w.install(body("CAPTURE")).unwrap();
    let invoke = w.install(body("INVOKE")).unwrap();
    let capture = |w: &mut Window| unsafe { w.invoke_values(load, &[], None).unwrap()[0] };
    let call = |w: &mut Window, f| unsafe { w.invoke_values(invoke, &[f, 0], None).unwrap() };
    let saved = capture(&mut w);
    assert_eq!(call(&mut w, symbol), [4]);
    let job = w.begin_compilation(1, base, &[(0, leaf)]).unwrap();
    let hot = w.install_compilation(&job, body("REBIND-INNER")).unwrap();
    w.promote(job, hot).unwrap();
    assert_eq!(w.entry(base), w.entry(hot));
    assert_eq!(capture(&mut w), saved);
    assert_eq!(call(&mut w, saved), [4]);
    w.bind(1, leaf).unwrap();
    let fresh = capture(&mut w);
    assert_ne!(fresh, saved);
    assert_eq!(call(&mut w, saved), [4]);
    assert_eq!(call(&mut w, fresh), [2]);
    assert_eq!(call(&mut w, symbol), [2]);

    let base = w.install(body("CLOSURE-541")).unwrap();
    w.bind(0, base).unwrap();
    let make = w.install(body("CLOSURE-540")).unwrap();
    let apply = w.install(body("CLOSURE-552")).unwrap();
    let saved = unsafe { w.invoke_values(make, &[42], None).unwrap()[0] };
    let run = |w: &mut Window| unsafe { w.invoke_values(apply, &[saved, 12], None).unwrap() };
    assert_eq!(run(&mut w), [42, 12]);
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let hot = w.install_compilation(&job, body("CLOSURE-HOT")).unwrap();
    w.promote(job, hot).unwrap();
    assert_eq!(run(&mut w), [12, 42]);
}

fn check_publication(files: &HashMap<String, Vec<u8>>) {
    check_direct_recursion(files);
    check_frameless_return(files);
    check_key_hash(files);
    check_sparse_return_maps(files);
    check_register_result(files, "RESULT-T2");
    check_register_result(files, "RESULT-DENSE");
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::reserve(3).unwrap();
    let old = w.install(body("add1")).unwrap();
    let replacement = w.install(body("add2")).unwrap();
    w.bind(0, old).unwrap();
    let base = w.install(body("ACTIVE-POLL-T1")).unwrap();
    w.bind(1, base).unwrap();
    let original = w.entry(base);
    let snapshot = |w: &Window| w.begin_compilation(1, base, &[(0, old)]).unwrap();
    let install = |w: &mut Window| {
        w.install_specialized(body("ACTIVE-POLL"), base, &[])
            .unwrap()
    };
    // Force the owner to replace and restore a dependency while the
    // worker holds the job. No code pointer or managed root crosses threads.
    let job = snapshot(&w);
    let (send, recv) = std::sync::mpsc::sync_channel(0);
    let worker = std::thread::spawn(move || {
        recv.recv().unwrap();
        job
    });
    w.bind(0, replacement).unwrap();
    w.bind(0, old).unwrap();
    send.send(()).unwrap();
    let late = worker.join().unwrap();
    assert_eq!(
        w.install_compilation(&late, body("ACTIVE-POLL")),
        Err(LoadError::Stale)
    );
    let first = install(&mut w);
    assert_eq!(w.promote(late, first), Err(LoadError::Stale));
    let missing = w.begin_compilation(1, base, &[]).unwrap();
    assert_eq!(w.promote(missing, first), Err(LoadError::Stale));
    assert_eq!(w.entry(base), original);
    let valid = snapshot(&w);
    w.bind(2, replacement).unwrap(); // unrelated changes do not invalidate
    w.promote(valid, first).unwrap();
    let second = install(&mut w);
    w.promote(snapshot(&w), second).unwrap();
    assert_eq!(w.entry(base), w.entry(second));
    let late = snapshot(&w);
    let (result, changed) =
        unsafe { w.invoke_rebinding(base, &[4, 4, 6], &mut [], second, 0, replacement) }.unwrap();
    assert!(changed);
    assert_eq!(result.unwrap(), [4, 6]);
    assert_eq!(w.last_deopts, 1);
    for id in [base, first, second] {
        assert_eq!(w.entry(id), original);
    }
    w.bind(0, old).unwrap();
    let third = install(&mut w);
    assert_eq!(w.promote(late, third), Err(LoadError::Stale));
    assert_eq!(w.promote(snapshot(&w), first), Err(LoadError::Stale));
    assert_eq!(w.promote(snapshot(&w), second), Err(LoadError::Stale));
    let mut foreign = Window::reserve(1).unwrap();
    assert_eq!(foreign.promote(snapshot(&w), third), Err(LoadError::Stale));
    w.promote(snapshot(&w), third).unwrap();
    assert_eq!(w.entry(base), w.entry(third));
    // Replace the revocable body with an independent body. Invalidating
    // the retired version must leave the newer callable entry intact.
    let independent = w.begin_compilation(1, base, &[]).unwrap();
    let newer = w
        .install_compilation(&independent, body("ACTIVE-POLL-T1"))
        .unwrap();
    w.promote(independent, newer).unwrap();
    w.bind(0, replacement).unwrap();
    assert_eq!(w.entry(third), original);
    assert_eq!(w.entry(base), w.entry(newer));
    assert_ne!(w.entry(newer), original);
    // A delayed guard miss for an older version cannot demote a newer one.
    assert_eq!(w.demote(third), Err(LoadError::Stale));
    assert_eq!(w.entry(base), w.entry(newer));
    let pending = w.begin_compilation(1, base, &[]).unwrap();
    w.demote(newer).unwrap();
    assert_eq!(w.entry(base), original);
    assert_eq!(w.demote(newer), Err(LoadError::Stale));
    assert_eq!(w.promote(pending, newer), Err(LoadError::Stale));
    assert_eq!(w.demote(base), Err(LoadError::Resume));
}

fn check_outlined_poll(obj: &[u8]) {
    verify(obj).unwrap();
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    assert_eq!(word(52), 0xc000_0001);
    let site = 60 + 12 * word(48);
    let ret = word(site) & 0x7fff_ffff;
    // Reject missing register saves and bits outside the frame.
    for mask in [0, 1u64 << 63] {
        let mut bad = obj.to_vec();
        bad[site + 4..site + 12].copy_from_slice(&mask.to_le_bytes());
        assert!(verify(&bad).is_err());
    }
    let base = obj.len() - word(44);
    let code = &obj[base..];
    let mut test = vec![0x41, 0x80, 0xbf];
    test.extend(egcl_runtime::abi::EXEC_POLL_REQUESTED.to_le_bytes());
    test.extend([0, 0x0f, 0x85]);
    let before = code.windows(test.len()).position(|w| w == test).unwrap();
    let fixup = |pc| {
        (60..60 + 12 * word(48))
            .step_by(12)
            .find(|&i| word(i) == pc && word(i + 4) == 0)
            .unwrap()
            + 8
    };
    let dispatch = fixup(before + test.len());
    let slow = word(dispatch);
    let save = slow + 4;
    let reload = ret + 8;
    let saved_bytes = ret - 15 - save;
    assert!(saved_bytes >= 14);
    let back = fixup(reload + saved_bytes + 1);
    assert_eq!(word(back), before + 14);
    // Changed test polarity, wrong targets, changed save or reload register,
    // and a different reload home must all be rejected before installation.
    for at in [
        base + before + 9,
        dispatch,
        back,
        base + save + 2,
        base + reload + 2,
        base + reload + 3,
    ] {
        let mut bad = obj.to_vec();
        bad[at] ^= if at == dispatch || at == back || at == base + before + 9 {
            1
        } else {
            8
        };
        assert!(verify(&bad).is_err(), "accepted damaged poll at {at}");
    }
    // Matching reloads alone cannot justify aliasing two distinct roots.
    let mut bad = obj.to_vec();
    for start in [base + save, base + reload] {
        bad.copy_within(start + 3..start + 7, start + 10);
    }
    assert!(verify(&bad).is_err());
}

fn check_active_poll(files: &HashMap<String, Vec<u8>>) {
    let body = |name: &str| verify(&files[name]).unwrap();
    let obj = &files["ACTIVE-POLL"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let rows = 60 + 12 * word(48) + 4 * word(52);
    let after = (rows..rows + 12 * word(56))
        .step_by(12)
        .find(|i| word(i + 4) == 2)
        .unwrap();
    let landing = obj.len() - word(44) + word(after + 8);
    // Incorrect site, packet phase, shifted PC or damaged transfer check.
    for (at, v) in [
        (after, 9),
        (after + 4, 1),
        (after + 8, obj[after + 8] ^ 1),
        (landing - 8, 0),
    ] {
        let mut bad = obj.clone();
        bad[at] = v;
        assert!(verify(&bad).is_err());
    }
    // A callback can be armed for allocation while ordinary polls are idle.
    let mut requested = vec![0x41, 0x80, 0xbf];
    requested.extend(egcl_runtime::abi::EXEC_POLL_REQUESTED.to_le_bytes());
    requested.push(0);
    let callback = [0x49, 0x83, 0x7f, egcl_runtime::abi::EXEC_POLL as u8, 0];
    for suffix in ["", "-T1"] {
        for (kind, test) in [("POLL", &requested[..]), ("CONS", &callback[..])] {
            let bytes = &files[&format!("ACTIVE-{kind}{suffix}")];
            assert!(bytes.windows(test.len()).any(|w| w == test), "{kind}{suffix}");
        }
    }
    for name in ["POLL", "CONS"] {
        let mut w = Window::reserve(1).unwrap();
        let old = w.install(body("add1")).unwrap();
        let new = w.install(body("add2")).unwrap();
        w.bind(0, old).unwrap();
        let t1 = w.install(body(&format!("ACTIVE-{name}-T1"))).unwrap();
        let hot = w
            .install_specialized(body(&format!("ACTIVE-{name}")), t1, &[])
            .unwrap();
        for id in [t1, hot] {
            let meta = w.metadata(id).unwrap();
            assert!(meta.resumes.iter().any(|r| r.operation == 1
                && r.phase == Phase::AfterPoll
                && r.pc == meta.polls[0] + 8));
        }
        w.conses = egcl_runtime::heap::ConsSpace::new(2);
        let root = w.conses.cons(22, 44).unwrap();
        w.conses.cons(0, 0).unwrap(); // Force the allocation slow path.
        let (result, changed) =
            unsafe { w.invoke_rebinding(hot, &[root, root, root], &mut [], hot, 0, new) }.unwrap();
        assert!(changed);
        assert_eq!(w.last_deopts, 1);
        assert_eq!(w.entry(hot), w.entry(t1));
        let values = result.unwrap();
        let moved = values[0];
        assert_ne!(moved, root);
        assert_eq!(w.conses.fields(moved), Some((22, 44)));
        // A repeated poll would promote the survivor. The slow path
        // must still allocate precisely one new pair with updated fields.
        if name == "CONS" {
            assert_eq!(w.conses.fields(values[1]), Some((moved, moved)));
            assert_eq!(w.conses.nursery_bytes(), 32);
        } else {
            assert_eq!(values[1], moved);
            assert_eq!(w.conses.nursery_bytes(), 16);
        }
    }
}

fn check_revoked_catch(files: &HashMap<String, Vec<u8>>) {
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::reserve(2).unwrap();
    let thrower = w.install(body("REBIND-THROW")).unwrap();
    let replacement = w.install(body("add2")).unwrap();
    for (t1, t2) in [
        ("REBIND-CATCH-T1", "REBIND-CATCH-T2"),
        ("REBIND-CLEANUP-T1", "REBIND-CLEANUP-T2"),
    ] {
        w.bind(1, thrower).unwrap();
        let base = w.install(body(t1)).unwrap();
        let hot = w.install_specialized(body(t2), base, &[]).unwrap();
        let (values, changed) =
            unsafe { w.invoke_rebinding(hot, &[4], &mut [], thrower, 1, replacement) }.unwrap();
        assert!(changed);
        assert_eq!(values.unwrap(), [4, 4]);
        assert_eq!(w.last_deopts, 1, "exceptional return bypassed revocation");
    }
}

fn check_dynamic_exit(files: &HashMap<String, Vec<u8>>) {
    let body = |name: &str| verify(&files[name]).unwrap();
    let mut w = Window::with_symbols(3, 1).unwrap();
    let old = w.install(body("REBIND-LEAF")).unwrap();
    let new = w.install(body("add2")).unwrap();
    let escape = w.install(body("EXIT-ESCAPE")).unwrap();
    w.bind(0, old).unwrap();
    w.bind(1, escape).unwrap();
    let base = w.install(body("EXIT-SHADOW-T1")).unwrap();
    let hot = w
        .install_specialized(body("EXIT-SHADOW"), base, &[])
        .unwrap();
    w.bind(2, hot).unwrap();
    let owner = w.install(body("EXIT-OWNER")).unwrap();
    // The discarded local copies cannot keep either the binding value
    // or the lexical target alive. The call publishes exactly one +1.
    let (result, changed) =
        unsafe { w.invoke_rebinding(owner, &[], &mut [], old, 0, new) }.unwrap();
    assert!(changed);
    assert_eq!(w.last_deopts, 1);
    let values = result.unwrap();
    assert_eq!(w.conses.fields(values[0]), Some((10, 10)));
    assert_eq!(values[1..], [12, 20]);
    // Re-enter with fresh control records. The shadow must unwind again,
    // and only the replacement +2 may affect the second delivered value.
    let values = unsafe { w.invoke_values(owner, &[], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 0);
    assert_eq!(w.conses.fields(values[0]), Some((10, 10)));
    assert_eq!(values[1..], [14, 20]);
}

fn check_suspended_callers(files: &HashMap<String, Vec<u8>>) {
    let obj = &files["REBIND-INNER"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let barriers: Vec<_> = (60..60 + 12 * word(48))
        .step_by(12)
        .filter(|i| word(i + 4) == egcl_runtime::abi::RETURN_BARRIER as usize)
        .collect();
    assert_eq!(barriers.len(), 2);
    let fix = barriers[0];
    let pos = obj.len() - word(44) + word(fix);
    // Corrupt the branch condition, source operation and valid landing.
    for at in [pos + 8, fix + 8, fix + 20] {
        let mut bad = obj.clone();
        bad[at] ^= 1;
        assert!(verify(&bad).is_err());
    }
    let body = |name: &str| verify(&files[name]).unwrap();
    let install = |w: &mut Window, name: &str| {
        let t1 = w.install(body(&format!("REBIND-{name}-T1"))).unwrap();
        let hot = w
            .install_specialized(body(&format!("REBIND-{name}")), t1, &[])
            .unwrap();
        (t1, hot)
    };
    let mut w = Window::reserve(3).unwrap();
    assert_eq!(w.install(body("REBIND-INNER")), Err(LoadError::Resume));
    let old = w.install(body("REBIND-LEAF")).unwrap();
    let new = w.install(body("add2")).unwrap();
    w.bind(0, old).unwrap();
    let (base, inner) = install(&mut w, "INNER");
    w.bind(1, inner).unwrap();
    let (slow, outer) = install(&mut w, "OUTER");
    let entries = (w.entry(inner), w.entry(outer));
    // An unrelated binding and an idempotent write leave both versions live.
    w.bind(2, new).unwrap();
    w.bind(0, old).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(outer, &[0], Some(&mut [])) },
        Ok(vec![6])
    );
    assert_eq!(w.last_deopts, 0);
    assert_eq!(entries, (w.entry(inner), w.entry(outer)));
    // The first addition is still +1. Both subsequent calls see +2.
    let result = unsafe { w.invoke_rebinding(outer, &[0], &mut [], old, 0, new) }.unwrap();
    assert_eq!(result, (Ok(vec![10]), true));
    assert_eq!(w.last_deopts, 2);
    assert_eq!(w.entry(inner), w.entry(base));
    assert_eq!(w.entry(outer), w.entry(slow));
    assert_eq!(
        unsafe { w.invoke_values(outer, &[0], Some(&mut [])) },
        Ok(vec![12])
    );
    assert_eq!(w.last_deopts, 0);
    // Restoring the old callable does not resurrect invalidated code.
    w.bind(0, old).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(outer, &[0], Some(&mut [])) },
        Ok(vec![6])
    );
    assert_eq!(w.entry(outer), w.entry(slow));

    let producer = w.install(body("REBIND-PRODUCER")).unwrap();
    w.bind(0, producer).unwrap();
    let (_, caller) = install(&mut w, "VALUES");
    w.conses = egcl_runtime::heap::ConsSpace::new(8);
    let root = w.conses.cons(14, 22).unwrap();
    let (result, changed) =
        unsafe { w.invoke_rebinding(caller, &[root], &mut [], producer, 0, new) }.unwrap();
    assert!(changed);
    let values = result.unwrap();
    assert_eq!(values.len(), 130);
    assert!(values.iter().all(|v| *v == values[0]));
    assert_ne!(values[0], root);
    assert_eq!(w.conses.fields(values[0]), Some((14, 22)));
    assert_eq!(w.last_deopts, 1);

    // A live register exit cannot enter a packet-only continuation.
    let mut other = Window::reserve(1).unwrap();
    let target = other.install(body("add2")).unwrap();
    other.bind(0, target).unwrap();
    let delayed = other.install(body("DIRECT-DELAY")).unwrap();
    assert_eq!(
        other.install_specialized(body("REBIND-DIRECT"), delayed, &[]),
        Err(LoadError::Resume)
    );
    w.bind(0, producer).unwrap();
    let (direct, hot) = install(&mut w, "DIRECT");
    let obj = &files["REBIND-DIRECT-T1"];
    let pc = w
        .metadata(direct)
        .unwrap()
        .resumes
        .iter()
        .find(|r| r.phase == Phase::AfterCall)
        .unwrap()
        .pc as usize;
    let start = obj.len() - u32::from_le_bytes(obj[44..48].try_into().unwrap()) as usize + pc;
    assert_eq!(obj[start - 2..start], [0xeb, 25]);
    for offset in [start - 1, start + 6, start + 24] {
        let mut bad = obj.clone();
        bad[offset] ^= 1;
        assert!(verify(&bad).is_err());
    }
    let check_exit = |w: &Window, id: usize, name: &str, span: usize| {
        let obj = &files[name];
        let pc = w
            .metadata(id)
            .unwrap()
            .resumes
            .iter()
            .find(|r| r.phase == Phase::AfterCall)
            .unwrap()
            .pc as usize;
        let pos = obj.len() - u32::from_le_bytes(obj[44..48].try_into().unwrap()) as usize + pc;
        assert_eq!(obj[pos - 6..pos - 4], [0x0f, 0x82]);
        assert_eq!(obj[pos..pos + 3], [0x4c, 0x8b, 0x1d]);
        let mut bad = obj.clone();
        // A frame below 128 bytes restores RSP with the 4-byte LEA form.
        let short = obj[pos + 16..pos + 24]
            .windows(3)
            .any(|v| v == [0x48, 0x8d, 0x65]);
        let extent = pos + 16 + span - 6 - if short { 3 } else { 0 };
        assert_eq!(bad[extent], 0xbe);
        bad[extent] = 0xb8; // MOV EAX would destroy the primary.
        assert!(verify(&bad).is_err());
        if span == 29 {
            let mut bad = obj.clone();
            bad[pos + 18] = 0x04; // Loading the count into RAX is also unsafe.
            assert!(verify(&bad).is_err());
        }
    };
    check_exit(&w, hot, "REBIND-DIRECT", 21);
    let root = w.conses.cons(30, 32).unwrap();
    let (result, changed) =
        unsafe { w.invoke_rebinding(hot, &[root], &mut [], producer, 0, new) }.unwrap();
    assert!(changed);
    assert_eq!(w.last_deopts, 1);
    let values = result.unwrap();
    assert_eq!(values, vec![values[0]; 5]);
    assert_ne!(values[0], root);
    assert_eq!(w.conses.fields(values[0]), Some((30, 32)));
    w.bind(0, producer).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(direct, &[8], None) },
        Ok(vec![8; 5])
    );
    let (_, ranged) = install(&mut w, "RANGE");
    check_exit(&w, ranged, "REBIND-RANGE", 29);
    let (result, changed) =
        unsafe { w.invoke_rebinding(ranged, &[8, 42], &mut [], producer, 0, new) }.unwrap();
    assert!(changed);
    assert_eq!(w.last_deopts, 1);
    assert_eq!(result.unwrap(), vec![8, 8, 8, 8, 8, 42]);
    w.bind(0, producer).unwrap();
    let nil = w.conses.nil();
    use egcl_runtime::abi::{EXEC_CAPTURE, EXEC_PREPARE, EXEC_RESTORE};
    let code = |name: &str| {
        let obj = &files[name];
        let len = u32::from_le_bytes(obj[44..48].try_into().unwrap()) as usize;
        &obj[obj.len() - len..]
    };
    let fast = code("DIRECT-PLAIN");
    let packet = code("DIRECT-PACKET");
    for helper in [EXEC_PREPARE, EXEC_CAPTURE, EXEC_RESTORE] {
        let calls = |text: &[u8]| {
            text.windows(7)
                .filter(|&w| w[..3] == [0x41, 0xff, 0x97] && w[3..] == helper.to_le_bytes())
                .count()
        };
        // Both callers retain the cold growth check for their own result tail.
        assert_eq!(calls(packet), calls(fast) + 1);
        assert_eq!(calls(fast), usize::from(helper == EXEC_PREPARE));
    }
    println!(
        "T2 five-value bind bytes {} -> {}",
        packet.len(),
        fast.len()
    );
    let control = w.install(body("DIRECT-PACKET")).unwrap();
    let plain = w.install(body("DIRECT-PLAIN")).unwrap();
    for (name, expected) in [
        ("DIRECT-ZERO", vec![nil; 5]),
        ("add2", vec![12, nil, nil, nil, nil]),
        ("DIRECT-THREE", vec![8, 4, 6, nil, nil]),
    ] {
        let callee = w.install(body(name)).unwrap();
        w.bind(0, callee).unwrap();
        for id in [direct, plain, control] {
            assert_eq!(
                unsafe { w.invoke_values(id, &[8], None) }.unwrap(),
                expected
            );
        }
    }

    let fail = w.install(body("REBIND-FAIL")).unwrap();
    w.bind(0, fail).unwrap();
    let (base, caller) = install(&mut w, "INNER");
    assert_eq!(
        unsafe { w.invoke_rebinding(caller, &[0], &mut [], fail, 0, new) }.unwrap(),
        (Err(4), true)
    );
    assert_eq!(w.last_deopts, 0);
    assert_eq!(w.entry(caller), w.entry(base));
}

fn check_register_result(files: &HashMap<String, Vec<u8>>, name: &str) {
    let mut w = Window::reserve(1).unwrap();
    let callee = w.install(verify(&files["RESULT-PAIR"]).unwrap()).unwrap();
    w.bind(0, callee).unwrap();
    let base = w.install(verify(&files["RESULT-T1"]).unwrap()).unwrap();
    let generic = w
        .install(verify(&files["RESULT-GENERIC"]).unwrap())
        .unwrap();
    let exit = || verify(&files["RESULT-EXIT"]).unwrap();
    // A canonical T1 continuation accepts a forced exit. A register
    // continuation would read an uninitialized register at the same PC.
    let resumed = w.install_specialized(exit(), base, &[]).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(resumed, &[6, 8], None) }.unwrap(),
        [14]
    );
    assert_eq!(w.last_deopts, 1);
    assert!(w.install_specialized(exit(), generic, &[]).is_err());
    assert_eq!(
        unsafe { w.invoke_values(generic, &[6, 8], None) }.unwrap(),
        [14]
    );
    let obj = &files[name];
    let hot = w
        .install_specialized(verify(obj).unwrap(), base, &[])
        .unwrap();
    let meta = w.metadata(hot).unwrap();
    assert_eq!(meta.return_masks.is_empty(), name == "RESULT-DENSE");
    let resume = meta
        .resumes
        .iter()
        .find(|r| r.primary_register.is_some())
        .unwrap();
    assert_eq!(resume.operation, 1);
    let end = obj.len() - w.text(hot).unwrap().len() + resume.pc as usize;
    // Neither a different source/destination nor a mismatched record
    // can establish the promised result at the after-call PC.
    for (pos, bit) in [(end - 1, 1), (end - 1, 8), (end - 3, 1)] {
        let mut bad = obj.clone();
        bad[pos] ^= bit;
        assert!(verify(&bad).is_err());
    }
    let half = w.numbers.rational(1, 2).unwrap();
    for (args, expected, exits) in [([6, 8], 14, 0), ([half, half], 2, 1)] {
        let result = unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap();
        assert_eq!(result, [expected]);
        assert_eq!(w.last_deopts, exits);
    }
}

fn check_key_hash(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let a = w.install(verify(&files["KEY-HASH-T1"]).unwrap()).unwrap();
    let b = w.install(verify(&files["KEY-HASH-T2"]).unwrap()).unwrap();
    let index = w
        .install(verify(&files["KEY-HASH-INDEX"]).unwrap())
        .unwrap();
    let sar_r8 = [0x49, 0xc1, 0xf8, 10];
    assert!(w.text(index).unwrap().windows(4).any(|op| op == sar_r8));
    for body in [a, b] {
        let code = w.text(body).unwrap();
        let multiplies = code
            .windows(4)
            .filter(|w| *w == [0x48, 0x0f, 0xaf, 0xc2])
            .count();
        assert_eq!(multiplies, 2);
    }
    // Invert the two mix steps on 0xffff_ffff_0000_0001 to reach
    // the top of the compiler's hash interval. Results are tagged.
    let high = 0xf6a4_285e_946e_471e;
    assert_eq!(egcl_runtime::data::fixnum_hash(high), 1 << 33);
    assert_eq!(egcl_runtime::data::fixnum_hash(0), 2);
    let edges = [
        0,
        2,
        42,
        usize::MAX - 1,
        1 << 63,
        (1 << 63) - 2,
        1 << 48,
        high,
    ];
    for key in edges.into_iter().chain((1..64).map(|bit| 1usize << bit)) {
        let expected = egcl_runtime::data::fixnum_hash(key);
        assert!((2..=1 << 33).contains(&expected) && expected & 1 == 0);
        for body in [a, b] {
            assert_eq!(unsafe { w.invoke(body, &[key]) }.unwrap()[1], expected);
        }
        let result = unsafe { w.invoke(index, &[key, usize::MAX - 1]) }.unwrap();
        assert_eq!(result[1], (expected >> 10) & !1);
    }
    // A bignum mask with bit 32 set takes the returning integer helper.
    let product = w.install(verify(&files["PRODUCT-T1"]).unwrap()).unwrap();
    let big = unsafe { w.invoke(product, &[1 << 33, (1 << 32) + 2]) }.unwrap()[1];
    assert_eq!(integer_value(big), Some((1 << 63) + (1 << 32)));
    assert_eq!(
        unsafe { w.invoke(index, &[high, big]) }.unwrap()[1],
        1 << 23
    );
    let pair = w.conses.cons(42, w.conses.nil()).unwrap();
    let hash = unsafe { w.invoke(a, &[pair]) }.unwrap()[1];
    assert!((2..=1 << 33).contains(&hash) && hash & 1 == 0);
    assert_eq!(unsafe { w.invoke(b, &[pair]) }.unwrap()[1], hash);
    let result = unsafe { w.invoke(index, &[pair, usize::MAX - 1]) }.unwrap();
    assert_eq!(result[1], (hash >> 10) & !1);

    let poll = w.install(verify(&files["ROOT-POLL"]).unwrap()).unwrap();
    w.bind(0, poll).unwrap();
    let caller = w.install(verify(&files["ROOT-HASH"]).unwrap()).unwrap();
    let meta = w.metadata(caller).unwrap();
    assert_eq!(meta.return_masks, [1]);
    assert_eq!(meta.poll_masks.len(), 1);
    let nil = w.conses.nil();
    let pair = w.conses.cons(42, nil).unwrap();
    let got = unsafe { w.invoke_values(caller, &[pair], Some(&mut [])) }.unwrap();
    assert_eq!(w.conses.fields(got[0]), Some((42, nil)));
    assert_eq!(got[1], got[2]);
    let other = w.install(verify(&files["ROOT-OTHER-KEY"]).unwrap()).unwrap();
    assert!(w.metadata(other).unwrap().poll_masks.is_empty());
}

fn check_sparse_return_maps(files: &HashMap<String, Vec<u8>>) {
    {
        let mut w = Window::reserve(1).unwrap();
        let write = w.install(verify(&files["SCALAR-STORE"]).unwrap()).unwrap();
        let read = w.install(verify(&files["SCALAR-READ"]).unwrap()).unwrap();
        let both = w.install(verify(&files["SCALAR-BOTH"]).unwrap()).unwrap();
        let text = w.conses.string("ab").unwrap();
        let tag = egcl_runtime::abi::CHARACTER_TAG as usize;
        for scalar in [0, 65, 0x7ff, 0xd7ff, 0xe000, 0x1f600, 0x10ffff] {
            let value = unsafe { w.invoke(write, &[text, 2, scalar * 2]) }.unwrap()[1];
            assert_eq!(value, (scalar << 4) | tag);
            assert_eq!(unsafe { w.invoke(read, &[text, 2]) }.unwrap()[1], scalar * 2);
            let got = unsafe { w.invoke_values(both, &[text, 2], Some(&mut [])) }.unwrap();
            assert_eq!(got, [scalar * 2, value]);
        }
        for args in [[0, 0], [text, tag], [text, 4], [text, usize::MAX - 1]] {
            assert!(unsafe { w.invoke(read, &args) }.is_err());
        }
        let join = w.install(verify(&files["SCALAR-JOIN"]).unwrap()).unwrap();
        let nil = w.conses.nil();
        let code = 0xd841 * 2;
        let masked = unsafe { w.invoke(join, &[text, 0, code, 0]) }.unwrap()[1];
        assert_eq!(masked, (65 << 4) | tag);
        assert!(unsafe { w.invoke(join, &[text, 0, code, nil]) }.is_err());
        let wide = unsafe { w.invoke(join, &[text, 0, 0x10000 * 2, nil]) }.unwrap()[1];
        assert_eq!(wide, (0x10000 << 4) | tag);
        for args in [
            [text, 0, 0xd800 * 2],
            [text, 0, 0xdfff * 2],
            [text, 0, 0x110000 * 2],
            [text, 0, usize::MAX - 1],
            [text, 0, tag],
            [text, 4, 130],
            [text, tag, 130],
            [0, 0, 130],
        ] {
            assert!(unsafe { w.invoke(write, &args) }.is_err());
        }
    }
    // The indexed error helper owns all three arguments through a GC.
    {
        let mut w = Window::reserve(2).unwrap();
        for (slot, key) in ["ROOT-CHAR-HANDLER", "ROOT-HANDLER"].iter().enumerate() {
            let handler = w.install(verify(&files[*key]).unwrap()).unwrap();
            w.bind(slot as u32, handler).unwrap();
        }
        let access = w.install(verify(&files["ROOT-CHAR-ACCESS"]).unwrap()).unwrap();
        assert_eq!(w.metadata(access).unwrap().return_masks, [0, 0]);
        let text = w.conses.string("a").unwrap();
        let ch = (90 << 4) | egcl_runtime::abi::CHARACTER_TAG as usize;
        assert_eq!(unsafe { w.invoke(access, &[text, 0, ch]) }.unwrap()[1], ch);
        let pair = w.conses.cons(84, w.conses.nil()).unwrap();
        let args = [pair, 2, ch];
        let got = unsafe { w.invoke_values(access, &args, Some(&mut [])) }.unwrap();
        assert_eq!(w.conses.fields(got[0]), Some((84, w.conses.nil())));
        assert_eq!(got[1..], [2, ch]);
    }
    // The only call from the large reader is a terminal failure.
    // Collect in its callee and check that the original arguments survive.
    {
        let mut w = Window::reserve(1).unwrap();
        let handler = w.install(verify(&files["ROOT-HANDLER"]).unwrap()).unwrap();
        w.bind(0, handler).unwrap();
        let obj = &files["ROOT-LARGE-READ"];
        let reader = w.install(verify(obj).unwrap()).unwrap();
        let meta = w.metadata(reader).unwrap();
        assert!(meta.frame.tagged_end > 64 * 8);
        assert_eq!(meta.return_masks, [0]);
        let mut bad = obj.clone();
        let fixups = u32::from_le_bytes(obj[48..52].try_into().unwrap()) as usize;
        bad[60 + 12 * fixups + 4] = 1;
        assert!(verify(&bad).is_err());
        let vector = w.conses.vector(2, 42).unwrap();
        assert_eq!(unsafe { w.invoke(reader, &[vector, 0]) }.unwrap()[1], 42);
        let pair = w.conses.cons(84, w.conses.nil()).unwrap();
        let result = unsafe { w.invoke_values(reader, &[pair, 0], Some(&mut [])) }.unwrap();
        assert_eq!(w.conses.fields(result[0]), Some((84, w.conses.nil())));
        let mixed = w
            .install(verify(&files["ROOT-MIXED-READ"]).unwrap())
            .unwrap();
        assert_eq!(w.metadata(mixed).unwrap().return_masks, [2, 0]);
        for id in [reader, mixed] {
            let vector = w.conses.vector(2, 86).unwrap();
            let result = unsafe { w.invoke_values(id, &[vector, 4], Some(&mut [])) }.unwrap();
            assert_eq!(result[1], 4);
            assert_eq!(unsafe { w.invoke(reader, &[result[0], 0]) }.unwrap()[1], 86);
        }
        let caller = w
            .install(verify(&files["ROOT-LARGE-CALL"]).unwrap())
            .unwrap();
        assert!(w.metadata(caller).unwrap().return_masks.is_empty());
    }
    {
        let mut w = Window::with_symbols(0, 1).unwrap();
        w.initialize_symbol_list(0, &[]).unwrap();
        let body = w.install(verify(&files["ROOT-RANGED-REGISTERS"]).unwrap()).unwrap();
        assert_eq!(w.metadata(body).unwrap().poll_masks.len(), 1);
        for n in 0..=6 {
            let nil = w.conses.nil();
            let args: Vec<_> = (0..n).map(|i| w.conses.cons(2 * i, nil).unwrap()).collect();
            let values = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
            for (i, &value) in values[..n].iter().enumerate() {
                assert_eq!(w.conses.fields(value), Some((2 * i, nil)));
            }
            assert!(values[n..6].iter().all(|&v| v == 0));
            assert_eq!(&values[6..], &[2 * n, nil]);
        }
    }
    let obj = &files["ROOT-CALLER"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    assert_eq!(word(52), 0x8000_0002);
    let masks = 60 + 12 * word(48) + 8;
    // Slot 16 is outside the frame, which holds four homes and a few spills.
    for (pos, value) in [(52, 2u32), (masks, 1 << 16), (masks + 4, 1 << 31)] {
        let mut bad = obj.clone();
        bad[pos..pos + 4].copy_from_slice(&value.to_le_bytes());
        assert!(verify(&bad).is_err());
    }
    let mut w = Window::reserve(1).unwrap();
    let poll = w.install(verify(&files["ROOT-POLL"]).unwrap()).unwrap();
    w.bind(0, poll).unwrap();
    let optional = w
        .install(verify(&files["ROOT-OPTIONAL"]).unwrap())
        .unwrap();
    let meta = w.metadata(optional).unwrap();
    assert_eq!(meta.arity, 6..=7);
    // Both count comparisons fit imm8. Reject a signed short count,
    // reversed branch conditions or a damaged raw-count spill.
    let original = &files["ROOT-OPTIONAL"];
    let text = original.len() - w.text(optional).unwrap().len();
    // PUSH RBP; MOV RBP,RSP; then SUB RSP in its imm32 or imm8 form.
    let guards = text + 4 + if original[text + 5] == 0x81 { 7 } else { 4 };
    assert_eq!(&original[guards..guards + 4], &[0x48, 0x83, 0xf9, 6]);
    for (offset, byte) in [(3, 128), (5, 0x87), (15, 0x82), (23, 0)] {
        let mut damaged = original.clone();
        damaged[guards + offset] = byte;
        assert!(verify(&damaged).is_err(), "bad count guard at {offset}");
    }
    assert_eq!(meta.return_masks, [1, 0]);
    assert_eq!(meta.poll_masks.len(), 1);
    // The untagged count below the homes must never be a GC root.
    let mut bad = files["ROOT-OPTIONAL"].clone();
    let fixups = u32::from_le_bytes(bad[48..52].try_into().unwrap()) as usize;
    let mask = 60 + 12 * fixups + 12;
    let out_of_range = 1u64 << (meta.frame.tagged_end / 8);
    bad[mask..mask + 8].copy_from_slice(&(1 | out_of_range).to_le_bytes());
    assert!(verify(&bad).is_err());
    for n in [6, 7] {
        let nil = w.conses.nil();
        let x = w.conses.cons(42, nil).unwrap();
        let y = w.conses.cons(84, nil).unwrap();
        let args = [x, nil, nil, nil, nil, nil, y];
        let got = unsafe { w.invoke_values(optional, &args[..n], Some(&mut [])) }.unwrap();
        let expected = if n == 6 { 42 } else { 84 };
        assert_eq!(w.conses.fields(got[0]), Some((expected, nil)));
    }
    let base = w.install(verify(&files["ROOT-COUNT-T1"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["ROOT-COUNT-T2"]).unwrap(), base, &[])
        .unwrap();
    assert_eq!(w.metadata(hot).unwrap().poll_masks.len(), 1);
    for n in [5, 4, 5] {
        let nil = w.conses.nil();
        let x = w.conses.cons(42, nil).unwrap();
        let args = [10, x, nil, nil, 6];
        let got = unsafe { w.invoke_values(hot, &args[..n], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 0);
        assert_eq!(w.conses.fields(got[0]), Some((42, nil)));
        assert_eq!(&got[1..], if n == 4 { &[8, 10] } else { &[10, 16] });
    }
    let nil = w.conses.nil();
    let x = w.conses.cons(84, nil).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    let args = [half, x, nil, nil, half];
    let got = unsafe { w.invoke_values(hot, &args, Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.fields(got[0]), Some((84, nil)));
    assert_eq!(&got[1..], &[10, 2]);
    // The allocation poll owns both inputs. At the next call only
    // the new pair survives, in spill slot 0 after the five homes.
    // The terminal CAR failure has no roots.
    let list = w.install(verify(&files["ROOT-LIST"]).unwrap()).unwrap();
    assert_eq!(w.metadata(list).unwrap().poll_masks, [6]);
    assert_eq!(w.metadata(list).unwrap().return_masks, [32, 0]);
    let nil = w.conses.nil();
    let head = w.conses.cons(42, nil).unwrap();
    let x = w.conses.cons(head, nil).unwrap();
    let tail = w.conses.cons(84, nil).unwrap();
    let got = unsafe { w.invoke_values(list, &[x, tail], Some(&mut [])) }.unwrap();
    let (first, rest) = w.conses.fields(got[0]).unwrap();
    assert_eq!(w.conses.fields(first), Some((42, nil)));
    assert_eq!(rest, got[1]);
    assert_eq!(w.conses.fields(rest), Some((84, nil)));
    let got = unsafe { w.invoke_values(list, &[42, nil], Some(&mut [])) }.unwrap();
    assert_eq!(got, [42]);

    let wide = w.install(verify(&files["ROOT-WIDE"]).unwrap()).unwrap();
    let meta = w.metadata(wide).unwrap();
    assert_eq!(meta.return_masks, [1 << 63, 1 << 63]);
    assert_eq!(meta.poll_masks.len(), 1);
    let spill = w
        .install(verify(&files["ROOT-POLL-SPILL"]).unwrap())
        .unwrap();
    let mask = w.metadata(spill).unwrap().poll_masks[0];
    assert_eq!(mask.count_ones(), 2);
    assert_ne!(mask >> 6, 0);
    for body in [wide, spill] {
        let nil = w.conses.nil();
        let a = w.conses.cons(42, nil).unwrap();
        let b = w.conses.cons(84, nil).unwrap();
        let got = unsafe { w.invoke_values(body, &[a, b], Some(&mut [])) }.unwrap();
        assert_eq!(w.conses.fields(got[0]), Some((84, nil)));
        assert_eq!(w.conses.fields(got[1]), Some((42, nil)));
    }
    let low = w
        .install(verify(&files["ROOT-LARGE-LOW"]).unwrap())
        .unwrap();
    assert_eq!(w.metadata(low).unwrap().return_masks, [1 << 31]);
    let pair = w.conses.cons(92, w.conses.nil()).unwrap();
    let values = unsafe { w.invoke_values(low, &[42, pair], Some(&mut [])) }.unwrap();
    assert_eq!(values[1], 42);
    assert_eq!(w.conses.fields(values[0]), Some((92, w.conses.nil())));

    let caller = w.install(verify(obj).unwrap()).unwrap();
    assert_eq!(w.metadata(caller).unwrap().return_masks, [2, 4]);
    // The unreachable second call is no longer emitted, so the one
    // remaining call has a sparse map with nothing live across it.
    let dense = w.install(verify(&files["ROOT-DENSE"]).unwrap()).unwrap();
    assert_eq!(w.metadata(dense).unwrap().return_masks, [0]);
    let nil = w.conses.nil();
    let x = w.conses.cons(42, nil).unwrap();
    let y = w.conses.cons(84, nil).unwrap();
    let results = unsafe { w.invoke_values(caller, &[x, y], Some(&mut [])) }.unwrap();
    assert_eq!(results.len(), 2);
    assert_eq!(w.conses.fields(results[0]), Some((42, nil)));
    assert_eq!(w.conses.fields(results[1]), Some((84, nil)));

    let base = w.install(verify(&files["ROOT-EXIT-T1"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["ROOT-EXIT-T2"]).unwrap(), base, &[])
        .unwrap();
    assert_eq!(w.metadata(hot).unwrap().return_masks, [2]);
    let half = w.numbers.rational(1, 2).unwrap();
    let pair = w.conses.cons(86, nil).unwrap();
    let results = unsafe { w.invoke_values(hot, &[half, pair], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.fields(results[0]), Some((86, nil)));
    assert_eq!(results[1], 2); // 1/2 + 1/2 as a tagged fixnum

    let base = w.install(verify(&files["ROOT-LEAF-T1"]).unwrap()).unwrap();
    let leaf = w
        .install_specialized(verify(&files["ROOT-LEAF-T2"]).unwrap(), base, &[])
        .unwrap();
    let meta = w.metadata(leaf).unwrap();
    assert!(meta.polls.is_empty() && meta.returns.is_empty() && meta.return_masks.is_empty());
    let code = w.text(leaf).unwrap();
    let entry = meta.resumes.iter().find(|r| r.operation == 1).unwrap();
    // Only the unallocated argument needs a home. The cold exit restores
    // live values then clears homes 2 and 3 together, and home 4 alone.
    use iced_x86::{Decoder, DecoderOptions, OpKind, Register};
    let stores = |bytes: &[u8]| {
        Decoder::new(64, bytes, DecoderOptions::NONE)
            .into_iter()
            .filter(|op| op.op0_kind() == OpKind::Memory && op.memory_base() == Register::RBP)
            .map(|op| op.memory_displacement64() as i64)
            .collect::<Vec<_>>()
    };
    assert_eq!(stores(&code[..entry.pc as usize]), [-16]);
    assert!(stores(code).ends_with(&[-32, -40]));
    let half = w.numbers.rational(1, 2).unwrap();
    for (arg, expected, exits) in [(2, 4, 0), (half, 2, 1)] {
        let result = unsafe { w.invoke_values(leaf, &[arg, nil], None) }.unwrap();
        assert_eq!(result, [nil, expected]);
        assert_eq!(w.last_deopts, exits);
    }

    let base = w.install(verify(&files["ROOT-WIDE-T1"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["ROOT-WIDE-T2"]).unwrap(), base, &[])
        .unwrap();
    assert_eq!(w.metadata(hot).unwrap().return_masks, [0xc001_0000]);
    let text = w.text(hot).unwrap();
    // MOVLPS at -128 and -240 must each stop just before a live home.
    assert!(text.windows(4).any(|b| b == [0x0f, 0x13, 0x45, 0x80]));
    assert!(
        text.windows(7)
            .any(|b| b == [0x0f, 0x13, 0x85, 0x10, 0xff, 0xff, 0xff])
    );
    for (arg, expected, exits) in [(2, 4, 0), (half, 2, 1)] {
        let pair = w.conses.cons(88, nil).unwrap();
        let results = unsafe { w.invoke_values(hot, &[arg, pair], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, exits);
        assert_eq!(w.conses.fields(results[0]), Some((88, nil)));
        assert_eq!(results, [results[0], results[0], results[0], expected]);
    }
}

fn check_frameless_return(files: &HashMap<String, Vec<u8>>) {
    let obj = &files["EARLY-SUB"];
    let start = obj.len() - u32::from_le_bytes(obj[44..48].try_into().unwrap()) as usize;
    assert_eq!(&obj[start + 16..start + 21], &[0x2d, 0, 0, 0, 0x80]);
    for at in [3, 4, 5, 8, 9, 10, 11, 14, 15, 16, 17, 21, 22, 23, 24] {
        let mut bad = obj.clone();
        bad[start + at] ^= 1;
        assert!(verify(&bad).is_err(), "accepted offset corruption at {at}");
    }
    let mut w = Window::reserve(1).unwrap();
    let id = w.install(verify(obj).unwrap()).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(id, &[6], None) }.unwrap(),
        [2147483654]
    );
    assert_eq!(unsafe { w.invoke(id, &[]) }, Err(1));
    assert_eq!(unsafe { w.invoke(id, &[2, 4]) }, Err(1));
    let left = w.install(verify(&files["LEFT-SUB"]).unwrap()).unwrap();
    assert_eq!(unsafe { w.invoke_values(left, &[6], None) }.unwrap(), [8]);

    let obj = &files["EARLY-SIX"];
    let start = obj.len() - u32::from_le_bytes(obj[44..48].try_into().unwrap()) as usize;
    let prefix = &obj[start..start + 28];
    assert_eq!(&prefix[26..], &[0xf8, 0xc3]);
    // Bad arity, wrong targets, mismatched TEST and CMP registers,
    // odd tagged literal, invalid return register, count and carry.
    for (at, value) in [
        (3, 5),
        (5, 0),
        (7, 0xff),
        (11, 1),
        (14, 0xfa),
        (15, 3),
        (16, 0x74),
        (17, 0),
        (20, 0xd8),
        (22, 2),
        (26, 0xf9),
        (27, 0x90),
    ] {
        let mut bad = obj.clone();
        bad[start + at] = value;
        assert!(verify(&bad).is_err(), "accepted prefix corruption at {at}");
    }
    let mut w = Window::reserve(1).unwrap();
    let id = w.install(verify(obj).unwrap()).unwrap();
    let mut args = [0, 42, 4, 6, (-6isize) as usize, 84];
    assert_eq!(unsafe { w.invoke_values(id, &args, None) }.unwrap(), [84]);
    assert_eq!(unsafe { w.invoke(id, &args[..5]) }, Err(1));
    assert_eq!(unsafe { w.invoke(id, &[0; 7]) }, Err(1));
    args[4] = (-4isize) as usize;
    assert_eq!(unsafe { w.invoke_values(id, &args, None) }.unwrap(), [42]);
    args[4] = w.numbers.rational(-5, 2).unwrap();
    assert_eq!(unsafe { w.invoke_values(id, &args, None) }.unwrap(), [84]);
    args[4] = w.numbers.rational(-3, 2).unwrap();
    assert_eq!(unsafe { w.invoke_values(id, &args, None) }.unwrap(), [42]);

    let mut w = Window::reserve(1).unwrap();
    // T2 omits the literal's frame store on a split entry. Have the
    // failure probe return the original RHS to check reconstruction.
    let right = w.install(verify(&files["NUMERIC-RIGHT"]).unwrap()).unwrap();
    w.bind(0, right).unwrap();
    let linked = w.install(verify(&files["EARLY-LINKED"]).unwrap()).unwrap();
    args[4] = w.conses.nil();
    assert_eq!(
        unsafe { w.invoke_values(linked, &args, None) }.unwrap(),
        [(-4isize) as usize]
    );

    let id = w.install(verify(&files["EARLY-LIVE"]).unwrap()).unwrap();
    let literal = (-4isize) as usize;
    let fraction = w.numbers.rational(-3, 2).unwrap();
    for argument in [0, fraction] {
        assert_eq!(
            unsafe { w.invoke_values(id, &[argument], None) }.unwrap(),
            [literal]
        );
    }
}

fn check_argument_offset(files: &HashMap<String, Vec<u8>>, variant: &str) {
    let mut w = Window::reserve(1).unwrap();
    let other = w.install(verify(&files["SELF-OTHER"]).unwrap()).unwrap();
    w.bind(0, other).unwrap();
    let base = w.install(verify(&files["OFFSET-T1"]).unwrap()).unwrap();
    w.bind(0, base).unwrap();
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let hot = w
        .install_compilation(&job, verify(&files[variant]).unwrap())
        .unwrap();
    w.promote(job, hot).unwrap();
    let arg = (-2isize) as usize; // tagged -1
    assert_eq!(
        unsafe { w.invoke_values(hot, &[arg], None) }.unwrap(),
        [198]
    );
    assert_eq!(w.last_deopts, 0);
    // A stale direct call must recover the staged 99 for the new binding.
    w.bind(0, other).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(hot, &[arg], None) }.unwrap(),
        [202]
    );
    assert_eq!(w.last_deopts, 1);
}

fn check_direct_recursion(files: &HashMap<String, Vec<u8>>) {
    check_argument_offset(files, "OFFSET-T2");
    check_argument_offset(files, "OFFSET-REG-T2");
    let obj = &files["SELF-T2"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let fix = (60..60 + 12 * word(48))
        .step_by(12)
        .find(|i| word(i + 4) == egcl_runtime::abi::SELF_SLOT as usize)
        .unwrap();
    let end = obj.len() - word(44) + word(fix) + 4;
    for index in [
        fix + 8,
        end - 11, // CALL may skip CMP/JNE only with the exact ECX value
        end + 3,
        end + 10,
        end + 12,
        end + 17,
        end + 18,
        end + 23,
    ] {
        let mut bad = obj.clone();
        bad[index] ^= 1;
        assert!(
            verify(&bad).is_err(),
            "accepted corrupted self call at {index}"
        );
    }
    let mut w = Window::reserve(1).unwrap();
    let other = w.install(verify(&files["SELF-OTHER"]).unwrap()).unwrap();
    w.bind(0, other).unwrap();
    let base = w.install(verify(&files["SELF-T1"]).unwrap()).unwrap();
    w.bind(0, base).unwrap();
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let hot = w.install_compilation(&job, verify(obj).unwrap()).unwrap();
    w.promote(job, hot).unwrap();
    assert_eq!(unsafe { w.invoke(base, &[10]) }.unwrap()[1], 0);
    assert_eq!(w.last_deopts, 0);
    let result = unsafe { w.invoke_rebinding(base, &[10], &mut [], hot, 0, other) }.unwrap();
    // Resume at (self 4) with the new binding, which adds two.
    assert_eq!(result, (Ok(vec![12]), true));
    assert_eq!(w.last_deopts, 1);
    w.bind(0, base).unwrap();
    assert_eq!(unsafe { w.invoke(base, &[10]) }.unwrap()[1], 0);
    assert_eq!(w.last_deopts, 0);
    // Same callable, different installed entry. Entering a pinned old
    // body must resume the original call and pick up the new entry.
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let newer = w.install_compilation(&job, verify(obj).unwrap()).unwrap();
    w.promote(job, newer).unwrap();
    assert_eq!(unsafe { w.invoke(hot, &[10]) }.unwrap()[1], 0);
    assert_eq!(w.last_deopts, 1);
    assert_eq!(unsafe { w.invoke(base, &[10]) }.unwrap()[1], 0);
    assert_eq!(w.last_deopts, 0);
}

fn check_reader_exit(files: &HashMap<String, Vec<u8>>) {
    for prefix in ["READER-EXIT", "READER-RANGE"] {
        check_reader_recovery(files, prefix);
    }
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["CLOSURE-541"]).unwrap()).unwrap();
    w.bind(0, base).unwrap();
    let make = w.install(verify(&files["CLOSURE-540"]).unwrap()).unwrap();
    let apply = w.install(verify(&files["CLOSURE-542"]).unwrap()).unwrap();
    let pair = w.conses.cons(42, 24).unwrap();
    let closure = unsafe { w.invoke(make, &[pair]) }.unwrap()[1];
    let job = w.begin_compilation(0, base, &[]).unwrap();
    let bytes = &files["CLOSURE-READER"];
    // The compact adjustment starts two bytes after the miss label.
    // Both checks must reject a target inside the LEA instruction.
    let word = |i: usize| u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap());
    let records = (60..60 + 12 * word(48) as usize).step_by(12);
    let exit = records
        .clone()
        .find(|i| word(i + 4) == egcl_runtime::abi::EXIT_BEFORE)
        .unwrap();
    let start = word(exit) - 18;
    let mut bad = bytes.clone();
    let mut changed = 0;
    for i in records {
        if word(i + 4) == 0 && word(i + 8) == start - 2 {
            bad[i + 8..i + 12].copy_from_slice(&(start + 1).to_le_bytes());
            changed += 1;
        }
    }
    assert_eq!(changed, 2);
    assert!(matches!(verify(&bad), Err(LoadError::Resume)));
    let hot = w.install_compilation(&job, verify(bytes).unwrap()).unwrap();
    w.promote(job, hot).unwrap();
    let got = unsafe { w.invoke_values(apply, &[closure, 12], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.fields(got[0]), Some((42, 24)));
    assert_eq!(got[1], 12);
}

fn check_reader_recovery(files: &HashMap<String, Vec<u8>>, prefix: &str) {
    let bytes = &files[&format!("{prefix}-T2")];
    let mut w = Window::reserve(1).unwrap();
    let poll = w.install(verify(&files["ROOT-POLL"]).unwrap()).unwrap();
    w.bind(0, poll).unwrap();
    let base = w
        .install(verify(&files[&format!("{prefix}-T1")]).unwrap())
        .unwrap();
    let hot = w
        .install_specialized(verify(bytes).unwrap(), base, &[])
        .unwrap();
    let nil = w.conses.nil();
    let pair = w.conses.cons(42, nil).unwrap();
    let got = unsafe { w.invoke_values(hot, &[42, pair], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, 1);
    assert_eq!(w.conses.fields(got[1]), Some((42, nil)));
    if prefix == "READER-RANGE" {
        assert_eq!([got[0], got[2], got[3]], [4, 0, 42]);
        let pair = w.conses.cons(64, nil).unwrap();
        let got = unsafe { w.invoke_values(hot, &[42, nil, pair], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, 1);
        assert_eq!([got[0], got[1], got[3]], [6, nil, 42]);
        assert_eq!(w.conses.fields(got[2]), Some((64, nil)));
    } else {
        assert_eq!([got[0], got[2], got[3]], [42; 3]);
    }

    // A different comparison base, different miss targets or a different
    // recovery operation must not authorize an outlined entry exit.
    let word = |i: usize| u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap());
    let text = bytes.len() - word(44) as usize;
    let records = (60..60 + 12 * word(48) as usize).step_by(12);
    let first = records
        .clone()
        .find(|&i| {
            i + 24 <= 60 + 12 * word(48) as usize
                && word(i + 4) == 0
                && word(i + 16) == 0
                && word(i + 8) == word(i + 20)
                && word(i + 12) == word(i) + 13
                // The two arity checks also have this spacing.
                && bytes[text + word(i) as usize + 4..].starts_with(&[0x81, 0x7f, 0xfb])
        })
        .unwrap();
    let exit = records
        .into_iter()
        .find(|i| word(i + 4) == egcl_runtime::abi::EXIT_BEFORE)
        .unwrap();
    let cmp = text + word(first) as usize + 4;
    if prefix == "READER-RANGE" {
        let restore = text + word(exit) as usize - 29;
        assert_eq!(&bytes[restore..restore + 4], &[0x48, 0x8b, 0x04, 0x24]);
        let mut bad = bytes.clone();
        bad[restore + 2] = 0x34;
        assert!(matches!(verify(&bad), Err(LoadError::Resume)));
    }
    for index in [cmp + 1, first + 8, exit + 8] {
        let mut bad = bytes.clone();
        bad[index] ^= 3;
        assert!(matches!(verify(&bad), Err(LoadError::Resume)));
    }
}

fn check_guard_chain(files: &HashMap<String, Vec<u8>>) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic};
    // Only the tag checks can fail in (if (< n 2) (+ n 1) (- n 2)).
    let mut bounded = Window::reserve(1).unwrap();
    let base = bounded
        .install(verify(&files["REAL-BOUND-T1"]).unwrap())
        .unwrap();
    let hot = bounded
        .install_specialized(verify(&files["REAL-BOUND-T2"]).unwrap(), base, &[])
        .unwrap();
    let half = bounded.numbers.rational(1, 2).unwrap();
    let five_halves = bounded.numbers.rational(5, 2).unwrap();
    let min = isize::MIN as usize;
    let max = isize::MAX as usize - 1;
    for (arg, expected) in [(min, min + 2), (2, 4), (4, 0), (max, max - 4)] {
        assert_eq!(unsafe { bounded.invoke(hot, &[arg]) }.unwrap()[1], expected);
        assert_eq!(bounded.last_deopts, 0);
    }
    for (arg, expected) in [(half, (3, 2)), (five_halves, (1, 2))] {
        let got = unsafe { bounded.invoke(hot, &[arg]) }.unwrap()[1];
        assert_eq!(
            unsafe { egcl_runtime::data::rational_parts(got) },
            Some(expected)
        );
        assert_eq!(bounded.last_deopts, 1);
    }
    // Recovery lives after the final return. Neither the other ADD
    // nor the physically nearest resume point owns the first exit.
    let chain = &files["CHAIN-PROVED"];
    let word = |i: usize| u32::from_le_bytes(chain[i..i + 4].try_into().unwrap());
    let record = (60..60 + 12 * word(48) as usize)
        .step_by(12)
        .find(|i| word(i + 4) == egcl_runtime::abi::EXIT_BEFORE && word(i + 8) == 1)
        .unwrap();
    for wrong in [2u32, 3] {
        let mut bad = chain.clone();
        bad[record + 8..record + 12].copy_from_slice(&wrong.to_le_bytes());
        assert!(matches!(verify(&bad), Err(LoadError::Resume)));
    }
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["CHAIN-T1"]).unwrap()).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    for (name, expected_tests) in [("CHAIN-CHECKED", 2), ("CHAIN-PROVED", 0)] {
        let obj = verify(&files[name]).unwrap();
        assert_eq!(obj.frame_exits(), 2);
        let hot = w.install_specialized(obj, base, &[]).unwrap();
        let pc = |site| {
            w.metadata(hot)
                .unwrap()
                .resumes
                .iter()
                .find(|r| r.operation == site && r.phase == Phase::Before)
                .unwrap()
                .pc as usize
        };
        let text = &w.text(hot).unwrap()[pc(2)..pc(3)];
        let ops: Vec<_> = Decoder::new(64, text, DecoderOptions::NONE)
            .into_iter()
            .map(|ins| ins.mnemonic())
            .collect();
        assert_eq!(
            ops.iter().filter(|&&m| m == Mnemonic::Test).count(),
            expected_tests
        );
        assert!(ops.contains(&Mnemonic::Jo));
        assert!(!ops.contains(&Mnemonic::Jno));
        assert!(!ops.contains(&Mnemonic::Jmp));
        eprintln!(
            "{name} second add has {} instructions, {expected_tests} tag tests",
            ops.len()
        );
        assert_eq!(unsafe { w.invoke(hot, &[10, 4]) }.unwrap()[1], 18);
        assert_eq!(w.last_deopts, 0);
        assert_eq!(unsafe { w.invoke(hot, &[10, half]) }.unwrap()[1], 12);
        assert_eq!(w.last_deopts, 1);
        let big = unsafe { w.invoke(hot, &[isize::MAX as usize - 3, 2]) }.unwrap()[1];
        assert_eq!(integer_value(big), Some(1 << 62));
        assert_eq!(w.last_deopts, 1);
    }
}

fn check_assigned_guards(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["GUARD-T1"]).unwrap()).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    for key in ["GUARD-0", "GUARD-1", "GUARD-2", "GUARD-PROFILE"] {
        let guarded_sub = usize::from(key != "GUARD-PROFILE");
        let obj = verify(&files[key]).unwrap();
        assert_eq!(obj.frame_exits(), 1 + guarded_sub);
        let hot = w.install_specialized(obj, base, &[]).unwrap();
        for (a, b, c, expected, exits) in [
            (10, 6, 2, (7, 1), 0),
            (half, 6, 2, (5, 2), 1),
            (10, half, 2, (9, 2), 1),
            (10, 6, half, (15, 2), guarded_sub),
        ] {
            w.conses = egcl_runtime::heap::ConsSpace::new(2);
            let old = w.conses.cons(22, 44).unwrap();
            let values = unsafe { w.invoke_values(hot, &[a, b, c, old], Some(&mut [])) }.unwrap();
            assert_eq!(w.last_deopts, exits, "{key}");
            assert_eq!(values.len(), 2);
            assert_eq!(
                unsafe { egcl_runtime::data::rational_parts(values[0]) },
                Some(expected)
            );
            assert_ne!(old, values[1]);
            assert_eq!(w.conses.fields(values[1]), Some((22, 44)));
        }
        for (args, exits) in [
            ([isize::MAX as usize - 1, 2, 0, 0], 1),
            ([isize::MIN as usize, 0, 2, 0], guarded_sub),
        ] {
            // Fixnum overflow deopts, then resumes with a bignum.
            assert!(unsafe { w.invoke(hot, &args) }.is_ok());
            assert_eq!(w.last_deopts, exits);
        }
    }
}

fn check_exit_records(files: &HashMap<String, Vec<u8>>) {
    let obj = &files["EXIT-0"];
    let word = |i: usize| u32::from_le_bytes(obj[i..i + 4].try_into().unwrap()) as usize;
    let fix = (60..60 + 12 * word(48))
        .step_by(12)
        .find(|i| word(i + 4) == egcl_runtime::abi::EXIT_BEFORE as usize)
        .unwrap();
    let jump = obj.len() - word(44) + word(fix);
    // The exit opens with LEA RSP,[RBP-frame]: 7 bytes, or 4 below 128.
    let lea = if obj[jump - 18..jump - 15] == [0x48, 0x8d, 0x65] { jump - 18 } else { jump - 21 };
    // Wrong opcode, adjustment, phase, site and legacy relocation.
    for (at, v) in [
        (lea, 0),
        (lea + 3, 0),
        (fix + 4, 19),
        (fix + 8, 8),
        (fix + 4, 4),
    ] {
        let mut bad = obj.clone();
        bad[at] = v;
        assert!(verify(&bad).is_err());
    }
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["ASSIGN-T1"]).unwrap()).unwrap();
    let mut wrong = obj.clone();
    wrong[jump - 5] = 6; // Five and six homes both round to 48 bytes.
    assert_eq!(
        w.install_specialized(verify(&wrong).unwrap(), base, &[]),
        Err(LoadError::Resume)
    );
    assert_eq!(w.install(verify(obj).unwrap()), Err(LoadError::Resume));
    let leaf = w.install(verify(&files["add1"]).unwrap()).unwrap();
    w.bind(0, leaf).unwrap();
    let single = w.install(verify(&files["PRIMARY-T1"]).unwrap()).unwrap();
    assert_eq!(
        w.install_specialized(verify(&files["PACKET-EXIT"]).unwrap(), single, &[]),
        Err(LoadError::Resume)
    );

    let t1 = w.install(verify(&files["RANGE-T1"]).unwrap()).unwrap();
    for key in ["RANGE-EXIT-0", "RANGE-EXIT-1"] {
        let id = w
            .install_specialized(verify(&files[key]).unwrap(), t1, &[])
            .unwrap();
        for n in [2, 3] {
            w.conses = egcl_runtime::heap::ConsSpace::new(2);
            let old = w.conses.cons(2, 4).unwrap();
            let args = [14, 22, old];
            let values = unsafe { w.invoke_values(id, &args[..n], Some(&mut [])) }.unwrap();
            assert_eq!(w.last_deopts, 1);
            assert_eq!(values[..2], [58, 2 * n]);
            if n == 3 {
                assert_ne!(old, values[2]);
                assert_eq!(w.conses.fields(values[2]), Some((2, 4)));
            }
        }
    }
}

// Follow the successful tag checks (all fall through) and skip inline
// helper blocks. Count the same resume interval in both installed bodies.
fn hit_counts(w: &Window, id: usize, end: u32) -> (usize, usize) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic, Register};
    let pc = |site| {
        w.metadata(id)
            .unwrap()
            .resumes
            .iter()
            .find(|r| r.operation == site && r.phase == Phase::Before)
            .unwrap()
            .pc as usize
    };
    let bytes = &w.text(id).unwrap()[pc(1)..pc(end)];
    let mut decoder = Decoder::new(64, bytes, DecoderOptions::NONE);
    let (mut instructions, mut frame) = (0, 0);
    while decoder.can_decode() {
        let ins = decoder.decode();
        assert!(!ins.is_invalid());
        instructions += 1;
        if ins.mnemonic() == Mnemonic::Jmp {
            let next = ins.near_branch_target();
            assert!(next >= decoder.ip() && next <= bytes.len() as u64);
            decoder.set_position(next as usize).unwrap();
            decoder.set_ip(next);
        }
        if ins.memory_base() == Register::RBP {
            frame += 1;
        }
    }
    (instructions, frame)
}

fn check_list_leaves(files: &HashMap<String, Vec<u8>>) {
    let mut counts = Vec::new();
    for i in 0..5 {
        let mut w = Window::reserve(1).unwrap();
        let id = w
            .install(verify(&files[&format!("LEAF-{i}")]).unwrap())
            .unwrap();
        let nil = w.conses.nil();
        for tail in [nil, 42] {
            let next = w.conses.cons(18, tail).unwrap();
            let head = w.conses.cons(14, next).unwrap();
            assert_eq!(
                unsafe { w.invoke(id, &[head, 66]) }.unwrap(),
                [3, 14, if tail == nil { 18 } else { nil }, 66]
            );
        }
        assert_eq!(
            unsafe { w.invoke(id, &[nil, 66]) }.unwrap(),
            [3, nil, nil, 66]
        );
        assert!(unsafe { w.invoke(id, &[42, 66]) }.is_err());
        counts.push(hit_counts(&w, id, 6));
    }
    eprintln!("List prefix (instructions, frame accesses) {counts:?}");
    assert!(counts[4].0 < counts[0].0);
    assert!(counts[4].1 < counts[0].1);
}

fn check_assigned(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["REMAT-T1"]).unwrap()).unwrap();
    let exit = w
        .install_specialized(verify(&files["REMAT-EXIT"]).unwrap(), base, &[])
        .unwrap();
    assert_eq!(
        unsafe { w.invoke(exit, &[]) }.unwrap()[1],
        (-2isize) as usize
    );
    assert_eq!(w.last_deopts, 1);
    for key in [
        "ASSIGN-T1",
        "ASSIGN-0",
        "ASSIGN-1",
        "ASSIGN-2",
        "ASSIGN-3",
        "EXIT-0",
        "EXIT-1",
        "EXIT-2",
        "EXIT-3",
    ] {
        let mut w = Window::reserve(1).unwrap();
        let exit = key.starts_with("EXIT-");
        let obj = verify(&files[key]).unwrap();
        let id = if exit {
            let t1 = w.install(verify(&files["ASSIGN-T1"]).unwrap()).unwrap();
            let id = w.install_specialized(obj, t1, &[]).unwrap();
            if key == "EXIT-0" {
                assert!(w.metadata(id).unwrap().frame.size > w.metadata(t1).unwrap().frame.size);
            }
            id
        } else {
            w.install(obj).unwrap()
        };
        assert_eq!(w.metadata(id).unwrap().polls.len(), 1);
        for (x, y) in [(0isize, 0isize), (-1, 127), (7, 103), (127, 0), (8, 9)] {
            w.conses = egcl_runtime::heap::ConsSpace::new(2);
            let old = w.conses.cons(22, 44).unwrap();
            let args = [(x * 2) as usize, (y * 2) as usize, old];
            // One live cons, rooted only by generated code across a moving poll.
            let [count, sum, diff, moved] =
                unsafe { w.invoke_with_gc(id, &args, Some(&mut [])) }.unwrap();
            assert_eq!(w.last_deopts, usize::from(exit));
            assert_eq!(count, 3);
            assert_eq!(sum, (2 * ((x & 127) + (y & 127))) as usize, "{key}");
            assert_eq!(diff, (2 * ((x & 127) - (y & 127))) as usize, "{key}");
            assert_ne!(moved, old, "{key}");
            assert_eq!(w.conses.fields(moved), Some((22, 44)));
        }
    }
    for (name, leaf) in [("PRIMARY", "add1"), ("PACKET", "LONG"), ("JOIN", "LONG")] {
        let mut w = Window::reserve(1).unwrap();
        let f = w.install(verify(&files[leaf]).unwrap()).unwrap();
        w.bind(0, f).unwrap();
        let t1 = w
            .install(verify(&files[&format!("{name}-T1")]).unwrap())
            .unwrap();
        let id = w
            .install_specialized(verify(&files[&format!("{name}-EXIT")]).unwrap(), t1, &[])
            .unwrap();
        if name == "PRIMARY" {
            assert_eq!(unsafe { w.invoke_values(id, &[12], None) }.unwrap(), [14]);
        } else if name == "JOIN" {
            assert_eq!(
                unsafe { w.invoke_values(id, &[12], None) }.unwrap(),
                [12; 130]
            );
        } else {
            w.conses = egcl_runtime::heap::ConsSpace::new(2);
            let old = w.conses.cons(22, 44).unwrap();
            let values = unsafe { w.invoke_values(id, &[old], Some(&mut [])) }.unwrap();
            assert_eq!(values.len(), 130);
            assert_ne!(values[0], old);
            assert!(values.iter().all(|v| *v == values[0]));
            assert_eq!(w.conses.fields(values[0]), Some((22, 44)));
        }
        assert_eq!(w.last_deopts, 1);
    }
    let mut w = Window::reserve(1).unwrap();
    let leaf = w.install(verify(&files["ASSIGN-POLL"]).unwrap()).unwrap();
    w.bind(0, leaf).unwrap();
    let caller = w
        .install(verify(&files["ASSIGN-PRESSURE"]).unwrap())
        .unwrap();
    w.conses = egcl_runtime::heap::ConsSpace::new(8);
    let mut args = [0, 6, 0, 0, 0, 0];
    for (i, root) in args[2..].iter_mut().enumerate() {
        *root = w.conses.cons(2 * i, 14).unwrap();
    }
    // All four conses survive three leaf polls solely via the calling frame.
    let values = unsafe { w.invoke_values(caller, &args, Some(&mut [])) }.unwrap();
    assert_eq!(values.len(), 5);
    assert_eq!(values[0], 6);
    for (i, moved) in values[1..].iter().enumerate() {
        assert_ne!(*moved, args[i + 2]);
        assert_eq!(w.conses.fields(*moved), Some((2 * i, 14)));
    }
    for key in ["TIED-T1", "TIED-0", "TIED-1", "TIED-2"] {
        let id = w.install(verify(&files[key]).unwrap()).unwrap();
        for x in 0usize..128 {
            for y in [0usize, 7, 63, 127] {
                // Bounded tagged arithmetic, no allocation or external references.
                let result = unsafe { w.invoke(id, &[2 * x, 2 * y]) }.unwrap();
                let value = 4 * (y as isize - 2 * x as isize);
                assert_eq!((result[0], result[1]), (1, value as usize), "{key}");
            }
        }
    }
}

fn check_pruned_ssa(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    for (name, replay, expected) in [("T1-LITERAL-RETURN", true, 84), ("T1-COPY-RETURN", false, 22)] {
        let id = w.install(verify(&files[name]).unwrap()).unwrap();
        let points = &w.metadata(id).unwrap().resumes;
        assert_eq!(points.len(), 2);
        assert_eq!(points[0].pc == points[1].pc, replay);
        let result = unsafe { w.invoke_values(id, &[22], None) }.unwrap();
        assert_eq!(result, [expected]);
    }
    let [base, off, on, folded] =
        ["RANGES-T1", "RANGES-OFF", "RANGES-ON", "SELECT-FOLD"].map(|key| {
            let body = w.install(verify(&files[key]).unwrap()).unwrap();
            assert_eq!(w.metadata(body).unwrap().polls.len(), 1);
            body
        });
    // Each tier allocates its own bignum, so compare numeric values.
    let decode = |values: Vec<usize>| -> Vec<Result<egcl_runtime::bignum::Rat, usize>> {
        values
            .into_iter()
            .map(|v| unsafe { egcl_runtime::data::exact(v) }.ok_or(v))
            .collect()
    };
    for x in [isize::MIN, -2, 0, 2, isize::MAX - 3, isize::MAX - 1] {
        // Each body takes one tagged fixnum and increments it after a poll.
        // MOST-POSITIVE-FIXNUM + 1 resumes with a bignum.
        let args = [x as usize];
        let expected = decode(unsafe { w.invoke_values(base, &args, None) }.unwrap());
        let sum = egcl_runtime::bignum::Int::from_i128(((x >> 1) + 1) as i128);
        assert!(expected.contains(&Ok(egcl_runtime::bignum::Rat::integer(sum))));
        for body in [off, on, folded] {
            assert_eq!(decode(unsafe { w.invoke_values(body, &args, None) }.unwrap()), expected);
        }
    }
    assert_eq!(files["SELECT-T1"], files["SELECT-OFF"]);
    let [checked, selected] = ["SELECT-OFF", "SELECT-ON"].map(|key| {
        let body = w.install(verify(&files[key]).unwrap()).unwrap();
        assert_eq!(w.metadata(body).unwrap().polls.len(), 1);
        body
    });
    assert!(w.text(selected).unwrap().len() < w.text(checked).unwrap().len());
    for x in -256isize..256 {
        let expected = (1 << 30) - ((((x & 255) - 65) * 2) & 127) + 3;
        for body in [checked, selected] {
            // Each function masks one tagged input before the bounded arithmetic.
            let result = unsafe { w.invoke(body, &[(x * 2) as usize]) }.unwrap();
            assert_eq!((result[0], result[1]), (1, (expected * 2) as usize));
        }
    }
    for key in ["LOOP-PLAIN", "LOOP-PADDED"] {
        let body = w.install(verify(&files[key]).unwrap()).unwrap();
        // The header poll, and the poll-shaped site that reports a limit
        // that is not an integer.
        assert_eq!(w.metadata(body).unwrap().polls.len(), 2);
        for n in [-1isize, 0, 1, 127] {
            // The loop polls before each signed comparison with the tagged limit.
            let result = unsafe { w.invoke(body, &[0, (2 * n) as usize]) }.unwrap();
            assert_eq!((result[0], result[1]), (1, (2 * n.max(0)) as usize));
        }
    }
    for case in ["DIAMOND", "IRREDUCIBLE", "PREHEADER"] {
        let mut window = Window::reserve(1).unwrap();
        for suffix in ["-T1", "-ORACLE", ""] {
            let body = window
                .install(verify(&files[&format!("{case}{suffix}")]).unwrap())
                .unwrap();
            for x in -12isize..=12 {
                for y in -12isize..=12 {
                    let expected = if case == "DIAMOND" {
                        if x == y { 8 } else { 7 }
                    } else {
                        x.max(y)
                    };
                    let args = [(x * 2) as usize, (y * 2) as usize];
                    // Generated leaf code uses two bounded tagged fixnums and no polls.
                    let result = unsafe { window.invoke(body, &args) }.unwrap();
                    assert_eq!(
                        (result[0], result[1]),
                        (1, (expected * 2) as usize),
                        "{case}{suffix} {x} {y}"
                    );
                }
            }
        }
    }
}

fn check_ssa(bytes: &[u8], add: &[u8]) {
    let mut w = Window::reserve(1).unwrap();
    let add = w.install(verify(add).unwrap()).unwrap();
    w.bind(0, add).unwrap();
    let id = w.install(verify(bytes).unwrap()).unwrap();
    let meta = w.metadata(id).unwrap();
    assert_eq!(meta.definition, 42);
    assert!(
        meta.resumes
            .iter()
            .any(|r| r.phase == Phase::AfterCall && r.operation == 5)
    );
    // The fixture computes X + (2 + 3) via a single bounded direct call.
    unsafe {
        for x in -1000isize..=1000 {
            assert_eq!(
                w.invoke(id, &[(x * 2) as usize]).unwrap()[1],
                ((x + 5) * 2) as usize
            );
        }
        let big = w.invoke(id, &[i64::MAX as usize - 1]).unwrap()[1];
        assert_eq!(integer_value(big), Some((1 << 62) + 4));
    }
}

fn check_moving_gc(files: &HashMap<String, Vec<u8>>) {
    for (name, caller) in [
        ("POLL-BASE", "POLL-OUTER"),
        ("POLL-SSA", "POLL-OUTER"),
        ("POLL-BASE", "POLL-INVOKE-T2"),
        ("POLL-SSA", "POLL-INVOKE"),
    ] {
        let bytes = &files[name];
        let mut w = Window::reserve(1).unwrap();
        let inner = w.install(verify(bytes).unwrap()).unwrap();
        assert_eq!(w.metadata(inner).unwrap().polls.len(), 1);
        w.bind(0, inner).unwrap();
        let outer = w.install(verify(&files[caller]).unwrap()).unwrap();
        let pair = w.conses.cons(42, 84).unwrap();
        let hash = w.conses.identity_hash(pair);
        let mut external = [pair];
        // The inner function polls with both frames fully mapped. The only
        // live host alias is in external. Re-read it after every call.
        unsafe {
            for (offset, expected) in [(16, 84), (0, 42)] {
                let before = external[0];
                let [count, inside, outside, allocated] = w
                    .invoke_with_gc(outer, &[before, offset], Some(&mut external))
                    .unwrap();
                assert_ne!(external[0], before);
                assert_eq!((count, inside, outside), (3, expected, expected));
                assert_eq!(w.conses.fields(allocated), Some((expected, external[0])));
                assert_eq!(w.conses.identity_hash(external[0]), hash);
            }
            let old = external[0];
            assert_eq!(
                w.invoke_with_gc(outer, &[old, 32], Some(&mut external)),
                Err(2)
            );
            assert_eq!(old, external[0]);
        }
    }
}

fn check_allocation_poll(bytes: &[u8], optimized: Option<&[u8]>) {
    let mut w = Window::reserve(1).unwrap();
    w.conses = egcl_runtime::heap::ConsSpace::new(2);
    let id = w.install(verify(bytes).unwrap()).unwrap();
    let id = match optimized {
        Some(body) => w
            .install_specialized(verify(body).unwrap(), id, &[])
            .unwrap(),
        None => id,
    };
    let old = w.conses.cons(2, 4).unwrap();
    let hash = w.conses.identity_hash(old);
    w.conses.cons(6, 8).unwrap(); // unreachable
    // Only one live argument, exclusively in the mapped native frame.
    // No external root can keep it alive or supply a corrected address.
    let [n, pair, moved, _] = unsafe { w.invoke_with_gc(id, &[old], Some(&mut [])) }.unwrap();
    assert_eq!(w.last_deopts, usize::from(optimized.is_some()));
    assert_eq!(n, 2);
    assert_ne!(moved, old);
    assert_eq!(w.conses.fields(old), None);
    assert_eq!(w.conses.fields(moved), Some((2, 4)));
    assert_eq!(w.conses.fields(pair), Some((moved, 32)));
    assert_eq!(w.conses.identity_hash(moved), hash);

    for old_capacity in [0, 1] {
        w.conses = egcl_runtime::heap::ConsSpace::with_old_capacity(1, old_capacity);
        let mut root = [w.conses.cons(2, 4).unwrap()];
        let old = root[0];
        // The entire nursery survives. Promotion can fail only after the
        // first copy has updated the roots, even on the transfer path.
        let result = unsafe { w.invoke_with_gc(id, &[old], Some(&mut root)) };
        assert_ne!(root[0], old);
        assert_eq!(w.conses.fields(root[0]), Some((2, 4)));
        if old_capacity == 0 {
            assert_eq!(result, Err(3));
        } else {
            assert_eq!(result.unwrap()[2], root[0]);
        }
    }

    // The high bit in the sole map PC distinguishes the active poll from a
    // suspended named call. Corrupt it without changing any instruction.
    let mut corrupt = bytes.to_vec();
    let count = u32::from_le_bytes(bytes[48..52].try_into().unwrap()) as usize;
    corrupt[60 + count * 12 + 3] ^= 0x80;
    assert!(verify(&corrupt).is_err());
}

fn check_kernels(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::data::rational_parts;
    for tier in ["BASE", "SSA", "SPLIT", "SPEC"] {
        let mut w = Window::reserve(1).unwrap();
        let body = |name: &str, suffix: &str| verify(&files[&format!("{name}-{suffix}")]).unwrap();
        let inc = w.install(body("BENCH-INC", "BASE")).unwrap();
        w.bind(0, inc).unwrap();
        let replacement = w.install(body("REPLACEMENT", "BASE")).unwrap();
        let install = |w: &mut Window, name: &str| {
            if matches!(tier, "BASE" | "SSA") {
                return w.install(body(name, tier)).unwrap();
            }
            let baseline = w.install(body(name, "BASE")).unwrap();
            assert_eq!(
                w.install_specialized(body(name, tier), inc, &[inc]),
                Err(LoadError::Resume)
            );
            w.install_specialized(body(name, tier), baseline, &[inc])
                .unwrap()
        };
        let named = install(&mut w, "BENCH-NAMED");
        let arith = install(&mut w, "BENCH-ARITHMETIC");
        let counted = install(&mut w, "COUNTED");
        let ordered = install(&mut w, "ORDERED");
        let v = w.conses.vector(8192, 0).unwrap();
        for i in 0..8192 {
            assert!(w.conses.store_element(v, i, (i % 4) * 2));
        }
        // Trusted source with bounded calls, tagged arguments, and an array
        // whose backing allocation lives throughout all native invocations.
        unsafe {
            assert_eq!(w.invoke(ordered, &[20]).unwrap()[1], 26);
            assert_eq!(w.invoke(counted, &[200]).unwrap()[1], 9900);
            assert_eq!(w.invoke(named, &[0, v]).unwrap()[1], 0);
            assert_eq!(w.invoke(named, &[32768, v]).unwrap()[1], 49152);
            assert_eq!(w.last_deopts, 0);
            if tier == "SPEC" {
                assert!(w.metadata(named).unwrap().returns.is_empty());
            }
            if tier == "SPLIT" {
                assert_eq!(w.metadata(named).unwrap().returns.len(), 1);
            }
            assert_eq!(w.invoke(arith, &[32768, v, 8]).unwrap()[1], 49160);
            assert_eq!(w.invoke(named, &[2, 0]), Err(2));
            let empty = w.conses.vector(0, 0).unwrap();
            assert_eq!(w.invoke(named, &[2, empty]), Err(2));
            // A speculative length check may fail even for a legal access.
            // Resume at entry, before any effect, including on a zero-trip loop.
            let tiny = w.conses.vector(1, 0).unwrap();
            assert!(w.conses.store_element(tiny, 0, 12));
            assert_eq!(w.invoke(named, &[2, tiny]).unwrap()[1], 12);
            if matches!(tier, "SPEC" | "SPLIT") {
                assert_eq!(w.last_deopts, 1);
            }
            assert_eq!(w.invoke(named, &[0, 0]).unwrap()[1], 0);
            assert_eq!(w.invoke(named, &[4, tiny]), Err(2));
            let half = w.numbers.rational(1, 2).unwrap();
            let result = w.invoke(arith, &[4, v, half]).unwrap()[1];
            assert_eq!(rational_parts(result), Some((3, 2)));
            // The counter increment is proven safe. The running sum is not.
            assert!(w.invoke(arith, &[4, v, isize::MAX as usize - 1]).is_ok());
            if tier == "SPEC" {
                assert_eq!(w.last_deopts, 1);
            }
            assert!(
                w.conses
                    .store_element(v, 777, w.numbers.rational(3, 2).unwrap())
            );
            for id in [named, arith] {
                let args = [16384, v, 0];
                let val = w
                    .invoke(id, &args[..if id == named { 2 } else { 3 }])
                    .unwrap()[1];
                assert_eq!(rational_parts(val), Some((24577, 2)));
                if tier == "SPEC" {
                    assert_eq!(w.last_deopts, 1);
                }
            }
            w.bind(0, replacement).unwrap();
            let val = w.invoke(named, &[16384, v]).unwrap()[1];
            assert_eq!(rational_parts(val), Some((-24577, 2)));
            if tier == "SPEC" {
                assert_eq!(w.last_deopts, 1);
            }
        }
    }
}

fn check_argument_ranges(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let bytes = &files["RANGE"];
    let body = verify(bytes).unwrap();
    assert_eq!(body.argument_counts(), 1..=257);
    let base = w.install(body).unwrap();
    let hot = w
        .install_specialized(verify(&files["RANGE-T2"]).unwrap(), base, &[])
        .unwrap();
    assert_eq!(
        w.install_specialized(verify(&files["OTHER-RANGE"]).unwrap(), base, &[]),
        Err(LoadError::Resume)
    );
    let spill = bytes
        .windows(4)
        .position(|b| b == [0x48, 0x89, 0x0c, 0x24])
        .unwrap();
    let mut damaged = bytes.clone();
    damaged[spill + 2] = 0x04;
    assert!(matches!(verify(&damaged), Err(LoadError::Format)));
    for target in [base, hot] {
        assert_eq!(unsafe { w.invoke(target, &[]) }, Err(1));
        assert_eq!(unsafe { w.invoke(target, &[0; 258]) }, Err(1));
        let text = w.conses.string("root").unwrap();
        let object = w.conses.instance(FIRST_INSTANCE_LAYOUT, &[text]).unwrap();
        let hash = w.conses.identity_hash(object).unwrap();
        let result = unsafe { w.invoke_values(target, &[object; 7], Some(&mut [])) }.unwrap();
        let moved = result[1];
        assert_ne!(object, moved);
        assert_eq!(result[2], moved);
        assert_eq!(w.conses.identity_hash(moved), Some(hash));
        let leaf = w.conses.slot(moved, 0).unwrap();
        assert_ne!(leaf, text);
        assert_eq!(w.conses.string_value(leaf).as_deref(), Some("root"));
        for n in [1, 5, 6, 7, 8, 9, 255, 256, 257] {
            let cell = w.conses.cons(10, 12).unwrap();
            let args = vec![cell; n];
            let result = unsafe { w.invoke_values(target, &args, Some(&mut [])) }.unwrap();
            let moved = result[1];
            assert_ne!(moved, cell);
            assert_eq!(w.conses.fields(moved), Some((10, 12)));
            let arg = |i| if i < n { moved } else { 0 };
            assert_eq!(result, [n * 2, moved, arg(6), arg(255), arg(256)]);
        }
    }
}

fn check_argument_vectors(files: &HashMap<String, Vec<u8>>) {
    for n in [257, 513, 1024] {
        let mut w = Window::reserve(1).unwrap();
        let base = w
            .install(verify(&files[&format!("VECTOR-{n}")]).unwrap())
            .unwrap();
        let opt = w
            .install_specialized(
                verify(&files[&format!("VECTOR-{n}-T2")]).unwrap(),
                base,
                &[],
            )
            .unwrap();
        for target in [base, opt] {
            let mut args: Vec<_> = (0..n).map(|i| 2 * i).collect();
            let cell = w.conses.cons(8, 12).unwrap();
            args[6] = cell;
            args[n - 1] = cell;
            let result = unsafe { w.invoke_values(target, &args, Some(&mut [])) }.unwrap();
            assert_ne!(result[6], cell);
            assert_eq!(w.conses.fields(result[6]), Some((8, 12)));
            args[6] = result[6];
            args[n - 1] = result[6];
            assert_eq!(result, args);
            assert_eq!(unsafe { w.invoke(target, &args[..n - 1]) }, Err(1));
        }
        if n != 257 {
            continue;
        }
        let padded = w.install(verify(&files["SEVEN-PADDED"]).unwrap()).unwrap();
        assert_eq!(
            w.install_specialized(verify(&files["VECTOR-257-T2"]).unwrap(), padded, &[]),
            Err(LoadError::Resume)
        );
        w.bind(0, base).unwrap();
        let caller = w.install(verify(&files["PACK"]).unwrap()).unwrap();
        let fast = w
            .install_specialized(verify(&files["PACK-T2"]).unwrap(), caller, &[])
            .unwrap();
        for target in [base, opt] {
            w.bind(0, target).unwrap();
            for id in [caller, fast] {
                for force in [false, true] {
                    let cell = w.conses.cons(8, 12).unwrap();
                    let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
                    let result = unsafe { w.invoke_values(id, &[cell], roots) }.unwrap();
                    assert_eq!(result.len(), n);
                    assert_eq!(result[6] != cell, force);
                    assert_eq!(result[6], result[256]);
                    assert_eq!(w.conses.fields(result[6]), Some((8, 12)));
                    assert_eq!(
                        w.last_deopts,
                        if force {
                            usize::from(id == fast) + usize::from(target == opt)
                        } else {
                            0
                        }
                    );
                    for (i, &v) in result.iter().enumerate() {
                        if i != 6 && i != 256 {
                            assert_eq!(v, 2 * i);
                        }
                    }
                }
            }
        }
    }
}

fn check_tail_invokes(files: &HashMap<String, Vec<u8>>) {
    let jump = [0x48, 0x8d, 0x65, 0, 0x5d, 0xff, 0x60, 5];
    for name in ["TAIL-FIXED", "TAIL-RANGED", "TAIL-STACK", "TAIL-WIDE"] {
        let object = &files[name];
        verify(object).unwrap();
        let site = object.windows(jump.len()).position(|w| w == jump);
        if matches!(name, "TAIL-STACK" | "TAIL-WIDE") {
            assert!(site.is_none(), "{name}");
            continue;
        }
        // Only the forwarding frame can keep this argument alive.
        // Resolve the symbol after the forced collection, then pass
        // the updated pointer to a callee that never polls.
        let mut w = Window::with_symbols(1, 1).unwrap();
        let symbol = w.symbol(0).unwrap();
        w.link_symbol(0, 0).unwrap();
        let identity = w.install(verify(&files["TAIL-ID"]).unwrap()).unwrap();
        w.bind(0, identity).unwrap();
        let relay = w.install(verify(object).unwrap()).unwrap();
        let old = w.conses.cons(2, 4).unwrap();
        let [count, moved, _, _] =
            unsafe { w.invoke_with_gc(relay, &[symbol, old], Some(&mut [])) }.unwrap();
        assert_eq!(count, 1);
        assert_ne!(old, moved);
        assert_eq!(w.conses.fields(moved), Some((2, 4)));
        let pc = site.unwrap();
        let reject = |at: usize, byte| {
            let mut bad = object.clone();
            bad[at] = byte;
            assert!(matches!(verify(&bad), Err(LoadError::Fixup)), "{name}");
        };
        reject(pc + 7, 6); // wrong entry offset
        let guard = if name == "TAIL-RANGED" {
            reject(pc - 1, 7); // fallback branch into jump
            reject(pc - 3, 7); // allow a stack argument
            reject(pc + 8, 0x90); // missing fallback call
            pc - 7
        } else {
            pc
        };
        assert_eq!(object[guard - 29], 0xb9);
        reject(guard - 28, 7); // outgoing count exceeds register bank
    }
}

/// A named tail call loads its cell, tears down the frame and jumps. The
/// ordinary CALL stays behind the jump for frames recovered from T2.
fn check_tail_calls(files: &HashMap<String, Vec<u8>>) {
    let jump = [0x48, 0x8d, 0x65, 0, 0x5d, 0xff, 0x60, 5];
    for tier in ["T1", "T2"] {
        for kind in ["FIXED", "RANGED", "STACK", "WIDE", "PLAIN"] {
            let name = format!("NAMED-TAIL-{kind}-{tier}");
            let object = &files[&name];
            verify(object).unwrap();
            let site = object.windows(jump.len()).position(|w| w == jump);
            if !matches!(kind, "FIXED" | "RANGED") {
                assert!(site.is_none(), "{name}");
                continue;
            }
            // Only the poll's root map keeps this argument alive.
            let mut w = Window::reserve(1).unwrap();
            let identity = w.install(verify(&files["TAIL-ID"]).unwrap()).unwrap();
            w.bind(0, identity).unwrap();
            let relay = w.install(verify(object).unwrap()).unwrap();
            let old = w.conses.cons(2, 4).unwrap();
            let [count, moved, _, _] =
                unsafe { w.invoke_with_gc(relay, &[0, old], Some(&mut [])) }.unwrap();
            assert_eq!(count, 1);
            assert_ne!(old, moved, "{name}");
            assert_eq!(w.conses.fields(moved), Some((2, 4)));

            let pc = site.unwrap();
            let reject = |at: usize, byte| {
                let mut bad = object.clone();
                assert_ne!(bad[at], byte, "{name}");
                bad[at] = byte;
                assert!(matches!(verify(&bad), Err(LoadError::Fixup)), "{name} {at}");
            };
            reject(pc + 3, 8); // wrong frame teardown
            reject(pc + 4, 0x90); // caller's frame pointer not restored
            reject(pc + 7, 6); // wrong entry offset
            reject(pc + 8, 0x90); // missing CALL behind the jump
            let load = if kind == "RANGED" {
                reject(pc - 1, 7); // fallback branch into the jump
                reject(pc - 3, 7); // allow a stack argument
                pc - 7
            } else {
                pc
            } - 7;
            let count = if object[load - 3..load] == [0x0f, 0x1f, 0] { load - 8 } else { load - 5 };
            assert_eq!(object[count], 0xb9, "{name}");
            reject(count + 1, 7); // outgoing count exceeds the registers
        }
    }
}

fn check_stack_arguments(files: &HashMap<String, Vec<u8>>) {
    for n in [7, 8, 127, 128, 255, 256] {
        let mut w = Window::reserve(1).unwrap();
        let mut install = |kind: &str| {
            let name = format!("{kind}-{n}");
            let base = w.install(verify(&files[&name]).unwrap()).unwrap();
            if kind == "WIDE" {
                w.bind(0, base).unwrap();
            }
            let opt = w
                .install_specialized(verify(&files[&format!("{name}-T2")]).unwrap(), base, &[])
                .unwrap();
            [base, opt]
        };
        let targets = install("WIDE");
        let direct = install("DIRECT");
        let packed = install("PACKED");
        for (tier, target) in targets.into_iter().enumerate() {
            w.bind(0, target).unwrap();
            for caller in direct.into_iter().chain(packed) {
                for force in [false, true] {
                    let mut args: Vec<_> = (0..n).map(|i| 2 * i).collect();
                    let cell = w.conses.cons(18, 20).unwrap();
                    args[0] = cell;
                    args[n - 1] = cell;
                    let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
                    let result = unsafe { w.invoke_values(caller, &args, roots) }.unwrap();
                    assert_eq!(w.last_deopts, if force { tier } else { 0 });
                    assert_eq!(result.len(), n);
                    assert_eq!(result[0] != cell, force);
                    assert_eq!(w.conses.fields(result[0]), Some((18, 20)));
                    args[0] = result[0];
                    args[n - 1] = result[0];
                    args.reverse();
                    assert_eq!(result, args);
                }
            }
            let short = vec![0; n - 1];
            assert_eq!(unsafe { w.invoke(target, &short) }, Err(1));
        }
    }
    let mut bad = files["WIDE-8"].clone();
    bad[42] = 1; // declared overflow disagrees with arity
    assert!(verify(&bad).is_err());
    bad[42] = 0;
    assert!(verify(&bad).is_err());
    let mut bad = files["DIRECT-7"].clone();
    // LEA RSP,[RBP-frame] in either width, not the epilogue's [RBP+0].
    let cleanup = bad
        .windows(4)
        .rposition(|v| v[..3] == [0x48, 0x8d, 0xa5] || (v[..3] == [0x48, 0x8d, 0x65] && v[3] != 0))
        .unwrap();
    bad[cleanup + 3] ^= 16;
    assert!(verify(&bad).is_err());
}

fn check_rest(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let initial = w.install(verify(&files["REST-ALL"]).unwrap()).unwrap();
    w.bind(0, initial).unwrap();
    let mut install = |name: &str| {
        let base = w.install(verify(&files[name]).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(&files[&format!("{name}-T2")]).unwrap(), base, &[])
            .unwrap();
        [base, hot]
    };
    let spread = install("SPREAD-SIX");
    let all = install("REST-ALL");
    let seven = install("REST-SEVEN");
    for id in seven {
        for n in [7, 8, 255, 256, 257, 513] {
            w.conses = egcl_runtime::heap::ConsSpace::new(n + 1);
            let cell = w.conses.cons(42, 44).unwrap();
            let values = unsafe { w.invoke_values(id, &vec![cell; n], Some(&mut [])) }.unwrap();
            let mut xs = values[1];
            if n > 7 {
                assert_ne!(values[0], cell);
            }
            for _ in 7..n {
                let (item, next) = w.conses.fields(xs).unwrap();
                assert_eq!(item, values[0]);
                xs = next;
            }
            assert_eq!(xs, w.conses.nil());
            assert_eq!(w.conses.fields(values[0]), Some((42, 44)));
        }
    }
    for target in all {
        w.bind(0, target).unwrap();
        for caller in spread {
            for n in [4, 6, 7, 256, 257, 65_536, 1_000_000] {
                if n > 257 && caller != spread[1] {
                    continue;
                }
                let force = n <= 257;
                w.conses = egcl_runtime::heap::ConsSpace::with_old_capacity(
                    2 * n,
                    if force { 2 * n } else { 0 },
                );
                let nil = w.conses.nil();
                let mut input = nil;
                for i in (4..n).rev() {
                    input = w.conses.cons(i * 2, input).unwrap();
                }
                let alias = w.conses.cons(2, 4).unwrap();
                let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
                let result = unsafe { w.invoke_values(caller, &[alias, input], roots) }.unwrap();
                let mut xs = result[0];
                let mut first = 0;
                for i in 0..n {
                    let (item, next) = w.conses.fields(xs).unwrap();
                    match i {
                        0 => {
                            first = item;
                            assert_eq!(w.conses.fields(first), Some((2, 4)));
                        }
                        3 => assert_eq!(item, first),
                        _ => assert_eq!(item, i * 2),
                    }
                    xs = next;
                }
                assert_eq!(xs, nil);
            }
        }
    }
}

fn check_apply(files: &HashMap<String, Vec<u8>>) {
    for optimized in [false, true] {
        let mut w = Window::reserve(1).unwrap();
        let six = w.install(verify(&files["SIX"]).unwrap()).unwrap();
        w.bind(0, six).unwrap();
        let mut install = |name: &str| {
            let base = w.install(verify(&files[name]).unwrap()).unwrap();
            if optimized {
                w.install_specialized(verify(&files[&format!("{name}-T2")]).unwrap(), base, &[])
                    .unwrap()
            } else {
                base
            }
        };
        let spread = install("SPREAD-VALUES");
        let fixed = install("SPREAD-SIX");
        for count in [4, 6, 36, 37, 255, 256, 257, 65_536, 1_000_000] {
            // Force every traversal poll only on small heaps. The large
            // cases exercise growth without repeatedly copying the input.
            let force = count <= 257;
            w.conses = egcl_runtime::heap::ConsSpace::with_old_capacity(
                count,
                if force { count } else { 0 },
            );
            let old = w.conses.cons(42, 44).unwrap();
            let mut xs = w.conses.nil();
            for i in (4..count).rev() {
                xs = w.conses.cons(2 * i, xs).unwrap();
            }
            let called = unsafe { w.invoke_values(fixed, &[old, xs], None) };
            if count == 6 {
                assert_eq!(called.unwrap(), [old, 2, 4, old, 8, 10]);
            } else {
                assert_eq!(called, Err(1));
            }
            let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
            let values = unsafe { w.invoke_values(spread, &[old, xs], roots) }.unwrap();
            assert_eq!(values.len(), count);
            assert_eq!(values[0], values[3]);
            assert_eq!(w.conses.fields(values[0]), Some((42, 44)));
            assert_eq!(values[0] != old, force && count > 36);
            assert_eq!(w.last_deopts, usize::from(optimized && force && count > 36));
            for (i, value) in values.iter().enumerate() {
                if i != 0 && i != 3 {
                    assert_eq!(*value, i * 2);
                }
            }
        }
    }
}

fn check_values_list(files: &HashMap<String, Vec<u8>>) {
    for force in [false, true] {
        let mut w = Window::reserve(1).unwrap();
        let base = w.install(verify(&files["VALUES-LIST"]).unwrap()).unwrap();
        let caller = w
            .install_specialized(verify(&files["VALUES-LIST-T2"]).unwrap(), base, &[])
            .unwrap();
        let original = w.conses.cons(14, 16).unwrap();
        let mut list = w.conses.nil();
        for i in (0..130).rev() {
            let item = if i == 5 || i == 129 { original } else { 2 * i };
            list = w.conses.cons(item, list).unwrap();
        }
        let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
        let values = unsafe { w.invoke_values(caller, &[list], roots) }.unwrap();
        assert_eq!(w.last_deopts, usize::from(force));
        assert_eq!(values.len(), 130);
        assert_eq!(values[5] != original, force);
        assert_eq!(w.conses.fields(values[5]), Some((14, 16)));
        for (i, value) in values.iter().enumerate() {
            assert_eq!(*value, if i == 5 || i == 129 { values[5] } else { 2 * i });
        }

        // Fail on a zero dotted tail exactly at the helper boundary.
        let mut dotted = 0;
        for _ in 0..32 {
            dotted = w.conses.cons(2, dotted).unwrap();
        }
        assert_eq!(unsafe { w.invoke(caller, &[dotted]) }, Err(2));

        // A cycle spanning chunks must be detected even when its anchor moves.
        let last = w.conses.cons(4, w.conses.nil()).unwrap();
        let mut cycle = last;
        for _ in 0..40 {
            cycle = w.conses.cons(2, cycle).unwrap();
        }
        assert!(w.conses.store(last, true, cycle));
        assert_eq!(
            unsafe { w.invoke_with_gc(caller, &[cycle], Some(&mut [])) },
            Err(2)
        );
        let nil = w.conses.nil();
        assert!(
            unsafe { w.invoke_values(caller, &[nil], None) }
                .unwrap()
                .is_empty()
        );
    }
}

fn check_result_list(files: &HashMap<String, Vec<u8>>) {
    // Deopt either at the loop poll or on the first allocation after
    // removing an item but before adding it to the partial list.
    for (force, full) in [(false, false), (true, false), (true, true)] {
        let mut w = Window::reserve(1).unwrap();
        if full {
            w.conses = egcl_runtime::heap::ConsSpace::with_old_capacity(2, 160);
            w.conses.cons(0, 0).unwrap();
        }
        let callee = w.install(verify(&files["LONG"]).unwrap()).unwrap();
        w.bind(0, callee).unwrap();
        let base = w.install(verify(&files["DRAIN"]).unwrap()).unwrap();
        let caller = w
            .install_specialized(verify(&files["DRAIN-T2"]).unwrap(), base, &[])
            .unwrap();
        let old = w.conses.cons(4, 6).unwrap();
        let roots: Option<&mut [usize]> = if force { Some(&mut []) } else { None };
        let [count, mut list, _, _] = unsafe { w.invoke_with_gc(caller, &[old], roots) }.unwrap();
        assert_eq!(count, 1);
        assert_eq!(w.last_deopts, usize::from(force));
        let item = w.conses.fields(list).unwrap().0;
        assert_eq!(item != old, force);
        assert_eq!(w.conses.fields(item), Some((4, 6)));
        for _ in 0..130 {
            let (head, tail) = w.conses.fields(list).unwrap();
            assert_eq!(head, item);
            list = tail;
        }
        assert_eq!(list, w.conses.nil());
    }
}

fn check_register_arguments(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let callee = w.install(verify(&files["SIX"]).unwrap()).unwrap();
    w.bind(0, callee).unwrap();
    let base = w.install(verify(&files["SWAP-SIX"]).unwrap()).unwrap();
    let caller = w
        .install_specialized(verify(&files["SWAP-SIX-T2"]).unwrap(), base, &[])
        .unwrap();
    let cell = w.conses.cons(4, 6).unwrap();
    // Trusted T2 caller with a T1 callee. The fourth argument moves at its poll.
    let args = [2, 4, cell, 8, 10, 12];
    let results = unsafe { w.invoke_values(caller, &args, Some(&mut [])) }.unwrap();
    assert_eq!(results, [4, 2, 8, results[3], 12, 10]);
    assert_ne!(results[3], cell);
    assert_eq!(w.conses.fields(results[3]), Some((4, 6)));
    assert_eq!(w.last_deopts, 0);

    let base = w.install(verify(&files["COMBINE-SIX"]).unwrap()).unwrap();
    let caller = w
        .install_specialized(verify(&files["COMBINE-SIX-T2"]).unwrap(), base, &[])
        .unwrap();
    // Pass the fourth value of a suspended packet across the same poll.
    let args = [2, 4, 6, results[3], 10, 12];
    let returned = unsafe { w.invoke_values(caller, &args, Some(&mut [])) }.unwrap();
    assert_eq!(returned, [2, 4, 6, returned[3], 10, 12]);
    assert_ne!(returned[3], args[3]);
    assert_eq!(w.conses.fields(returned[3]), Some((4, 6)));
    assert_eq!(w.last_deopts, 0);

    let base = w.install(verify(&files["LIVE-PAIR"]).unwrap()).unwrap();
    let caller = w
        .install_specialized(verify(&files["LIVE-PAIR-T2"]).unwrap(), base, &[])
        .unwrap();
    let [count, pair, head, tail] =
        unsafe { w.invoke_with_gc(caller, &[12, 14], Some(&mut [])) }.unwrap();
    assert_eq!([count, head, tail], [3, 12, 14]);
    assert_eq!(w.conses.fields(pair), Some((12, 14)));
    assert_eq!(w.last_deopts, 0);
}

fn check_split_gc(files: &HashMap<String, Vec<u8>>) {
    for force_miss in [false, true] {
        let mut w = Window::reserve(1).unwrap();
        w.conses = egcl_runtime::heap::ConsSpace::new(4);
        let effect = w.install(verify(&files["ALLOCATE-ONCE"]).unwrap()).unwrap();
        w.bind(0, effect).unwrap();
        let base = w.install(verify(&files["AFTER-GC"]).unwrap()).unwrap();
        let split = w
            .install_specialized(verify(&files["AFTER-GC-SPLIT"]).unwrap(), base, &[])
            .unwrap();
        let value = if force_miss {
            w.numbers.rational(3, 2).unwrap()
        } else {
            40
        };
        let root = w.conses.cons(value, 0).unwrap();
        // The live list must be spilled across the call. No other root
        // retains it. The helper polls and then consumes exactly one cell.
        let result = unsafe { w.invoke_with_gc(split, &[root], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, usize::from(force_miss));
        assert_eq!(w.conses.fields(root), None);
        // The caller returns either a tagged fixnum or a pinned ratio.
        assert_eq!(
            unsafe { egcl_runtime::data::rational_parts(result[1]) },
            Some(if force_miss { (5, 2) } else { (21, 1) })
        );
        // A repeated effect would leave only one free cell.
        assert!(w.conses.cons(0, 0).is_some());
        assert!(w.conses.cons(0, 0).is_some());
        assert!(w.conses.cons(0, 0).is_none());
    }
}

fn check_values(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(3).unwrap();
    let install = |w: &mut Window, name: &str| w.install(verify(&files[name]).unwrap()).unwrap();
    for (slot, name) in ["PRODUCE", "GC-CLEANUP", "INNER"].into_iter().enumerate() {
        let body = install(&mut w, name);
        w.bind(slot as u32, body).unwrap();
    }
    // A resume at the ordinary single-value PC would skip part of
    // publication, leaving the packet empty and the tail untraced.
    let mut broken = files["OUTER"].clone();
    let word = |i: usize| u32::from_le_bytes(broken[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
    let calls = 15 + 3 * word(12);
    let after = (calls + word(13) + 5) * 4;
    let early = (word(calls) + 13) as u32;
    broken[after..after + 4].copy_from_slice(&early.to_le_bytes());
    assert!(matches!(verify(&broken), Err(LoadError::Resume)));
    let outer = install(&mut w, "OUTER");
    let discard = install(&mut w, "DISCARD");
    let failed = install(&mut w, "FAIL-AFTER-SAVE");
    let long = install(&mut w, "LONG");
    let mutate = install(&mut w, "MUTATE");
    let none = install(&mut w, "NONE");
    let nil = w.conses.nil();
    // All live references are in the native frames or suspended packets.
    unsafe {
        assert_eq!(w.invoke_values(long, &[42], None).unwrap(), vec![42; 130]);
        assert_eq!(w.invoke(none, &[]).unwrap()[..2], [0, nil]);
        assert_eq!(w.invoke_values(mutate, &[4], None).unwrap(), [4, 18, 18]);
        assert_eq!(w.invoke_values(failed, &[], Some(&mut [])), Err(1));
        assert_eq!(w.invoke_values(discard, &[], Some(&mut [])).unwrap(), [2]);
        assert_eq!(w.conses.nursery_bytes(), 0);
        let result = w.invoke_values(outer, &[], Some(&mut [])).unwrap();
        assert_eq!(result.len(), 5);
        assert_eq!([result[0], result[2], result[4]], [2, 6, 10]);
        assert_eq!(w.conses.fields(result[1]), Some((4, nil)));
        assert_eq!(w.conses.fields(result[3]), Some((8, nil)));
        let pass = install(&mut w, "PASS");
        let meta = w.metadata(pass).unwrap();
        assert_eq!(meta.returns.len(), 1);
        assert!(meta.resumes.iter().all(|s| s.phase != Phase::AfterCall));
        let mut broken = files["PASS"].clone();
        let start = broken.len() - w.text(pass).unwrap().len();
        broken[start + meta.returns[0] as usize + 6] = 0xf9; // STC instead of CLC
        assert!(matches!(verify(&broken), Err(LoadError::Resume)));
        assert_eq!(w.invoke_values(pass, &[nil], None).unwrap(), [14, 16]);
        let values = w.invoke_values(pass, &[0], None).unwrap();
        assert_eq!(values.len(), 5);
        assert_eq!(w.conses.fields(values[3]), Some((8, nil)));
        let list = install(&mut w, "ORDER-LIST");
        let cons = install(&mut w, "ORDER-CONS");
        let pair = w.invoke(cons, &[4]).unwrap()[1];
        assert_eq!(w.conses.fields(pair), Some((4, nil)));
        let head = w.invoke(list, &[4]).unwrap()[1];
        let (car, cdr) = w.conses.fields(head).unwrap();
        assert_eq!(car, 4);
        assert_eq!(w.conses.fields(cdr), Some((18, nil)));
        // A redefinition may change the number of returned values.
        let cleanup = install(&mut w, "GC-CLEANUP");
        w.bind(0, cleanup).unwrap();
        assert_eq!(
            w.invoke_values(pass, &[0], Some(&mut [])).unwrap(),
            [198; 6]
        );
        w.bind(0, none).unwrap();
        assert!(w.invoke_values(pass, &[0], None).unwrap().is_empty());
        assert!(
            w.invoke_values(outer, &[], Some(&mut []))
                .unwrap()
                .is_empty()
        );
    }
}

fn check_declared(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["BOUNDED"]).unwrap()).unwrap();
    let padded = w
        .install(verify(&files["BOUNDED-PADDED"]).unwrap())
        .unwrap();
    // The legacy entry guard jumps into T1 without adjusting SP.
    assert_eq!(
        w.install_specialized(verify(&files["BOUNDED-SPEC"]).unwrap(), padded, &[]),
        Err(LoadError::Resume)
    );
    let id = w
        .install_specialized(verify(&files["BOUNDED-SPEC"]).unwrap(), base, &[])
        .unwrap();
    let v = w.conses.vector(5, 0).unwrap();
    for i in 0..5 {
        assert!(w.conses.store_element(v, i, 2 * i + 10));
    }
    // These calls run without collection. Pass values outside the
    // declared domain to test both cold edges against the checked baseline.
    unsafe {
        for x in -3isize..=3 {
            let args = [(2 * x) as usize, v];
            let expected = w.invoke_values(base, &args, None);
            assert_eq!(w.invoke_values(id, &args, None), expected);
            assert_eq!(w.last_deopts, usize::from(x.abs() > 2));
        }
        let short = w.conses.vector(3, 0).unwrap();
        assert_eq!(w.invoke(id, &[0, short]).unwrap()[1], 0);
        assert_eq!(w.last_deopts, 1);
    }
}

fn check_control(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(4).unwrap();
    let install = |w: &mut Window, name: &str| w.install(verify(&files[name]).unwrap()).unwrap();
    for (slot, name) in ["GC-CLEANUP", "ESCAPE", "PROTECT", "REPLACE-EXIT"]
        .into_iter()
        .enumerate()
    {
        let body = install(&mut w, name);
        w.bind(slot as u32, body).unwrap();
    }
    let nil = w.conses.nil();
    // The fixtures call only the bound functions above and every cleanup
    // poll has a complete native frame map. No external roots are required.
    for name in ["RECEIVE", "ABANDON-RESULT"] {
        let id = install(&mut w, name);
        let words = unsafe { w.invoke_values(id, &[42], Some(&mut [])) }.unwrap();
        assert_eq!(words.len(), 5);
        assert_eq!([words[0], words[2], words[4]], [2, 6, 10]);
        assert_eq!(w.conses.fields(words[1]), Some((4, nil)));
        assert_eq!(w.conses.fields(words[3]), Some((8, nil)));
    }
    for (name, expected) in [
        ("REPLACEMENT-EXIT", vec![18, 16, 14, 12]),
        ("LOCAL-RESULT", vec![22, 44, 66, 88]),
        ("SELECT-INNER", vec![22]),
        ("TAG-ORDER", vec![22]),
        ("EMPTY-EXIT", vec![]),
        ("CLEANUP-ORDER", vec![22]),
    ] {
        let id = install(&mut w, name);
        assert_eq!(
            unsafe { w.invoke_values(id, &[42], Some(&mut [])) }.unwrap(),
            expected,
            "{name}"
        );
    }
    let cmp = install(&mut w, "COMPARE-TAGS");
    let a = w.numbers.rational(1, 2).unwrap();
    let b = w.numbers.rational(2, 4).unwrap();
    assert_ne!(a, b);
    assert_eq!(unsafe { w.invoke_values(cmp, &[a, b], None) }, Ok(vec![74]));
    assert_eq!(unsafe { w.invoke_values(cmp, &[2, 4], None) }, Err(5));
    let relocate = install(&mut w, "RELOCATE-TAG");
    let tag = w.conses.cons(42, nil).unwrap();
    let result = unsafe { w.invoke_values(relocate, &[tag], Some(&mut [])) }.unwrap();
    assert_ne!(result[0], tag);
    assert_eq!(w.conses.fields(result[0]), Some((42, nil)));
    assert_eq!(result[1], 16);
}

fn check_lexical_transfers(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(6).unwrap();
    let install = |w: &mut Window, n: &str| w.install(verify(&files[n]).unwrap()).unwrap();
    let clean = install(&mut w, "GC-CLEANUP");
    let leave = install(&mut w, "LEAVE-BLOCK");
    let go = install(&mut w, "LEAVE-TAGS");
    w.bind(0, clean).unwrap();
    w.bind(4, leave).unwrap();
    w.bind(5, go).unwrap();
    // Trusted bound helpers use the generated hidden target convention.
    for (name, expected) in [
        ("SHADOW-BLOCK", vec![24]),
        ("GO-ORDER", vec![14]),
        ("REPLACE-GO", vec![110]),
        ("REMOTE-BLOCK", vec![14; 4]),
        ("REMOTE-GO", vec![36]),
    ] {
        let id = install(&mut w, name);
        assert_eq!(
            unsafe { w.invoke_values(id, &[], Some(&mut [])) }.unwrap(),
            expected,
            "{name}"
        );
    }
    let block = install(&mut w, "BLOCK-EXIT");
    let result = unsafe { w.invoke_values(block, &[], Some(&mut [])) }.unwrap();
    assert_eq!(&result[..3], &[20, 40, 60]);
    assert_eq!(w.conses.fields(result[3]), Some((80, w.conses.nil())));
    let token = install(&mut w, "TOKEN");
    let stale = unsafe { w.invoke(token, &[]) }.unwrap()[1];
    assert_eq!(unsafe { w.invoke(leave, &[stale]) }, Err(5));
    assert_eq!(unsafe { w.invoke(go, &[stale]) }, Err(5));
}

fn check_loop_codegen(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(1).unwrap();
    let install = |w: &mut Window, name: &str| {
        let base = w.install(verify(&files[name]).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(&files[&format!("{name}-HOT")]).unwrap(), base, &[])
            .unwrap();
        (base, hot)
    };
    let hi = isize::MAX as usize - 1;
    let lo = isize::MIN as usize;
    let neg = (-2isize) as usize;
    // Separately allocated bignums compare by value.
    let value = |out: Vec<usize>| -> Vec<_> {
        out.into_iter()
            .map(|v| unsafe { egcl_runtime::data::exact(v) }.ok_or(v))
            .collect()
    };
    // Tagged fixnums. Every first case overflows into a bignum after a
    // deopt, the second is in range.
    for (name, miss, hit) in [
        ("PLUS-TWO", vec![hi, 2], vec![hi, neg]),
        ("MINUS-TWO", vec![lo, 2], vec![lo, neg]),
        ("PLUS-NEG", vec![lo], vec![hi]),
        ("MINUS-NEG", vec![hi], vec![lo]),
        ("DOUBLE-IT", vec![hi], vec![4]),
    ] {
        let (base, hot) = install(&mut w, name);
        for (args, exits) in [(miss, 1), (hit, 0)] {
            let expected = value(unsafe { w.invoke_values(base, &args, None) }.unwrap());
            assert_eq!(
                value(unsafe { w.invoke_values(hot, &args, None) }.unwrap()),
                expected,
                "{name}"
            );
            assert_eq!(w.last_deopts, exits, "{name}");
        }
    }
    let (_, saved) = install(&mut w, "SAVED-LHS");
    assert_eq!(unsafe { w.invoke_values(saved, &[20], None) }, Ok(vec![32]));
    let (_, nested) = install(&mut w, "NESTED");
    for n in [0usize, 1, 2, 15] {
        let answer = vec![n * n * n.saturating_sub(1)];
        assert_eq!(
            unsafe { w.invoke_values(nested, &[n * 2], None) }.unwrap(),
            answer
        );
        assert_eq!(w.last_deopts, 0);
        assert_eq!(
            unsafe { w.invoke_values(nested, &[n * 2], Some(&mut [])) }.unwrap(),
            answer
        );
        assert_eq!(w.last_deopts, 1);
    }
}

fn check_unroll(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::data::rational_parts;
    let mut w = Window::reserve(1).unwrap();
    let base = w
        .install(verify(&files["BENCH-ARITHMETIC-BASE"]).unwrap())
        .unwrap();
    let mut v = w.conses.vector(8192, 0).unwrap();
    for i in 0..32 {
        assert!(w.conses.store_element(v, i, 2));
    }
    let half = w.numbers.rational(1, 2).unwrap();
    for copies in [1, 2, 4, 8] {
        let name = format!("UNROLL-{copies}");
        let id = w
            .install_specialized(verify(&files[&name]).unwrap(), base, &[])
            .unwrap();
        // All tests use the same baseline for
        // recovery. Exercise every exit and every duplicated guard.
        unsafe {
            for n in 0..=2 * copies + 1 {
                assert_eq!(w.invoke(id, &[2 * n, v, 10]).unwrap()[1], 2 * n + 10);
                assert_eq!(w.last_deopts, 0);
            }
            for lane in 0..copies {
                let index = copies + lane;
                assert!(w.conses.store_element(v, index, half));
                let result = w.invoke(id, &[34, v, 0]).unwrap()[1];
                assert_eq!(rational_parts(result), Some((33, 2)));
                assert_eq!(w.last_deopts, 1);
                assert!(w.conses.store_element(v, index, 2));
                let seed = isize::MAX as usize - 1 - 2 * index;
                assert!(w.invoke(id, &[34, v, seed]).is_ok());
                assert_eq!(w.last_deopts, 1);
            }
            let answer = w
                .invoke_with_gc(id, &[34, v, 0], Some(std::slice::from_mut(&mut v)))
                .unwrap();
            assert_eq!(answer[1], 34);
            assert_eq!(w.last_deopts, 1);
        }
    }
}

fn check_bindings(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::with_symbols(7, 2).unwrap();
    let mut ids = HashMap::new();
    for (slot, name) in [
        "GC-CLEANUP",
        "READ-CURRENT",
        "SET-CURRENT",
        "INSTALL-PAIR",
        "NOTE-CURRENT",
        "LEAVE-BOUND",
        "OBSERVE-UNWIND",
        "NORMAL-SHADOW",
        "PARALLEL-BIND",
        "SEQUENTIAL-BIND",
        "NESTED-ROOTS",
        "ESCAPE-UNMATCHED",
        "LEXICAL-UNWIND",
    ]
    .into_iter()
    .enumerate()
    {
        let id = w.install(verify(&files[name]).unwrap()).unwrap();
        if slot < 6 {
            w.bind(slot as u32, id).unwrap();
        }
        ids.insert(name, id);
    }
    let nil = w.conses.nil();
    // This closed fixture graph uses two session-local special indexes.
    // CLEAN collects on every invocation. The test retains no unrooted
    // external references across calls.
    let call = |w: &mut Window, name: &str, args: &[usize]| unsafe {
        w.invoke_values(ids[name], args, Some(&mut []))
    };
    assert_eq!(call(&mut w, "READ-CURRENT", &[]), Err(7));
    assert_eq!(call(&mut w, "SET-CURRENT", &[34]), Ok(vec![34]));
    w.bind(6, ids["LEAVE-BOUND"]).unwrap();
    let relay = w.install(verify(&files["BOUND-RELAY"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["BOUND-RELAY-T2"]).unwrap(), relay, &[])
        .unwrap();
    for target in [ids["LEAVE-BOUND"], relay, hot] {
        w.bind(5, target).unwrap();
        let result = call(&mut w, "OBSERVE-UNWIND", &[6, nil]).unwrap();
        assert_eq!(result[0], 6);
        let (outer, rest) = w.conses.fields(result[1]).unwrap();
        assert_eq!(outer, 6);
        assert_eq!(w.conses.fields(rest), Some((8, nil)));
    }
    let mut log = call(&mut w, "LEXICAL-UNWIND", &[6, nil]).unwrap()[0];
    for expected in [6, 14, 6, 12] {
        let (event, rest) = w.conses.fields(log).unwrap();
        assert_eq!(event, expected);
        log = rest;
    }
    assert_eq!(log, nil);
    assert_eq!(call(&mut w, "NORMAL-SHADOW", &[]), Ok(vec![20, 20]));
    assert_eq!(call(&mut w, "PARALLEL-BIND", &[]), Ok(vec![44, 34]));
    assert_eq!(call(&mut w, "SEQUENTIAL-BIND", &[]), Ok(vec![44, 44]));
    call(&mut w, "INSTALL-PAIR", &[110]).unwrap();
    // The only roots for these three objects during collection are
    // the global cell, a saved binding record and the active radix leaf.
    let values = call(&mut w, "NESTED-ROOTS", &[]).unwrap();
    assert_eq!(w.conses.fields(values[0]), Some((66, nil)));
    assert_eq!(w.conses.fields(values[1]), Some((88, nil)));
    assert_eq!(call(&mut w, "ESCAPE-UNMATCHED", &[246]), Err(5));
    let global = call(&mut w, "READ-CURRENT", &[]).unwrap()[0];
    assert_eq!(w.conses.fields(global), Some((110, nil)));
}

fn check_recovery(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::code::recovery::Transition;
    let mut damaged = files["loop"].clone();
    let jump = damaged
        .windows(4)
        .position(|b| b == [0xff, 0xe0, 0x48, 0x8b])
        .unwrap();
    damaged[jump + 1] = 0xe1;
    assert!(matches!(verify(&damaged), Err(LoadError::Resume)));
    for change in [-1isize, 0, 20000, 39999] {
        for switch in [false, true] {
            let mut w = Window::with_symbols(1, 1).unwrap();
            w.conses = egcl_runtime::heap::ConsSpace::new(125000);
            let step = w.install(verify(&files["step"]).unwrap()).unwrap();
            w.bind(0, step).unwrap();
            let [base, alt, stale] = ["loop", "alternate", "stale"]
                .map(|key| w.install(verify(&files[key]).unwrap()).unwrap());
            let half = w.numbers.rational(1, 2).unwrap();
            let args = [80000, (change * 2) as usize, half];
            let header = Transition {
                to: alt,
                operation: 10,
                phase: Phase::Before,
                visit: 10001,
            };
            let post = Transition {
                to: base,
                operation: 20,
                phase: Phase::AfterCall,
                visit: 10001,
            };
            let values = unsafe {
                if switch {
                    for bad in [
                        Transition { to: stale, ..post },
                        Transition { visit: 0, ..post },
                        Transition {
                            operation: 21,
                            ..post
                        },
                        Transition {
                            phase: Phase::Before,
                            ..post
                        },
                    ] {
                        assert!(matches!(
                            w.invoke_transitions(base, &args, &mut [], &[header, bad]),
                            Err(LoadError::Resume)
                        ));
                    }
                    let run = w
                        .invoke_transitions(base, &args, &mut [], &[header, post])
                        .unwrap();
                    assert_eq!(run.events.len(), 2);
                    for (event, (from, key, depth)) in
                        run.events.iter().zip([(base, header, 0), (alt, post, 1)])
                    {
                        assert_eq!(
                            (event.from, event.step, event.packet_depth),
                            (from, key, depth)
                        );
                        assert!(event.moved > 0);
                        assert_eq!(event.packet_moves, depth);
                    }
                    run.result.unwrap()
                } else {
                    w.invoke_values(base, &args, None).unwrap()
                }
            };
            assert_eq!(
                &values[2..],
                &[
                    79998,
                    22,
                    24,
                    w.conses.nil(),
                    if switch { 20002 } else { 0 }
                ]
            );
            if change < 0 {
                assert_eq!(values[0], 80000);
            } else {
                assert_eq!(
                    unsafe { egcl_runtime::data::rational_parts(values[0]) },
                    Some((79999, 2))
                );
            }
            let mut log = values[1];
            for i in (0..40000).rev() {
                let (index, tail) = w.conses.fields(log).unwrap();
                assert_eq!(index, 2 * i);
                log = tail;
            }
            assert_eq!(log, w.conses.nil());
        }
    }
}

fn check_layout_guard(bytes: &[u8]) {
    use egcl_runtime::{abi::*, verify::header};
    #[repr(C, align(16))]
    struct Leaf([usize; 4]);
    let mut window = Window::reserve(1).unwrap();
    let body = window.install(verify(bytes).unwrap()).unwrap();
    for layout in [LATIN1_STRING_LAYOUT, BMP_STRING_LAYOUT, STRING_LAYOUT] {
        for id in [layout, layout + 256] {
            // A future layout can have the same low byte and different meaning.
            let leaf = Leaf([header(id, 3).unwrap() as usize, 2, 65, 0]);
            let value = std::ptr::from_ref(&leaf).expose_provenance() | HEAP_TAG as usize;
            // The aligned header and payload outlive this noncollecting read.
            let result = unsafe { window.invoke(body, &[value]) };
            if id == layout {
                assert_eq!(result.unwrap()[1], (65 << 4) | CHARACTER_TAG as usize);
            } else {
                assert_eq!(result, Err(2));
            }
        }
    }
}

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
#[test]
fn native_satb() {
    // Isolate collector selection from the rest of the parallel test suite.
    if std::env::var("EGCL_GC").as_deref() != Ok("grove-verify") {
        assert!(
            Command::new(std::env::current_exe().unwrap())
                .args(["--exact", "native_satb"])
                .env("EGCL_GC", "grove-verify")
                .status()
                .unwrap()
                .success()
        );
        return;
    }
    let files = fixtures();
    for name in [
        "OCTET-STORE",
        "VECTOR-WRITE",
        "VECTOR-FIXNUM",
        "STORE-REF",
        "STORE-SLOT",
    ] {
        let vector = matches!(name, "OCTET-STORE" | "VECTOR-WRITE" | "VECTOR-FIXNUM");
        let mut w = Window::reserve(1).unwrap();
        let base = w.install(verify(&files[name]).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(&files[&format!("{name}-T2")]).unwrap(), base, &[])
            .unwrap();
        for id in [base, hot] {
            // Promote the large owner first. Its final field or outgoing
            // structure lies beyond the first snapshot slice.
            let last = 600_000;
            let child = w.conses.vector(1, 84).unwrap();
            let field = if vector {
                child
            } else {
                w.conses.instance(FIRST_INSTANCE_LAYOUT, &[child]).unwrap()
            };
            let mut roots = [w.conses.vector(last + 1, 0).unwrap()];
            assert!(w.conses.store_element(roots[0], last, field));
            for _ in 0..2 {
                w.conses.collect(&mut roots, false).unwrap();
            }
            let target = w.conses.element(roots[0], last).unwrap();
            let (old, args) = if vector {
                (target, vec![roots[0], last * 2, 0])
            } else {
                (w.conses.slot(target, 0).unwrap(), vec![target, 0])
            };
            assert_eq!(unsafe { w.invoke(id, &args) }.unwrap()[1], 0);
            assert_eq!(w.last_deopts, 0, "{name}");
            if vector {
                assert_eq!(w.conses.element(roots[0], last), Some(0));
            } else {
                assert_eq!(w.conses.slot(target, 0), Some(0));
            }
            for _ in 0..3 {
                w.conses.collect(&mut roots, false).unwrap();
            }
            assert_eq!(
                w.conses.element(old, 0),
                Some(84),
                "{name} lost displaced edge"
            );
            w.conses.collect(&mut roots, true).unwrap();
            assert_eq!(w.conses.element(old, 0), None);
        }
    }
}

fn check_vector_cards(files: &HashMap<String, Vec<u8>>, name: &str) {
    use egcl_runtime::abi::{EXEC_SLOT_CARDS, EXEC_STORE_SLOT};
    use iced_x86::{Decoder, DecoderOptions, Register};

    let mut w = Window::reserve(1).unwrap();
    // The general AREF writer also handles simple vectors.
    let base = w.install(verify(&files[name]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files[&format!("{name}-T2")]).unwrap(), base, &[])
        .unwrap();
    for target in [base, hot] {
        let offsets = Decoder::new(64, w.text(target).unwrap(), DecoderOptions::NONE)
            .into_iter()
            .filter(|i| i.memory_base() == Register::R15)
            .map(|i| i.memory_displacement64())
            .collect::<Vec<_>>();
        assert!(offsets.contains(&u64::from(EXEC_SLOT_CARDS)));
        assert!(!offsets.contains(&u64::from(EXEC_STORE_SLOT)));
        let mut roots = [w.conses.vector(512, 0).unwrap()];
        for _ in 0..2 {
            w.conses.collect(&mut roots, false).unwrap();
        }
        let child = w.conses.vector(1, 84).unwrap();
        for i in [0, 61, 62, 399] {
            let result = unsafe { w.invoke(target, &[roots[0], i * 2, child]) }.unwrap();
            assert_eq!(result[1], child);
            assert_eq!(w.last_deopts, 0);
        }
        // An immediate overwrite leaves the marks for its neighbors intact.
        unsafe { w.invoke(target, &[roots[0], 2, 42]) }.unwrap();
        for _ in 0..2 {
            w.conses.collect(&mut roots, false).unwrap();
            let moved = w.conses.element(roots[0], 0).unwrap();
            assert_eq!(w.conses.element(moved, 0), Some(84));
            for i in [61, 62, 399] {
                assert_eq!(w.conses.element(roots[0], i), Some(moved));
            }
        }
    }
    if name == "VECTOR-WRAPPED" {
        // The actual index is valid but the entry guard cannot cover
        // every masked index. Resume before the first mutation.
        let short = w.conses.vector(511, 0).unwrap();
        let result = unsafe { w.invoke(hot, &[short, 1020, 42]) }.unwrap();
        assert_eq!(result[1], 42);
        assert_eq!(w.last_deopts, 1);
        assert_eq!(w.conses.element(short, 510), Some(42));
    }
}

fn check_native_cards(files: &HashMap<String, Vec<u8>>) {
    check_vector_cards(files, "OCTET-STORE");
    check_vector_cards(files, "VECTOR-WRITE");
    check_vector_cards(files, "VECTOR-WRAPPED");
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["STORE-REF"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["STORE-REF-T2"]).unwrap(), base, &[])
        .unwrap();
    for target in [base, hot] {
        let mut roots = [w.conses.instance(FIRST_INSTANCE_LAYOUT, &[0]).unwrap()];
        for _ in 0..2 {
            w.conses.collect(&mut roots, false).unwrap();
        }
        let child = w.conses.vector(1, 42).unwrap();
        assert_eq!(
            unsafe { w.invoke(target, &[roots[0], child]) }.unwrap()[1],
            child
        );
        assert_eq!(w.last_deopts, 0);
        w.conses.collect(&mut roots, false).unwrap();
        let moved = w.conses.slot(roots[0], 0).unwrap();
        assert_ne!(moved, child);
        assert_eq!(w.conses.element(moved, 0), Some(42));
    }
}

fn check_structure_guard(files: &HashMap<String, Vec<u8>>) {
    for i in 0..3 {
        let mut w = Window::reserve(1).unwrap();
        let target = w
            .install(verify(&files[&format!("LAYOUT-BRANCH-{i}")]).unwrap())
            .unwrap();
        let nil = w.conses.nil();
        let hit = w.conses.instance(FIRST_INSTANCE_LAYOUT, &[2, 44]).unwrap();
        let other = w.conses.instance(FIRST_INSTANCE_LAYOUT + 1, &[2]).unwrap();
        for (value, expected) in [(hit, 44), (other, nil), (nil, nil), (42, nil)] {
            assert_eq!(unsafe { w.invoke(target, &[value]) }.unwrap()[1], expected);
        }
    }
    for i in 0..3 {
        let mut w = Window::reserve(1).unwrap();
        let target = w
            .install(verify(&files[&format!("LAYOUT-TEST-{i}")]).unwrap())
            .unwrap();
        let nil = w.conses.nil();
        let mut cases = vec![(nil, nil), (42, nil)];
        for offset in 0..3 {
            let obj = w
                .conses
                .instance(FIRST_INSTANCE_LAYOUT + offset, &[0])
                .unwrap();
            cases.push((obj, if offset < 2 { 66 } else { nil }));
        }
        for (obj, expected) in cases {
            assert_eq!(
                unsafe { w.invoke(target, &[obj, 66, 88]) }.unwrap(),
                [3, expected, obj, 88]
            );
        }
    }
    let mut w = Window::reserve(1).unwrap();
    let reader = w.install(verify(&files["LAYOUT-READ"]).unwrap()).unwrap();
    let object = w.conses.instance(FIRST_INSTANCE_LAYOUT, &[2, 44]).unwrap();
    let wrong = w.conses.instance(FIRST_INSTANCE_LAYOUT + 1, &[0]).unwrap();
    assert_eq!(
        unsafe { w.invoke(reader, &[object, 88]) }.unwrap(),
        [3, 44, object, 88]
    );
    for bad in [42, w.conses.nil(), wrong] {
        assert_eq!(unsafe { w.invoke(reader, &[bad, 88]) }, Err(2));
    }
    let mut w = Window::reserve(1).unwrap();
    let base = w.install(verify(&files["STORE-SLOT"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["STORE-SLOT-T2"]).unwrap(), base, &[])
        .unwrap();
    for target in [base, hot] {
        let obj = w.conses.instance(FIRST_INSTANCE_LAYOUT, &[2]).unwrap();
        for bad in [12, usize::MAX - 1, w.conses.nil()] {
            assert_eq!(unsafe { w.invoke(target, &[obj, bad]) }, Err(2));
            assert_eq!(w.last_deopts, usize::from(target == hot));
            assert_eq!(w.conses.slot(obj, 0), Some(2));
        }
        assert_eq!(unsafe { w.invoke(target, &[obj, 0]) }.unwrap()[1], 0);
        assert_eq!(w.conses.slot(obj, 0), Some(0));
    }
}

fn check_literal_roots(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::abi::{CHARACTER_TAG, EDGE_NIL, EDGE_NODE, EDGE_STRING, EDGE_SYMBOL};
    let node = u64::from(EDGE_NODE);
    let nil = u64::from(EDGE_NIL);
    let link = |n, graph: &[u64]| {
        Window::link_with_graph(vec![verify(&files["LITERAL"]).unwrap()], 0, &[], n, graph)
    };
    assert!(matches!(link(0, &[]), Err(LoadError::Bounds)));
    assert!(matches!(link(2, &[0, nil, nil]), Err(LoadError::Bounds)));
    for truncated in [&[0, nil][..], &[3, nil], &[u64::MAX], &[2, node + 16]] {
        assert!(matches!(
            link(1, truncated),
            Err(LoadError::Bounds | LoadError::Format)
        ));
    }
    for bad in [
        node + 16,
        EDGE_STRING.into(),
        EDGE_SYMBOL.into(),
        0xd8000 + u64::from(CHARACTER_TAG),
        u64::MAX,
    ] {
        assert!(matches!(
            link(1, &[0, nil, bad]),
            Err(LoadError::Bounds | LoadError::Format)
        ));
    }
    // Only the outer cell owns a root slot. The shared interior cell has
    // a backedge. Drop all native frame roots between invocations.
    // Repeat with cons and vector roots, including a two-element vector.
    for descriptor in [0, 3] {
        let mut w = link(1, &[descriptor, node + 16, node + 16, 0, 42, node]).unwrap();
        let hot = w
            .install_specialized(verify(&files["LITERAL-T2"]).unwrap(), 0, &[])
            .unwrap();
        let mut previous = unsafe { w.invoke(hot, &[]) }.unwrap()[1];
        for (target, moving) in [(hot, true), (0, true), (hot, false)] {
            let [n, before, after, _] =
                unsafe { w.invoke_with_gc(target, &[], Some(&mut [])) }.unwrap();
            assert_eq!(n, 2);
            assert_eq!(before, after);
            assert_eq!(after != previous, moving);
            let (a, b) = if descriptor == 0 {
                w.conses.fields(after).unwrap()
            } else {
                (
                    w.conses.element(after, 0).unwrap(),
                    w.conses.element(after, 1).unwrap(),
                )
            };
            assert_eq!(a, b);
            assert_eq!(w.conses.fields(a), Some((42, after)));
            previous = after;
        }
    }
}

fn check_octet_guard(files: &HashMap<String, Vec<u8>>) {
    let mut w = Window::reserve(3).unwrap();
    let make = w.install(verify(&files["OCTET-BUFFER"]).unwrap()).unwrap();
    let read = w.install(verify(&files["OCTET-READ"]).unwrap()).unwrap();
    let words = w.install(verify(&files["ARRAY-WORDS"]).unwrap()).unwrap();
    let vector_base = w.install(verify(&files["LOCAL-VECTOR"]).unwrap()).unwrap();
    let vector_loop = w
        .install_specialized(verify(&files["LOCAL-VECTOR-T2"]).unwrap(), vector_base, &[])
        .unwrap();
    // The loop must reload its relocated vector after every poll.
    // An octet array takes T1 before the first addition.
    for (constructor, exits) in [(words, 0), (make, 1)] {
        let vector = unsafe { w.invoke(constructor, &[8, 14]) }.unwrap()[1];
        let pair = w.conses.cons(vector, 0).unwrap();
        let result = unsafe { w.invoke_values(vector_loop, &[pair], Some(&mut [])) }.unwrap();
        assert_eq!(result, [56]);
        assert_eq!(w.last_deopts, exits);
    }
    let short = unsafe { w.invoke(words, &[6, 14]) }.unwrap()[1];
    let pair = w.conses.cons(short, 0).unwrap();
    assert_eq!(unsafe { w.invoke(vector_loop, &[pair]) }, Err(2));
    assert_eq!(w.last_deopts, 1);
    let table_base = w.install(verify(&files["TABLE-READS"]).unwrap()).unwrap();
    let table_loop = w
        .install_specialized(verify(&files["TABLE-READS-T2"]).unwrap(), table_base, &[])
        .unwrap();
    for (constructor, exits) in [(words, 0), (make, 1)] {
        let table = unsafe { w.invoke(constructor, &[8, 14]) }.unwrap()[1];
        let pair = w.conses.cons(table, 0).unwrap();
        let result = unsafe { w.invoke_values(table_loop, &[pair], Some(&mut [])) }.unwrap();
        assert_eq!(result, [112]);
        assert_eq!(w.last_deopts, exits);
    }
    let short = unsafe { w.invoke(words, &[6, 14]) }.unwrap()[1];
    let pair = w.conses.cons(short, 0).unwrap();
    assert_eq!(unsafe { w.invoke(table_loop, &[pair]) }, Err(2));
    assert_eq!(w.last_deopts, 1);
    let slice_base = w.install(verify(&files["BYTE-SLICE"]).unwrap()).unwrap();
    let slice = w
        .install_specialized(verify(&files["BYTE-SLICE-T2"]).unwrap(), slice_base, &[])
        .unwrap();
    for (constructor, exits) in [(make, 0), (words, 1)] {
        let array = unsafe { w.invoke(constructor, &[8, 14]) }.unwrap()[1];
        let result = unsafe { w.invoke_values(slice, &[array, 2, 6], Some(&mut [])) }.unwrap();
        assert_eq!(result, [42]);
        assert_eq!(w.last_deopts, exits);
    }
    for (start, count) in [(2, 8), (usize::MAX - 1, 2), (isize::MAX as usize - 1, 4)] {
        let array = unsafe { w.invoke(make, &[8, 14]) }.unwrap()[1];
        assert_eq!(unsafe { w.invoke(slice, &[array, start, count]) }, Err(2));
        assert_eq!(w.last_deopts, 1);
    }
    // A failed speculative check must still respect a zero-trip loop.
    assert_eq!(unsafe { w.invoke(slice, &[0, 10, 0]) }.unwrap()[1], 0);
    assert_eq!(w.last_deopts, 1);
    w.bind(0, read).unwrap();
    let caller = w.install(verify(&files["ARRAY-CALLER"]).unwrap()).unwrap();
    let selected = w
        .install_specialized(verify(&files["ARRAY-INLINE"]).unwrap(), caller, &[read])
        .unwrap();
    for (constructor, exits) in [(make, 0), (words, 1)] {
        let old = unsafe { w.invoke(constructor, &[4, 510]) }.unwrap()[1];
        let result = unsafe { w.invoke_values(selected, &[old, 2], Some(&mut [])) }.unwrap();
        assert_eq!(w.last_deopts, exits);
        assert_ne!(result[1], old);
        assert_eq!(result[0], 510);
        assert_eq!(unsafe { w.invoke(read, &[result[1], 0]) }.unwrap()[1], 510);
    }
    let base = w.install(verify(&files["OCTET-STORE"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["OCTET-STORE-T2"]).unwrap(), base, &[])
        .unwrap();
    let baseline = w.install(verify(&files["BYTE-LOOP"]).unwrap()).unwrap();
    let fill = w
        .install_specialized(verify(&files["BYTE-LOOP-T2"]).unwrap(), baseline, &[])
        .unwrap();
    for (constructor, value, exits) in [(make, 510, 0), (words, 512, 1)] {
        let data = unsafe { w.invoke(constructor, &[4, 14]) }.unwrap()[1];
        assert_eq!(unsafe { w.invoke(fill, &[data, 4, value]) }.unwrap()[1], 4);
        assert_eq!(w.last_deopts, exits);
        for index in [0, 2] {
            assert_eq!(unsafe { w.invoke(read, &[data, index]) }.unwrap()[1], value);
        }
    }
    let bytes = unsafe { w.invoke(make, &[4, 14]) }.unwrap()[1];
    assert!(unsafe { w.invoke(fill, &[bytes, 2, 512]) }.is_err());
    assert_eq!(unsafe { w.invoke(read, &[bytes, 0]) }.unwrap()[1], 14);
    assert!(unsafe { w.invoke(fill, &[bytes, 6, 42]) }.is_err());
    assert_eq!(unsafe { w.invoke(read, &[bytes, 2]) }.unwrap()[1], 42);
    let mask_base = w.install(verify(&files["BYTE-MASK"]).unwrap()).unwrap();
    let masked = w
        .install_specialized(verify(&files["BYTE-MASK-T2"]).unwrap(), mask_base, &[])
        .unwrap();
    // The result of LOGAND fits. Layout and bounds still require checks.
    for (constructor, exits) in [(make, 0), (words, 1)] {
        let data = unsafe { w.invoke(constructor, &[4, 14]) }.unwrap()[1];
        for (input, expected) in [(512, 0), (usize::MAX - 1, 510)] {
            assert_eq!(unsafe { w.invoke(masked, &[data, 2, input]) }.unwrap()[1], expected);
            assert_eq!(w.last_deopts, exits);
            assert_eq!(unsafe { w.invoke(read, &[data, 2]) }.unwrap()[1], expected);
            assert_eq!(unsafe { w.invoke(read, &[data, 0]) }.unwrap()[1], 14);
        }
    }
    let data = unsafe { w.invoke(make, &[4, 14]) }.unwrap()[1];
    for index in [4, usize::MAX - 1, w.conses.nil()] {
        assert_eq!(unsafe { w.invoke(masked, &[data, index, 512]) }, Err(2));
        assert_eq!(w.last_deopts, 1);
        for i in [0, 2] {
            assert_eq!(unsafe { w.invoke(read, &[data, i]) }.unwrap()[1], 14);
        }
    }
    let known_base = w.install(verify(&files["BYTE-KNOWN"]).unwrap()).unwrap();
    // An unrelated comparison must not identify an outlined index exit.
    let mut damaged = files["BYTE-KNOWN-T2"].clone();
    let bounds = damaged
        .windows(6)
        .rposition(|bytes| bytes == [0x4c, 0x3b, 0x58, 1, 0x0f, 0x83])
        .unwrap();
    damaged[bounds + 3] = 9;
    assert!(matches!(verify(&damaged), Err(LoadError::Resume)));
    let known = w
        .install_specialized(verify(&files["BYTE-KNOWN-T2"]).unwrap(), known_base, &[])
        .unwrap();
    // Both index and value are proven fixnums. A short vector must
    // still resume before the write and report the T1 bounds error.
    let data = unsafe { w.invoke(make, &[4, 14]) }.unwrap()[1];
    assert_eq!(unsafe { w.invoke(known, &[data, 554]) }.unwrap()[1], 44);
    assert_eq!(w.last_deopts, 0);
    assert_eq!(unsafe { w.invoke(read, &[data, 2]) }.unwrap()[1], 42);
    let short = unsafe { w.invoke(make, &[2, 14]) }.unwrap()[1];
    assert_eq!(unsafe { w.invoke(known, &[short, 554]) }, Err(2));
    assert_eq!(w.last_deopts, 1);
    assert_eq!(unsafe { w.invoke(read, &[short, 0]) }.unwrap()[1], 14);
    let byte_base = w.install(verify(&files["BYTE-WRITE"]).unwrap()).unwrap();
    let guarded = w
        .install_specialized(verify(&files["BYTE-WRITE-T2"]).unwrap(), byte_base, &[])
        .unwrap();
    let copy_base = w.install(verify(&files["BYTE-COPY"]).unwrap()).unwrap();
    let copy = w
        .install_specialized(verify(&files["BYTE-COPY-T2"]).unwrap(), copy_base, &[])
        .unwrap();
    let nil = w.conses.nil();
    // A forward copy can read a byte just written in the same loop.
    // Forced polls must also see the previous J and the advanced I.
    for collect in [false, true] {
        let data = unsafe { w.invoke(make, &[20, 0]) }.unwrap()[1];
        unsafe { w.invoke(guarded, &[data, 0, 510]) }.unwrap();
        unsafe { w.invoke(guarded, &[data, 2, 42]) }.unwrap();
        let mut roots = [data];
        let result = unsafe {
            w.invoke_with_gc(
                copy,
                &[data, data, 0, 4, 16, 0],
                collect.then_some(&mut roots[..]),
            )
        };
        assert_eq!(result, Ok([3, 20, 14, nil]));
        assert_eq!(w.last_deopts, 0);
        for i in 0..10 {
            let byte = unsafe { w.invoke(read, &[roots[0], 2 * i]) }.unwrap()[1];
            assert_eq!(byte, if i % 2 == 0 { 510 } else { 42 });
        }
    }
    let data = unsafe { w.invoke(make, &[8, 44]) }.unwrap()[1];
    let target = unsafe { w.invoke(make, &[8, 0]) }.unwrap()[1];
    assert_eq!(
        unsafe { w.invoke(copy, &[data, target, 2, 4, 0, 0]) },
        Ok([3, 4, 2, 0])
    );
    assert_eq!(
        unsafe { w.invoke(copy, &[data, target, usize::MAX - 1, 0, 2, 0]) },
        Err(2)
    );
    assert_eq!(unsafe { w.invoke(read, &[target, 0]) }.unwrap()[1], 0);
    // A short source fails after copying the valid prefix. A different
    // source layout resumes at the original read and continues in T1.
    let short = unsafe { w.invoke(make, &[4, 14]) }.unwrap()[1];
    assert_eq!(
        unsafe { w.invoke(copy, &[short, target, 0, 0, 6, 0]) },
        Err(2)
    );
    assert_eq!(w.last_deopts, 1);
    for (index, expected) in [(0, 14), (2, 14), (4, 0)] {
        assert_eq!(
            unsafe { w.invoke(read, &[target, index]) }.unwrap()[1],
            expected
        );
    }
    assert_eq!(
        unsafe { w.invoke(copy, &[data, short, 0, 2, 4, 0]) },
        Err(2)
    );
    assert_eq!(w.last_deopts, 1);
    assert_eq!(unsafe { w.invoke(read, &[short, 2]) }.unwrap()[1], 44);
    let other = unsafe { w.invoke(words, &[6, 50]) }.unwrap()[1];
    assert_eq!(
        unsafe { w.invoke(copy, &[other, target, 2, 4, 4, 0]) },
        Ok([3, 8, 4, nil])
    );
    assert_eq!(w.last_deopts, 1);
    assert_eq!(unsafe { w.invoke(read, &[target, 6]) }.unwrap()[1], 50);
    // A layout miss must retry the original write in T1. Check the
    // assignment result and read the array back independently.
    for (constructor, value, exits) in [(make, 0, 0), (make, 510, 0), (words, 512, 1)] {
        let data = unsafe { w.invoke(constructor, &[4, 14]) }.unwrap()[1];
        let result = unsafe { w.invoke(guarded, &[data, 2, value]) }.unwrap();
        assert_eq!(w.last_deopts, exits);
        assert_eq!(result[1], value);
        assert_eq!(unsafe { w.invoke(read, &[data, 2]) }.unwrap()[1], value);
        assert_eq!(unsafe { w.invoke(read, &[data, 0]) }.unwrap()[1], 14);
    }
    for target in [base, hot, byte_base, guarded] {
        let bytes = unsafe { w.invoke(make, &[4, 14]) }.unwrap()[1];
        for (index, bad) in [
            (2, 512),
            (2, usize::MAX - 1),
            (2, w.conses.nil()),
            (4, 10),
            (1, 10),
        ] {
            assert_eq!(unsafe { w.invoke(target, &[bytes, index, bad]) }, Err(2));
            assert_eq!(w.last_deopts, usize::from(target == hot || target == guarded));
            for i in [0, 2] {
                assert_eq!(unsafe { w.invoke(read, &[bytes, i]) }.unwrap()[1], 14);
            }
        }
    }
}

fn check_profile(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::abi::*;
    let mut w = Window::reserve(2).unwrap();
    let bounded = &files["BOUNDED-TAGS"];
    let target = w.install(verify(bounded).unwrap()).unwrap();
    // Budget one tag probe and its private histogram stub against
    // the same loop with only entry and backedge counters.
    let heat = w.install(verify(&files["HEAT-ONLY"]).unwrap()).unwrap();
    let extra = w.text(target).unwrap().len() - w.text(heat).unwrap().len();
    assert!(extra <= 192, "single tag profile added {extra} bytes");
    // A hot helper must retain enough real observations for promotion,
    // then stop writing this counter while the loop continues running.
    for visits in [20000, 30000] {
        assert_eq!(
            unsafe { w.invoke(target, &[0, visits * 2]) }.unwrap()[1],
            visits * 2
        );
    }
    let batch = w.drain_profiles();
    let (_, tags) = batch
        .iter()
        .find(|(site, _)| site.kind == PROFILE_TAGS)
        .unwrap();
    assert_eq!(tags.heat, 16384);
    assert_eq!(tags.keys, [1, 0, 0, 0]);
    assert!((256..=1024).contains(&tags.hits[0]));
    let mut broken = bounded.clone();
    let gate = broken
        .windows(10)
        .position(|b| b == [0x41, 0x81, 0x3b, 0, 0x40, 0, 0, 0x73, 5, 0xe8])
        .unwrap();
    broken[gate + 8] = 4;
    assert!(verify(&broken).is_err());
    let mut w = Window::reserve(2).unwrap();
    let mut leaves = Vec::new();
    for rev in 1..=6 {
        let obj = verify(&files[&format!("PROFILE-LEAF-{rev}")]).unwrap();
        leaves.push(w.install(obj).unwrap());
    }
    w.bind(0, leaves[0]).unwrap();
    let bytes = &files["PROFILE"];
    let first = w.install(verify(bytes).unwrap()).unwrap();
    let second = w.install(verify(bytes).unwrap()).unwrap();
    // The leaf adds its revision to a bounded tagged input. Rebinding
    // changes the exact target while both callers share the same sites.
    for (i, leaf) in leaves.iter().enumerate() {
        w.bind(0, *leaf).unwrap();
        let caller = if i % 2 == 0 { first } else { second };
        let result = unsafe { w.invoke(caller, &[0, 2 * 720]) }.unwrap();
        assert_eq!(result[..3], [2, 1440, 1440 / (i + 1)]);
    }
    let batch = w.drain_profiles();
    assert_eq!(batch.len(), 5);
    let count = 720 + 360 + 240 + 180 + 144 + 120;
    for (site, row) in &batch {
        assert_eq!((site.definition, site.revision), (901, 7));
        match (site.operation, site.kind) {
            (0, PROFILE_ENTRY) => assert_eq!(row.heat, 6),
            (3, PROFILE_BRANCH) => {
                assert_eq!(row.heat, count + 6);
                assert_eq!(row.keys[0], 1); // fallthrough
            }
            (4, PROFILE_CALL) => {
                assert_eq!(row.heat, count);
                assert_eq!(row.keys, [1, 2, 3, 4].map(|rev| (902_u64 << 32) | rev));
                assert!(row.hits.iter().all(|&hits| hits > 0));
                assert!(row.other > 0);
            }
            (5, PROFILE_TAGS) => {
                assert_eq!(row.heat, count);
                assert_eq!(row.keys, [1, 0, 0, 0]); // two fixnums
            }
            (6, PROFILE_BACKEDGE) => assert_eq!(row.heat, count),
            _ => panic!("unexpected profile site {site:?}"),
        }
    }
    assert!(w.drain_profiles().iter().all(|(_, row)| row.heat == 0));
    // The new epoch admits a previously overflowing target.
    assert_eq!(unsafe { w.invoke(first, &[0, 120]) }.unwrap()[1], 120);
    let next = w.drain_profiles();
    let target = &next
        .iter()
        .find(|(site, _)| site.kind == PROFILE_CALL)
        .unwrap()
        .1;
    assert_eq!(target.keys[0], (902_u64 << 32) | 6);
    assert_eq!(target.other, 0);
    assert_eq!(batch[0].1.heat, 6);

    w.drain_profiles();
    w.bind(1, first).unwrap();
    for _ in 0..1023 {
        unsafe { w.invoke(first, &[0, 0]) }.unwrap();
    }
    assert!(w.hot_compilation(1, first, &[]).unwrap().is_none());
    unsafe { w.invoke(first, &[0, 0]) }.unwrap();
    w.bind(1, second).unwrap();
    assert!(matches!(
        w.hot_compilation(1, first, &[]),
        Err(LoadError::Stale)
    ));
    let (_, trigger, heat, _) = w.hot_compilation(1, second, &[]).unwrap().unwrap();
    assert_eq!((trigger.kind, heat), (PROFILE_ENTRY, 1024));
    assert!(w.hot_compilation(1, second, &[]).unwrap().is_none());

    // A hot loop has enough branch evidence for the grouping policy
    // by admission. Sampling then backs off within the same epoch.
    w.bind(0, leaves[0]).unwrap();
    for (visits, min, max) in [(16384, 1093, 2049), (65536, 2138, 5121)] {
        unsafe { w.invoke(first, &[0, visits * 2]) }.unwrap();
        let batch = w.drain_profiles();
        let (_, counts) = batch
            .iter()
            .find(|(s, _)| s.kind == PROFILE_BRANCH)
            .unwrap();
        assert_eq!(counts.heat as usize, visits + 1);
        let samples = counts.hits.iter().sum::<u32>();
        assert!((min..=max).contains(&samples), "{samples} branch samples");
    }

    // A sample must have a real Core site and the dispatch must retain
    // its exact slot/load, profile relocation and slow-call sequence.
    for kind in [PROFILE_CALL, PROFILE_SLOT, PROFILE_SAMPLE] {
        let mut broken = bytes.clone();
        let fixes = u32::from_le_bytes(bytes[48..52].try_into().unwrap()) as usize;
        let patch = broken[60..60 + 12 * fixes]
            .chunks_exact_mut(12)
            .find(|p| p[4..8] == kind.to_le_bytes())
            .unwrap();
        if kind == PROFILE_CALL {
            patch[8..12].copy_from_slice(&999_u32.to_le_bytes());
        } else {
            patch[4..8].copy_from_slice(&0_u32.to_le_bytes());
        }
        assert!(verify(&broken).is_err());
    }
}

#[path = "../../tests/osr.rs"]
mod osr;
fn check_osr(files: &HashMap<String, Vec<u8>>) {
    use egcl_runtime::{code::recovery::Refusal, data::rational_parts};
    let mut w = Window::with_symbols(1, 1).unwrap();
    for i in 0..3 {
        let base_bytes = &files[&format!("OSR-BASE-{i}")];
        let hot_bytes = &files[&format!("OSR-HOT-{i}")];
        let base = w.install(verify(base_bytes).unwrap()).unwrap();
        let hot = w
            .install_specialized(verify(hot_bytes).unwrap(), base, &[])
            .unwrap();
        let entry = &w.metadata(hot).unwrap().osr_entries[0];
        assert!(entry.imports > 0);
        let text_start =
            hot_bytes.len() - u32::from_le_bytes(hot_bytes[44..48].try_into().unwrap()) as usize;
        let at = text_start + entry.pc as usize;
        for off in [0, 5, 11, 14, 18, 20] {
            let mut bad = hot_bytes.clone();
            bad[at + off] ^= 1;
            assert!(verify(&bad).is_err(), "stub byte {off}");
        }
        let mut bad = hot_bytes.clone();
        bad[at + 7] ^= 1;
        assert_eq!(
            w.install_specialized(verify(&bad).unwrap(), base, &[]),
            Err(LoadError::Resume)
        );
        assert_eq!(
            w.install(verify(hot_bytes).unwrap()),
            Err(LoadError::Resume)
        );
        if i == 0 {
            assert!(w.metadata(hot).unwrap().frame.size > w.metadata(base).unwrap().frame.size);
        }
        let cell = w.conses.cons(22, 44).unwrap();
        let (result, stats) = unsafe { w.invoke_osr(base, &[40, 6, cell], hot, 7, 4) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!((stats.entries, stats.visits, w.last_deopts), (1, 4, 0));
        let values = result.unwrap();
        assert_eq!(values, [40, 120, values[2], 2]);
        assert_ne!(cell, values[2]);
        assert_eq!(w.conses.fields(values[2]), Some((22, 44)));
        let half = w.numbers.rational(1, 2).unwrap();
        let cell = w.conses.cons(12, 16).unwrap();
        let (result, stats) = unsafe { w.invoke_osr(base, &[256, half, cell], hot, 7, 1) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!(
            (stats.entries, stats.visits, w.last_deopts),
            (128, 128, 128)
        );
        assert!(stats.packet_moves > 0);
        let values = result.unwrap();
        assert_eq!(values[0], 256);
        assert_eq!(unsafe { rational_parts(values[1]) }, Some((64, 1)));
        assert_eq!(w.conses.fields(values[2]), Some((12, 16)));
        assert_eq!(values[3], 2);
        let wrong = w.install(verify(base_bytes).unwrap()).unwrap();
        let (result, stats) = unsafe { w.invoke_osr(wrong, &[16, 4, 8], hot, 7, 1) }.unwrap();
        assert_eq!(stats.refused, Some(Refusal::WrongBaseline));
        assert_eq!(stats.entries, 0);
        assert_eq!(result.unwrap(), [16, 32, 8, 2]);
    }

    let base = w.install(verify(&files["OSR-BASE-1"]).unwrap()).unwrap();
    let hot = w
        .install_specialized(verify(&files["OSR-HOT-1"]).unwrap(), base, &[])
        .unwrap();
    w.bind(0, base).unwrap();
    let callers = ["OSR-CALLER-45", "OSR-CALLER-46", "OSR-CALLER-48"]
        .map(|name| w.install(verify(&files[name]).unwrap()).unwrap());
    osr::protected(&mut w, base, hot, callers);
    let rec = w.install(verify(&files["OSR-REC-BASE"]).unwrap()).unwrap();
    w.bind(0, rec).unwrap();
    let target = w
        .install_specialized(verify(&files["OSR-REC-HOT"]).unwrap(), rec, &[])
        .unwrap();
    osr::recursive(&mut w, rec, target);
    let base = w
        .install(verify(&files["OSR-LOCAL-BASE"]).unwrap())
        .unwrap();
    let hot = w
        .install_specialized(verify(&files["OSR-LOCAL-HOT"]).unwrap(), base, &[])
        .unwrap();
    osr::local(&mut w, base, hot);
    let base = w
        .install(verify(&files["OSR-LEXICAL-BASE"]).unwrap())
        .unwrap();
    let hot = w
        .install_specialized(verify(&files["OSR-LEXICAL-HOT"]).unwrap(), base, &[])
        .unwrap();
    osr::lexical(&mut w, base, hot);

    let base = w.install(verify(&files["OSR-REST-BASE"]).unwrap()).unwrap();
    let bytes = &files["OSR-REST-HOT"];
    let hot = w
        .install_specialized(verify(bytes).unwrap(), base, &[])
        .unwrap();
    let meta = w.metadata(hot).unwrap();
    assert!(meta.frame.size > w.metadata(base).unwrap().frame.size);
    let start = bytes.len() - w.text(hot).unwrap().len();
    for entry in &meta.osr_entries {
        // The count load, frame adjustment, and count store are mandatory.
        for offset in [11, 14, 15, 18, 22, 25] {
            let mut bad = bytes.clone();
            bad[start + entry.pc as usize + offset] ^= 1;
            assert!(verify(&bad).is_err(), "bad ranged import at {offset}");
        }
    }
    w.bind(0, base).unwrap();
    let caller = w
        .install(verify(&files["OSR-REST-CALLER"]).unwrap())
        .unwrap();
    osr::rest(&mut w, base, hot, caller);

    let base = w
        .install(verify(&files["OSR-COUNTED-BASE"]).unwrap())
        .unwrap();
    let hot = w
        .install_specialized(verify(&files["OSR-COUNTED-HOT"]).unwrap(), base, &[])
        .unwrap();
    let mut headers: Vec<_> = w
        .metadata(base)
        .unwrap()
        .osr_sources
        .iter()
        .map(|s| s.operation)
        .collect();
    headers.sort_unstable();
    assert_eq!(headers.len(), 2);
    for header in headers {
        let (result, stats) = unsafe { w.invoke_osr(base, &[10, 6, 22], hot, header, 3) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!((stats.entries, stats.visits), (1, 3));
        assert_eq!(result.unwrap(), [10, 22]);
        let (result, stats) = unsafe { w.invoke_osr(base, &[0, 6, 22], hot, header, 4) }.unwrap();
        assert_eq!(stats.entries, 0);
        assert_eq!(result.unwrap(), [0, 22]);
    }
}

#[test]
#[ignore = "manual matched multiple-value throughput measurement"]
fn bind_throughput() {
    let files = fixtures();
    let mut w = Window::reserve(1).unwrap();
    let producer = w.install(verify(&files["MV-STEP"]).unwrap()).unwrap();
    w.bind(0, producer).unwrap();
    let cases = ["MV-T1-PACKET", "MV-T1-FAST", "MV-T2-PACKET", "MV-T2-FAST"].map(|name| {
        let obj = &files[name];
        let len = u32::from_le_bytes(obj[44..48].try_into().unwrap());
        let id = w.install(verify(obj).unwrap()).unwrap();
        println!("{name} {len} bytes");
        (name, id)
    });
    const N: usize = 2_000_000;
    for round in 0..=16 {
        for i in 0..4 {
            let (name, id) = cases[(round + i) % 4];
            let start = std::time::Instant::now();
            let values = unsafe { w.invoke_values(id, &[2 * N], None) }.unwrap();
            let ns = start.elapsed().as_nanos();
            assert_eq!(values, [2 * N, 2 * N - 2, 2 * N]);
            println!("bind {round} {name} {ns}");
        }
    }
}

fn check_seven(w: &mut Window, files: &HashMap<String, Vec<u8>>) {
    use iced_x86::{Decoder, DecoderOptions, Mnemonic, Register};
    let id = w.install(verify(&files["GENERIC-SEVEN"]).unwrap()).unwrap();
    let code = w.text(id).unwrap();
    let ops = Decoder::new(64, code, DecoderOptions::NONE)
        .into_iter()
        .take_while(|op| op.mnemonic() != Mnemonic::Ret)
        .map(|op| {
            // The second operation can overwrite its dying left operand.
            if op.mnemonic() == Mnemonic::Add {
                assert_ne!(op.op0_register(), Register::RAX);
            }
            op.mnemonic()
        })
        .collect::<Vec<_>>();
    assert!(ops.contains(&Mnemonic::Add));
    assert_eq!(ops.iter().filter(|&&op| op == Mnemonic::Test).count(), 2);
    assert_eq!(ops.iter().filter(|&&op| op == Mnemonic::Jo).count(), 2);
    let single = |f: f32| ((f.to_bits() as usize) << 32) | egcl_runtime::abi::SINGLE_TAG as usize;
    let result = unsafe { w.invoke_values(id, &[single(0.5)], None) }.unwrap();
    assert_eq!(result, [single(13.5)]);
    for x in [3, -(1i128 << 62), -(1i128 << 62) + 10] {
        // Trusted fixture. Exercise overflow in the subtraction and addition separately.
        let result = unsafe { w.invoke_values(id, &[(x as usize) << 1], None) }.unwrap();
        assert_eq!(integer_value(result[0]), Some(14 - x));
    }
}

#[test]
#[ignore = "manual matched generic arithmetic throughput measurement"]
fn generic_throughput() {
    let files = fixtures();
    let mut names = ["SEVEN-CHECKED", "SEVEN-PROVED"];
    const N: usize = 100_000_000;
    for placement in 0..2 {
        let mut w = Window::reserve(1).unwrap();
        let handler = w.install(verify(&files["NUMERIC-LEFT"]).unwrap()).unwrap();
        w.bind(0, handler).unwrap();
        let mut cases = names.map(|name| (name, w.install(verify(&files[name]).unwrap()).unwrap()));
        for round in 0..22 {
            for (name, id) in cases {
                let start = std::time::Instant::now();
                let result = unsafe { w.invoke_values(id, &[0, 2 * N, 6], None) }.unwrap();
                let ns = start.elapsed().as_nanos();
                assert_eq!(result, [6]);
                println!("generic {placement} {round} {name} {ns}");
            }
            cases.reverse();
        }
        names.reverse();
    }
}
