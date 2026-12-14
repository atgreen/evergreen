// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Run trusted, locally assembled call probes on Linux x86-64.
mod common;
use common::{cpu_ns, sync};
use egcl_runtime::{code::Window, object::verify};
use std::{env, fs, path::Path, time::Instant};

fn install(w: &mut Window, dir: &Path, name: &str, bytes: &[u8]) -> usize {
    let obj = verify(bytes).unwrap();
    let (tier, part) = name.split_once('-').unwrap();
    if let Ok(layout) = env::var("EGCL_CALL_LAYOUT") {
        let (caller, leaf) = layout.split_once(',').unwrap();
        let offset = if part == "step1" { leaf } else { caller }.parse().unwrap();
        // Equalize page allocation, callable allocation and linkage distances.
        let base = fs::read(dir.join(format!("base-{part}"))).unwrap();
        let original = w.install(verify(&base).unwrap()).unwrap();
        // The assigned and selected callers have no speculative exits.
        // Extra spill slots can make their frames larger than the baseline.
        let recovery = (!matches!(tier, "T" | "V" | "J" | "F")).then_some(original);
        let id = w.install_at_offset(obj, recovery, &[], offset).unwrap();
        assert_eq!(
            w.entry(id).unwrap() - w.entry(original).unwrap(),
            4096 + offset
        );
        id
    } else if matches!(tier, "O" | "B") {
        let base = fs::read(dir.join(format!("base-{part}"))).unwrap();
        let original = w.install(verify(&base).unwrap()).unwrap();
        w.install_specialized(obj, original, &[]).unwrap()
    } else {
        w.install(obj).unwrap()
    }
}

fn inspect(dir: &Path) {
    for tier in ["T", "B", "O"] {
        let mut w = Window::reserve(2).unwrap();
        let mut caller = 0;
        for part in ["step1", "loop"] {
            let bytes = fs::read(dir.join(format!("{tier}-{part}"))).unwrap();
            let id = install(&mut w, dir, &format!("{tier}-{part}"), &bytes);
            if part == "step1" {
                w.bind(0, id).unwrap();
            } else {
                caller = id;
            }
            fs::write(dir.join(format!("{tier}-{part}.bin")), w.text(id).unwrap()).unwrap();
        }
        // Trusted generated code, same tagged arguments as the call control.
        let args = [34, 34 + (2 << 22)];
        let result = unsafe { w.invoke_values(caller, &args, None) }.unwrap();
        assert_eq!(result, [args[1]]);
        assert_eq!(w.last_deopts, 0);
    }
}

// Independent recurrence in tagged units, outside the measured region.
fn mixed_results(args: &[usize]) -> [usize; 5] {
    let mut lanes = [args[2], args[3], args[4], args[5]];
    for step in (args[0] + 2..=args[1]).step_by(2) {
        let mask = 65535 << 1;
        lanes = std::array::from_fn(|i| {
            (lanes[i] & mask) + (lanes[(i + 1) % 4] & mask) + (step & mask)
        });
    }
    [args[1], lanes[0], lanes[1], lanes[2], lanes[3]]
}

