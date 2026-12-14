// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux x86-64 measurement adapter for trusted, locally generated kernels.
use egcl_runtime::{code::Window, data::rational_parts, object::verify};
use std::{
    env, fs,
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Command, Stdio},
    time::Instant,
};

mod common;
use common::{cpu_ns, sync};

fn main() {
    let params: Vec<_> = env::args().collect();
    let dir = Path::new(&params[1]);
    let name = &params[2];
    let tier = &params[3];
    let named = name == "NAMED";
    let load = |s: &str| fs::read(dir.join(s)).unwrap();
    let prefix = format!("BENCH-{name}");
    let auto = tier == "AUTO";
    let mut compiler = auto.then(|| {
        let dir = dir.canonicalize().unwrap();
        let mut child = Command::new("sbcl")
            .current_dir("runtime")
            .args(["--script", "../bench/driver.lisp"])
            .arg(dir.join("abi.lisp"))
            .arg(format!("{}/", dir.display()))
            .args([name, tier])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
        let compile = lines.next().unwrap().unwrap();
        assert!(compile.starts_with("COMPILE "));
        assert_eq!(lines.next().unwrap().unwrap(), "BASELINE");
        println!("{compile}");
        (child, lines)
    });
    let inc = load("BENCH-INC-BASE");
    let base = load(&format!("{prefix}-BASE"));
    let mut variant = if auto {
        Vec::new()
    } else {
        load(&format!("{prefix}-{tier}"))
    };
    let offset: usize = env::var("EGCL_STUDY_OFFSET").map_or(0, |v| v.parse().unwrap());
    assert!(offset == 0 || auto || tier == "SPEC");
    let placement = match &params[4..] {
        [] => None,
        [caller, leaf] if named => Some((
            caller.parse::<usize>().unwrap(),
            leaf.parse::<usize>().unwrap(),
        )),
        _ => panic!("placement requires a named caller offset and a leaf offset"),
    };
    let mut w = Window::reserve(2).unwrap();
    let start = Instant::now();
    let callee = w.install(verify(&inc).unwrap()).unwrap();
    w.bind(0, callee).unwrap();
    let first_entry = w.entry(callee).unwrap();
    if let Some((_, offset)) = placement {
        // Promote a T1 copy too, keeping the callable and page order fixed.
        let job = w.begin_compilation(0, callee, &[]).unwrap();
        let bytes = if tier.ends_with("-T2") {
            load("BENCH-INC-HOT")
        } else {
            inc
        };
        let leaf = w
            .install_at_offset(verify(&bytes).unwrap(), Some(callee), &[], offset)
            .unwrap();
        w.promote(job, leaf).unwrap();
        assert_eq!(w.entry(callee).unwrap(), first_entry + 4096 + offset);
    } else if tier.ends_with("-T2") {
        let job = w.begin_compilation(0, callee, &[]).unwrap();
        let hot = w
            .install_compilation(&job, verify(&load("BENCH-INC-HOT")).unwrap())
            .unwrap();
        w.promote(job, hot).unwrap();
    }
    let original = w.install(verify(&base).unwrap()).unwrap();
    let id = match tier.as_str() {
        "TOP" | "BOTTOM" | "TOP-T2" | "BOTTOM-T2" if placement.is_some() => {
            let offset = placement.unwrap().0;
            let body = w
                .install_at_offset(verify(&variant).unwrap(), Some(original), &[callee], offset)
                .unwrap();
            assert_eq!(w.entry(body).unwrap(), first_entry + 3 * 4096 + offset);
            body
        }
        "BASE" | "TRAIN" | "AUTO" => original,
        "SPEC" if offset != 0 => w
            .install_at_offset(verify(&variant).unwrap(), Some(original), &[callee], offset)
            .unwrap(),
        "SSA" => w.install(verify(&variant).unwrap()).unwrap(),
        "DIRECT4" | "TEST4" | "POLL4" | "RANGE4" | "PHI4" | "BOUNDS4" | "TIES4" | "MATCH4"
        | "ENTRY" | "ENTRY4" | "PGO" | "PGO4" | "HOMES" | "SPEC" | "REG" | "EGCL" | "FOUR"
        | "TOP" | "BOTTOM" | "TOP-T2" | "BOTTOM-T2" => w
            .install_specialized(verify(&variant).unwrap(), original, &[callee])
            .unwrap(),
        _ => panic!("unknown tier"),
    };
    let install = start.elapsed().as_nanos();

    let v = w.conses.vector(8192, 0).unwrap();
    let mut seed = 42u32;
    let mut total = 0;
    let mut delta = 0;
    let mut prefix_sum = 0;
    for i in 0..8192 {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        let x = (seed >> 24) as usize;
        assert!(w.conses.store_element(v, i, x << 1));
        total += x;
        if i == 777 {
            delta = x;
            prefix_sum = total - x;
        }
    }
    let n = 8388608usize;
    let expected = total * (n / 8192);
    let args = [n << 1, v, 0];
    let inputs = &args[..if named { 2 } else { 3 }];
    let mut installed = id;
    if let Some((mut child, mut lines)) = compiler.take() {
        w.bind(1, original).unwrap();
        let initial = w.entry(original).unwrap();
        let deps: &[(u32, usize)] = if named { &[(0, callee)] } else { &[] };
        let warm = [8192 << 1, v, 0];
        let training = Instant::now();
        let mut calls = 0;
        let (job, site, heat, batch) = loop {
            assert!(calls < 8, "T1 never reached the heat threshold");
            assert_eq!(w.entry(original), Some(initial));
            let out = unsafe { w.invoke(original, &warm[..inputs.len()]) }.unwrap();
            assert_eq!(out[1], total << 1);
            calls += 1;
            if let Some(request) = w.hot_compilation(1, original, deps).unwrap() {
                break request;
            }
        };
        let warm_ns = training.elapsed().as_nanos();
        assert_eq!((calls, heat), (2, 16384));
        let promote = Instant::now();
        writeln!(child.stdin.take().unwrap(), "{batch}").unwrap();
        let response = lines.next().unwrap().unwrap();
        assert!(child.wait().unwrap().success());
        assert!(response.starts_with("COMPILED "), "{response}");
        variant = load(&format!("{prefix}-{tier}"));
        installed = w
            .install_compilation_at_offset(&job, verify(&variant).unwrap(), offset)
            .unwrap();
        w.promote(job, installed).unwrap();
        let promote_ns = promote.elapsed().as_nanos();
        assert_eq!(w.entry(original), w.entry(installed));
        assert_ne!(w.entry(original), Some(initial));
        assert!(w.hot_compilation(1, original, deps).unwrap().is_none());
        fs::write(dir.join("profile.batch"), batch).unwrap();
        fs::write(
            dir.join("promotion"),
            format!(
                "{} {heat} {calls} {warm_ns} {promote_ns} {response}",
                site.operation
            ),
        )
        .unwrap();
    }
    let text = w.text(installed).unwrap();
    fs::write(dir.join(format!("{prefix}-{tier}.bin")), text).unwrap();
    if auto || tier == "SPEC" {
        let entry = w.entry(id).unwrap();
        assert_eq!(entry % 4096, offset);
        fs::write(dir.join("entry.pc"), entry.to_string()).unwrap();
    }
    // Caller and callee are trusted outputs of the local cross-compiler.
    // The managed vector stays live in a run without collection.
    let run = |w: &mut Window| unsafe { w.invoke(id, inputs) }.unwrap()[1];
    let first = Instant::now();
    assert_eq!(run(&mut w), expected << 1);
    let first_ns = first.elapsed().as_nanos();
    assert_eq!(w.last_deopts, 0);
    if tier == "TRAIN" {
        println!("{}", w.drain_profile_batch());
        return;
    }
    println!("READY");
    sync();
    // No GC is enabled for the timed kernels. Both allocation cursors
    // increase monotonically during this interval.
    let bytes = |w: &Window| w.numbers.allocated_bytes() + w.conses.nursery_bytes();
    let previous = bytes(&w);
    let cpu = cpu_ns();
    let now = Instant::now();
    let mut sum = 0;
    let mut runs = 0;
    let mut steady_exits = 0;
    let elapsed = loop {
        sum += run(&mut w) >> 1;
        steady_exits += w.last_deopts;
        runs += 1;
        let t = now.elapsed().as_nanos();
        if t >= 200_000_000 {
            break t;
        }
    };
    let cpu = cpu_ns() - cpu;
    assert_eq!(sum, expected * runs);
    assert_eq!(steady_exits, 0);
    assert_eq!(w.last_deopts, 0);
    let allocated = bytes(&w) - previous;
    let text = w.text(installed).unwrap().len();
    println!(
        "RESULT {} {sum} {elapsed} {cpu} {allocated} {text} {} {install} {first_ns}",
        runs * n,
        variant.len() - text
    );
    sync();
    if name == "SIDE" {
        assert!(w.conses.store_element(v, 777, usize::MAX - 1));
        assert_eq!(run(&mut w), prefix_sum << 1);
        assert_eq!(w.last_deopts, 0);
    }
    // Declared kernels must keep each element a fixnum.
    let declared = tier == "EGCL";
    let change = if declared { 2 } else { 1 };
    assert!(w.conses.store_element(
        v,
        777,
        w.numbers.rational((2 * delta + change) as i128, 2).unwrap(),
    ));
    assert_eq!(run(&mut w), (expected + change * n / 16384) << 1);
    if declared {
        assert_eq!(w.last_deopts, 0);
    }
    if matches!(
        tier.as_str(),
        "SPEC"
            | "AUTO"
            | "DIRECT4"
            | "TEST4"
            | "POLL4"
            | "RANGE4"
            | "PHI4"
            | "BOUNDS4"
            | "TIES4"
            | "MATCH4"
            | "ENTRY"
            | "ENTRY4"
            | "PGO"
            | "PGO4"
            | "HOMES"
    ) {
        assert_eq!(w.last_deopts, 1);
    }
    let mut recovery_exits = w.last_deopts;
    if named {
        if auto {
            // The hoisted length proof fails, but two reads are legal.
            // Resume the original caller with both arguments intact.
            let short = w.conses.vector(2, 14).unwrap();
            assert_eq!(unsafe { w.invoke(id, &[4, short]) }.unwrap()[1], 28);
            assert_eq!(w.last_deopts, 1);
            recovery_exits += w.last_deopts;
        }
        let sub = w
            .install(verify(&load("REPLACEMENT-BASE")).unwrap())
            .unwrap();
        w.bind(0, sub).unwrap();
        // Keep the ratio arena alive through result decoding.
        let result = unsafe { w.invoke(id, &[8192 << 1, v]) }.unwrap()[1];
        let expected = if declared {
            (-(total as i128 + 1), 1)
        } else {
            (-(2 * total as i128 + 1), 2)
        };
        assert_eq!(unsafe { rational_parts(result) }, Some(expected));
        if tier == "SPEC" || auto || declared {
            assert_eq!(w.last_deopts, 1);
        }
        recovery_exits += w.last_deopts;
    }
    if auto || tier == "SPEC" {
        fs::write(
            dir.join("execution"),
            format!("{runs} {steady_exits} {recovery_exits}"),
        )
        .unwrap();
    }
    println!("VERIFIED");
}
