//! Linux x86-64 measurement adapter for trusted, locally generated kernels.
use egcl_runtime::{
    code::Window,
    data::{SimpleVector, rational_parts},
    object::verify,
};
use std::{
    env, fs,
    io::{self, Write},
    path::Path,
    time::Instant,
};

fn cpu_ns() -> u64 {
    unsafe extern "C" {
        fn clock_gettime(clock: i32, out: *mut [i64; 2]) -> i32;
    }
    let mut ts = [0; 2];
    // Linux x86-64 timespec is two signed 64-bit fields.
    assert_eq!(unsafe { clock_gettime(2, &mut ts) }, 0);
    (ts[0] * 1_000_000_000 + ts[1]) as u64
}

fn sync() {
    io::stdout().flush().unwrap();
    let mut input = String::new();
    assert!(io::stdin().read_line(&mut input).unwrap() > 0);
}

fn main() {
    let params: Vec<_> = env::args().collect();
    let dir = Path::new(&params[1]);
    let name = &params[2];
    let tier = &params[3];
    let named = name == "NAMED";
    let load = |s: &str| fs::read(dir.join(s)).unwrap();
    let prefix = format!("BENCH-{name}");
    let inc = load("BENCH-INC-BASE");
    let base = load(&format!("{prefix}-BASE"));
    let variant = load(&format!("{prefix}-{tier}"));
    let mut w = Window::reserve(1).unwrap();
    let start = Instant::now();
    let callee = w.install(verify(&inc).unwrap()).unwrap();
    w.bind(0, callee).unwrap();
    let original = w.install(verify(&base).unwrap()).unwrap();
    let id = match tier.as_str() {
        "BASE" => original,
        "SSA" => w.install(verify(&variant).unwrap()).unwrap(),
        "SPEC" | "REG" | "EGCL" => w
            .install_specialized(verify(&variant).unwrap(), original, &[callee])
            .unwrap(),
        _ => panic!("unknown tier"),
    };
    let install = start.elapsed().as_nanos();
    let text = w.text(id).unwrap();
    fs::write(dir.join(format!("{prefix}-{tier}.bin")), text).unwrap();
    let mut v = SimpleVector::new(8192);
    let mut seed = 42u32;
    let mut total = 0;
    let mut delta = 0;
    for i in 0..8192 {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        let x = (seed >> 24) as usize;
        v.set(i, x << 1);
        total += x;
        if i == 777 {
            delta = x;
        }
    }
    let n = 8388608usize;
    let expected = total * (n / 8192);
    let args = [n << 1, v.tagged(), 0];
    let inputs = &args[..if named { 2 } else { 3 }];
    // Caller and callee are trusted outputs of the local cross-compiler.
    // The simple vector is pinned throughout and contains only numbers.
    let run = |w: &mut Window| unsafe { w.invoke(id, inputs) }.unwrap()[1];
    let first = Instant::now();
    assert_eq!(run(&mut w), expected << 1);
    let first_ns = first.elapsed().as_nanos();
    assert_eq!(w.last_deopts, 0);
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
    let elapsed = loop {
        sum += run(&mut w) >> 1;
        runs += 1;
        let t = now.elapsed().as_nanos();
        if t >= 200_000_000 {
            break t;
        }
    };
    let cpu = cpu_ns() - cpu;
    assert_eq!(sum, expected * runs);
    assert_eq!(w.last_deopts, 0);
    let allocated = bytes(&w) - previous;
    let text = w.text(id).unwrap().len();
    println!(
        "RESULT {} {sum} {elapsed} {cpu} {allocated} {text} {} {install} {first_ns}",
        runs * n,
        variant.len() - text
    );
    sync();
    // Declared kernels must keep each element a fixnum.
    let declared = tier == "EGCL";
    let change = if declared { 2 } else { 1 };
    v.set(
        777,
        w.numbers.rational((2 * delta + change) as i128, 2).unwrap(),
    );
    assert_eq!(run(&mut w), (expected + change * n / 16384) << 1);
    if declared {
        assert_eq!(w.last_deopts, 0);
    }
    if tier == "SPEC" {
        assert_eq!(w.last_deopts, 1);
    }
    if named {
        let sub = w
            .install(verify(&load("REPLACEMENT-BASE")).unwrap())
            .unwrap();
        w.bind(0, sub).unwrap();
        // Re-read the vector tag after the mutation. The generic result may
        // be a pinned ratio, so the arena must outlive result decoding.
        let result = unsafe { w.invoke(id, &[8192 << 1, v.tagged()]) }.unwrap()[1];
        let expected = if declared {
            (-(total as i128 + 1), 1)
        } else {
            (-(2 * total as i128 + 1), 2)
        };
        assert_eq!(unsafe { rational_parts(result) }, Some(expected));
        if tier == "SPEC" || declared {
            assert_eq!(w.last_deopts, 1);
        }
    }
    println!("VERIFIED");
}