fn main() {
    let params: Vec<_> = env::args().collect();
    let dir = Path::new(&params[1]);
    let workload = params[2].as_str();
    if workload == "inspect" {
        return inspect(dir);
    }
    let chain = &params[3];
    let mixed = workload == "mix";
    let pressure = mixed || workload == "pressure";
    let many = workload == "many";
    let names = [
        if pressure { workload } else { "loop" },
        "link",
        if many { "step8" } else { "step1" },
    ];
    let mut probes = Vec::new();
    for (i, tier) in chain.chars().enumerate() {
        let part = if i + 1 == chain.len() {
            names[2]
        } else {
            names[i]
        };
        let name = format!("{tier}-{part}");
        probes.push((name.clone(), fs::read(dir.join(&name)).unwrap()));
    }
    let mut w = Window::reserve(2).unwrap();
    let mut text = 0;
    let mut metadata = 0;
    let mut bodies = Vec::new();
    let start = Instant::now();
    for (i, (name, obj)) in probes.iter().enumerate().rev() {
        let id = install(&mut w, dir, name, obj);
        if i > 0 {
            w.bind((i - 1) as u32, id).unwrap();
        }
        bodies.push(id);
    }
    let install_ns = start.elapsed().as_nanos();
    let caller = *bodies.last().unwrap();
    for (&id, (name, obj)) in bodies.iter().rev().zip(&probes) {
        let code = w.text(id).unwrap();
        text += code.len();
        metadata += obj.len() - code.len();
        fs::write(dir.join(format!("{name}.bin")), code).unwrap();
    }
    const N: usize = 1 << 22;
    let inputs = [34, 2 * (17 + N), 42, 44, 46, 48];
    let args = &inputs[..if pressure { 6 } else { 2 }];
    // All inputs are tagged fixnums, and every callee has validated maps.
    let run = |w: &mut Window| unsafe { w.invoke(caller, args) }.unwrap()[1] >> 1;
    let first = Instant::now();
    assert_eq!(run(&mut w), N + 17);
    let first_ns = first.elapsed().as_nanos();
    let heap = |w: &Window| w.numbers.allocated_bytes() + w.conses.nursery_bytes();
    let before = heap(&w);
    println!("READY");
    sync();
    let cpu = cpu_ns();
    let now = Instant::now();
    let mut sum = 0;
    let mut runs = 0;
    let elapsed = loop {
        sum += run(&mut w);
        runs += 1;
        let t = now.elapsed().as_nanos();
        if t >= 200_000_000 {
            break t;
        }
    };
    let cpu = cpu_ns() - cpu;
    let allocated = heap(&w) - before;
    assert_eq!(sum, runs * (N + 17));
    assert_eq!((allocated, w.last_deopts), (0, 0));
    println!(
        "RESULT {} {sum} {elapsed} {cpu} {allocated} {text} {metadata} {install_ns} {first_ns}",
        runs * N
    );
    sync();

    if mixed {
        assert_eq!(
            unsafe { w.invoke_values(caller, args, None) }.unwrap(),
            mixed_results(args)
        );
        assert_eq!(w.last_deopts, 0);
    }
    if matches!(chain.as_str(), "WW" | "SS") {
        use egcl_runtime::abi::*;
        let batch = w.drain_profiles();
        let visits = ((runs + 1) * N) as u32;
        assert_eq!(batch.len(), if chain == "WW" { 3 } else { 5 });
        for (site, row) in batch {
            match (site.definition, site.kind) {
                (1, PROFILE_ENTRY) => assert_eq!(row.heat, (runs + 1) as u32),
                (3, PROFILE_ENTRY) | (1, PROFILE_BACKEDGE) => assert_eq!(row.heat, visits),
                (1, PROFILE_CALL) => {
                    assert_eq!(row.heat, visits);
                    assert_eq!(row.keys[0], (3u64 << 32) | 1);
                    assert!(row.hits[0] > 0);
                }
                (1, PROFILE_BRANCH) => assert_eq!(row.heat, visits + (runs + 1) as u32),
                _ => panic!("unknown site {site:?}"),
            }
        }
    }
    // Validate every edge independently with a counting entry in one
    // destination at a time. No code or counters from this run are timed.
    for counted in 1..probes.len() {
        let mut check = Window::reserve(2).unwrap();
        let mut top = 0;
        for (i, (name, obj)) in probes.iter().enumerate().rev() {
            let instrumented;
            let source = if i == counted {
                instrumented = fs::read(dir.join(format!("count-{name}"))).unwrap();
                &instrumented
            } else {
                obj
            };
            top = install(&mut check, dir, name, source);
            if i > 0 {
                check.bind((i - 1) as u32, top).unwrap();
            }
        }
        let mut small = args.to_vec();
        small[1] = 2 * (17 + 257);
        let values = unsafe { check.invoke_values(top, &small, None) }.unwrap();
        assert_eq!(check.last_deopts, 257);
        if mixed {
            assert_eq!(values, mixed_results(&small));
        } else {
            assert_eq!(
                values,
                [small[1], 42, 44, 46, 48][..if pressure { 5 } else { 1 }]
            );
        }
    }
    let leaf = bodies[0];
    let values = unsafe { w.invoke_values(leaf, &[34], None) }.unwrap();
    assert_eq!(
        values,
        [36, 2, 2, 2, 2, 2, 2, 2][..if many { 8 } else { 1 }]
    );
    assert_eq!(unsafe { w.invoke(leaf, &[]) }, Err(1));
    println!("VERIFIED");
}
