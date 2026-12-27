// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#![cfg(all(
    any(
        target_arch = "x86_64",
        target_arch = "aarch64",
        target_arch = "s390x",
        all(target_arch = "powerpc64", target_endian = "little")
    ),
    any(target_os = "linux", target_os = "android")
))]
use std::process::Command;

// Interrupted runs can leave fixtures behind, and PID namespaces reuse IDs.
// Claim a fresh directory atomically without touching another run's files.
fn fixture_dir(name: &str) -> std::path::PathBuf {
    use std::os::unix::fs::DirBuilderExt;

    let root = std::env::temp_dir();
    let pid = std::process::id();
    for attempt in 0..1024 {
        let path = root.join(format!("egcl-{name}-{pid}-{attempt}"));
        match std::fs::DirBuilder::new().mode(0o700).create(&path) {
            Ok(()) => return path,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => panic!("cannot create {}: {e}", path.display()),
        }
    }
    panic!("no free {name} fixture under {}", root.display());
}

#[test]
fn fixture_directory_collision() {
    let first = fixture_dir("collision");
    let second = fixture_dir("collision");
    assert_ne!(first, second);
    std::fs::remove_dir(second).unwrap();
    std::fs::remove_dir(first).unwrap();
}

const SUM: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/sum.lisp");
const CONTROL: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/control.lisp");

fn run(args: &[&str], expected: Result<&str, &str>) -> String {
    checked_output(args, expected).1
}

fn checked_output(args: &[&str], expected: Result<&str, &str>) -> (String, String) {
    checked_with_gc(args, expected, false)
}

fn checked_with_gc(args: &[&str], expected: Result<&str, &str>, force: bool) -> (String, String) {
    // The binary must find its compiler independently of the checkout cwd.
    let result = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
        .args(args)
        .env("EGCL_GC_STRESS", if force { "1" } else { "0" })
        .current_dir(std::env::temp_dir())
        .output()
        .unwrap();
    let out = String::from_utf8(result.stdout).unwrap();
    let err = String::from_utf8(result.stderr).unwrap();
    assert_eq!(
        result.status.success(),
        expected.is_ok(),
        "{args:?}: {out} {err}"
    );
    match expected {
        Ok(s) => assert_eq!(out, s, "{args:?}: {err}"),
        Err(s) => {
            assert!(out.is_empty());
            // A linked signaller can turn a native failure code into a
            // Lisp condition. Keep the arity diagnostic specific.
            let reported = err.contains(s)
                || (s == "type error" && err.contains("TYPE-ERROR"))
                || (s == "wrong argument count"
                    && err.contains("PROGRAM-ERROR: Invalid number of arguments"))
                || (s == "invalid control transfer" && err.contains("unhandled CONTROL-ERROR"));
            assert!(reported, "{args:?}: {err}");
        }
    }
    (out, err)
}

#[test]
#[cfg(all(target_arch = "x86_64", target_os = "linux"))]
fn counted_guard_condition() {
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/guard-condition.lisp"
    );
    for (tier, count) in [("T1", 0), ("allocated", 1)] {
        let (_, trace) = checked_with_gc(
            &["--tier", tier, "--trace", "--entry", "probe", "--script", file, "0"],
            Ok("(-1 1)\n"),
            true,
        );
        assert!(trace.contains(&format!("deoptimizations={count} ")), "{trace}");
        // A bignum is a valid count. A negative one takes zero trips.
        let trace = run(
            &["--tier", tier, "--trace", "--entry", "probe", "--script", file, "-1"],
            Ok("(0 1)\n"),
        );
        assert!(trace.contains(&format!("deoptimizations={count} ")), "{trace}");
    }
    // After warming, both misses should exit once and preserve cleanup.
    let trace = run(
        &[
            "--tier", "auto", "--trace", "--entry", "probe", "--script", file, "200000",
            "--next", "0", "--next", "-1", "--next", "10",
        ],
        Ok("(999995 1)\n(-1 1)\n(0 1)\n(45 1)\n"),
    );
    assert!(trace.contains("promoted=COUNTED "), "{trace}");
    let exits: Vec<_> = trace
        .lines()
        .filter_map(|s| s.strip_prefix("deoptimizations=")?.split_whitespace().next())
        .collect();
    assert_eq!(exits, ["0", "1", "1", "0"], "{trace}");
}

#[test]
#[cfg(all(target_arch = "x86_64", target_os = "linux"))]
fn float_trap_operands() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/float-traps.lisp");
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--entry", "main", "--script", file],
            Ok("((* T) (+ T) + 5.0d0 2146435072)\n"),
        );
    }
}

#[test]
#[cfg(target_arch = "x86_64")]
fn typed_early_return() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../bench/fib/fib.lisp");
    for tier in ["T1", "allocated"] {
        let trace = run(
            &[
                "--tier", tier, "--trace", "--entry", "fib", "--script", file, "20",
            ],
            Ok("6765\n"),
        );
        // Checked declarations link the condition handler around FIB.
        assert!(trace.contains("entry=EGCL-CONDITIONS::%RUN "), "{trace}");
        assert!(trace.contains("deoptimizations=0 "));
    }
    let listing = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
        .args([
            "--tier",
            "allocated",
            "--disassemble",
            "--entry",
            "fib",
            "--script",
            file,
        ])
        .output()
        .unwrap();
    assert!(listing.status.success());
    let text = String::from_utf8(listing.stdout).unwrap();
    let (early, framed) = text.split_once("ret\n").unwrap();
    assert!(early.contains("cmp rdi,4") && !early.contains("rbp") && !early.contains("rsp"));
    assert_eq!(early.matches("  +").count(), 9);
    // The checked declaration and arity stubs have separate cold calls.
    assert!(text.starts_with("; FIB T2-assigned "), "{text}");
    let recursive = framed.split("ret\n").nth(1).unwrap();
    assert_eq!(recursive.matches("call qword").count(), 2, "{text}");
    run(
        &[
            "--tier",
            "allocated",
            "--entry",
            "fib",
            "--script",
            file,
            "1/2",
        ],
        Err("TYPE-ERROR"),
    );
    run(
        &[
            "--tier", "allocated", "--eval",
            "(let ((f (lambda (n) (declare (type (integer 2 9) n)) (if (< n 3) n 3)))) (funcall f 1))",
        ],
        Err("TYPE-ERROR"),
    );
    run(
        &[
            "--tier",
            "allocated",
            "--eval",
            "(let ((n 1)) (if (< n 2 1) 11 12))",
        ],
        Ok("12\n"),
    );
}

#[test]
#[cfg(target_arch = "x86_64")]
fn paired_promotions() {
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/real-fib.lisp"
    );
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"));
    cmd.env("EGCL_DUMP_PROMOTIONS", "1")
        .env("EGCL_STORE_CALL_RESULTS", "1")
        .env("EGCL_T2_OFFSET", "16")
        .args([
            "--tier", "auto", "--trace", "--entry", "fib", "--script", file, "20", "--next", "6.0",
            "--next", "16", "--next", "6.0", "--next", "16",
        ]);
    let invalid = cmd.env("EGCL_T2_PAIR", "AB").output().unwrap();
    assert!(!invalid.status.success());
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("one letter per --next"));
    let out = cmd.env("EGCL_T2_PAIR", "BAAB").output().unwrap();
    let trace = String::from_utf8(out.stderr).unwrap();
    assert!(out.status.success(), "{trace}");
    assert_eq!(out.stdout, b"6765\n8.0\n987\n8.0\n987\n");
    let selected: String = trace
        .lines()
        .filter_map(|l| l.strip_prefix("selected="))
        .collect();
    assert_eq!(selected, "BAAB");
    assert_eq!(trace.matches("name=FIB heat=21891 exits=4").count(), 2);
    assert_eq!(trace.matches("offset=16").count(), 2);
    assert_eq!(trace.matches("resume AfterCall 10, primary=RBX").count(), 1);
    assert_eq!(trace.matches("deoptimizations=12").count(), 2);
    assert_eq!(trace.matches("deoptimizations=0").count(), 3);
}

#[test]
#[cfg(target_arch = "x86_64")]
fn automatic_arithmetic_promotion() {
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/real-fib.lisp"
    );
    for (tier, disabled, framed, guards, deopts) in [
        ("auto", "0", false, 4, 12),
        ("auto", "1", false, 2, 12),
        ("auto", "1", true, 2, 12),
        ("auto-generic", "0", false, 0, 0),
    ] {
        // Short run exceeds 1024 entries but lacks enough type evidence.
        let output = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .env("EGCL_DUMP_PROMOTIONS", "1")
            .env("EGCL_DISABLE_DIRECT_SELF_CALLS", disabled)
            .env("EGCL_DISABLE_ENTRY_REUSE", "0")
            .env("EGCL_KEEP_ENTRY_LITERAL", "0")
            .env("EGCL_DISABLE_ARGUMENT_OFFSETS", "0")
            .env(
                "EGCL_DISABLE_FRAMELESS_RETURNS",
                if framed { "1" } else { "0" },
            )
            .env("EGCL_T2_OFFSET", "16")
            .env("EGCL_GC_STRESS", "0")
            .current_dir(std::env::temp_dir())
            .args([
                "--tier", tier, "--trace", "--entry", "fib", "--script", file, "16", "--next",
                "20", "--next", "20", "--next", "6.0", "--next", "16",
            ])
            .output()
            .unwrap();
        let log = String::from_utf8(output.stderr).unwrap();
        assert!(output.status.success(), "{log}");
        assert_eq!(output.stdout, b"987\n6765\n6765\n8.0\n987\n");
        assert_eq!(log.matches("; FIB T2 ").count(), 1, "{log}");
        let calls = if tier == "auto" && disabled == "0" {
            2
        } else {
            0
        };
        assert_eq!(log.matches("  lea rdi,[").count(), calls, "{log}");
        // A generic arithmetic helper returns in RAX on a cold miss.
        // Successful recursive calls must stage their argument directly.
        let body = if tier == "auto-generic" {
            let (body, _) = log.split_once("  stc").expect("transfer epilogue");
            assert!(body.contains("  sub rdi,rdx"), "{log}");
            body
        } else {
            &log
        };
        assert!(!body.contains("  mov rdi,rax"), "{log}");
        assert_eq!(log.matches("-> +0006").count(), calls, "{log}");
        // Only the frameless entry proves the fixnum outcome here.
        assert_eq!(log.contains("  cmp rsi,rdx"), framed, "{log}");
        // A dead comparison literal needs no instruction before the tag test.
        assert_eq!(
            log.contains("resume Before 1, resume Before 2"),
            !framed,
            "{log}"
        );
        assert_eq!(
            log.matches("  jo ").count(),
            if tier == "auto" { 1 } else { 3 },
            "{log}"
        );
        assert_eq!(log.matches("promoted=").count(), 1, "{log}");
        let (warm, hot) = log
            .split_once(&format!("promoted=FIB heat=25084 exits={guards} "))
            .unwrap();
        assert_eq!(warm.matches("deoptimizations=0 ").count(), 2);
        let counts: Vec<_> = hot
            .lines()
            .filter_map(|line| {
                line.strip_prefix("deoptimizations=")?
                    .split_whitespace()
                    .next()?
                    .parse::<usize>()
                    .ok()
            })
            .collect();
        assert_eq!(counts, [0, deopts, 0]);
    }
}

#[test]
#[cfg(target_arch = "x86_64")]
fn floating_fibonacci_recovery() {
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/real-fib.lisp"
    );
    for (tier, input, value, exits) in [
        ("T1", "6.0", "8.0", 0),
        ("allocated", "6.0", "8.0", 12),
        ("allocated", "6d0", "8.0d0", 12),
    ] {
        let expected = format!("{value}\n1\n1\n1\n1\n0\n0\n2\n1\n0\n0\n1\n");
        let trace = run(
            &["--tier", tier, "--trace", "--script", file, input],
            Ok(&expected),
        );
        assert!(
            trace.contains(&format!("deoptimizations={exits} ")),
            "{trace}"
        );
    }
}

#[cfg(target_arch = "x86_64")]
#[test]
fn comparison_respects_notinline() {
    for (form, linked) in [
        ("(if (< 1 2) 3 4)", false),
        ("(locally (declare (notinline <)) (if (< 1 2) 3 4))", true),
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .args(["--tier", "T1", "--disassemble", "--eval", form])
            .output()
            .unwrap();
        assert!(output.status.success());
        let listing = String::from_utf8(output.stdout).unwrap();
        assert_eq!(listing.contains("call qword [rax+5]"), linked, "{listing}");
    }
}

// ppc64le has no instruction decoder yet and lists raw words.
#[test]
#[cfg(not(target_arch = "powerpc64"))]
fn installed_code_listing() {
    // The first instruction of every body and the marker of an
    // undecoded instruction differ by architecture.
    let (arch, first, unknown) = if cfg!(target_arch = "s390x") {
        ("s390x", "+0000:  aghi %r15,-16", ".insn ")
    } else if cfg!(target_arch = "aarch64") {
        ("arm64", "+0000:  stp x29, x30, [sp, #-16]!", ".inst ")
    } else {
        ("x86-64", "+0000:  push rbp", "  db ")
    };
    for tier in ["T1", "allocated"] {
        let output = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .args(["--tier", tier, "--disassemble", "--script", SUM])
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let text = String::from_utf8(output.stdout).unwrap();
        assert!(text.starts_with("; MAIN T"));
        assert!(text.contains(arch) && text.contains(first));
        assert!(text.contains("-> +") && text.contains("poll") && text.contains("return"));
        assert!(!text.contains(unknown));
    }
    // The private error boundary is a different entry. Listing must
    // select MAIN and must never execute its failing code.
    let output = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
        .args(["--disassemble", "--eval", "(error \"do not execute\")"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.stdout.starts_with(b"; MAIN T1 "));
}

#[test]
fn arm64_decoder() {
    // The A64 decoder is plain Lisp, so it runs on every host. Each word
    // decodes to one line with the byte offset a relative branch reaches.
    let decoder = concat!(env!("CARGO_MANIFEST_DIR"), "/../lisp/disasm-arm64.lisp");
    let words: Vec<String> = [
        0xa9bf7bfd_u32, // stp x29, x30, [sp, #-16]!
        0xcb3073ff,     // sub sp, sp, x16, uxtx #4
        0x54000041,     // b.ne +0010
        0x928020f1,     // movn x17, #0x107
        0xf8316ba0,     // str x0, [x29, x17]
        0x94000000,     // bl +0014
        0x92400ce9,     // and x9, x7, #0xf
        0xeb90fe3f,     // cmp x17, x16, asr #63
        0xc8017c08,     // stxr w1, x8, [x0]
        0x1e212800,     // fadd s0, s0, s1
        0xd53b442a,     // mrs x10, fpsr
        0xd51b443f,     // msr fpsr, xzr
        0x9e6700c0,     // fmov d0, x6
        0x9e660006,     // fmov x6, d0
        0x1e604080,     // fmov d0, d4
        0x1e612804,     // fadd d4, d0, d1
        0x1e623824,     // fsub d4, d1, d2
        0x1e610861,     // fmul d1, d3, d1
        0x00000000,     // not an emitted form
    ]
    .iter()
    .map(u32::to_string)
    .collect();
    let mut args = vec!["--script", decoder];
    args.extend(words.iter().map(String::as_str));
    run(
        &args,
        Ok(concat!(
            "stp x29, x30, [sp, #-16]!\t\n",
            "sub sp, sp, x16, uxtx #4\t\n",
            "b.ne +0010\t16\n",
            "movn x17, #263\t\n",
            "str x0, [x29, x17]\t\n",
            "bl +0014\t20\n",
            "and x9, x7, #15\t\n",
            "cmp x17, x16, asr #63\t\n",
            "stxr w1, x8, [x0]\t\n",
            "fadd s0, s0, s1\t\n",
            "mrs x10, fpsr\t\n",
            "msr fpsr, xzr\t\n",
            "fmov d0, x6\t\n",
            "fmov x6, d0\t\n",
            "fmov d0, d4\t\n",
            "fadd d4, d0, d1\t\n",
            "fsub d4, d1, d2\t\n",
            "fmul d1, d3, d1\t\n",
            ".inst 0x00000000\t\n",
        )),
    );
}

#[test]
fn tiers_and_recovery() {
    for tier in ["T1", "ssa", "allocated", "T2"] {
        let log = run(
            &["--tier", tier, "--trace", "--script", SUM, "100"],
            Ok("4950\n"),
        );
        let name = match tier {
            "ssa" => "T2 mode=stack",
            "allocated" => "T2 mode=assigned",
            _ => tier,
        };
        assert!(log.contains(&format!("tier={name} entry=MAIN definitions=3")));
        assert!(log.contains("deoptimizations=0"));
        assert_eq!(
            log.contains("verified pruned SSA for 3 definitions"),
            tier != "T1"
        );
        if tier == "T2" {
            assert!(log.contains("guards=2"));
        }
    }
    let log = run(
        &[
            "--tier",
            "T2",
            "--trace",
            "--entry",
            "increment",
            "--script",
            SUM,
            "1/2",
        ],
        Ok("3/2\n"),
    );
    assert!(log.contains("deoptimizations=2"));
    run(
        &["--entry", "add", "--script", SUM, "-2", "5/3"],
        Ok("-1/3\n"),
    );
}

#[test]
fn aggregate_projections() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/aggregate.lisp");
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &["--tier", tier, "--entry", "main", "--script", file],
            Ok("((1 2) (3 4) 6 8 (9 42))\n"),
            true,
        );
        checked_with_gc(
            &["--tier", tier, "--entry", "buffers", "--script", file],
            Ok("65\n255\n19\n"),
            true,
        );
        checked_with_gc(
            &["--tier", tier, "--entry", "odd-width", "--script", file, "1", "2", "3", "4", "5"],
            Ok("1\n5\n"),
            true,
        );
    }
}

#[test]
fn dynamic_extent_projections() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/extent.lisp");
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &["--tier", tier, "--entry", "main", "--script", file],
            Ok("(1 NIL NIL 1 2 NIL 1 2 3 4 5 9 9 5 T 4 17 11 12 256 255 254 4 5 5 4 55 89)\n"),
            true,
        );
    }
}

#[test]
#[cfg(target_arch = "x86_64")]
fn inferred_fields_survive_osr_and_deopt() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/extent.lisp");
    for (step, answer, exits) in [("2", "20\n10\n", 0), ("1/2", "5\n10\n", 8)] {
        let (_, trace) = checked_with_gc(
            &[
                "--tier", "osr", "--trace", "--entry", "inferred", "--script", file, "10", step,
            ],
            Ok(answer),
            true,
        );
        assert!(
            trace.contains(&format!("osr-entries={} ", exits + 1)),
            "{trace}"
        );
        assert!(
            trace.contains(&format!("deoptimizations={exits} ")),
            "{trace}"
        );
    }
}

#[test]
#[cfg(target_arch = "x86_64")]
fn materialize_on_escape() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/extent.lisp");
    for tier in ["T1", "allocated"] {
        for (entry, args, answer) in [
            ("partial-identity", ["10", "1/2"], "T\n1/2\n10\n5\n"),
            ("partial-call", ["4", "1"], "T\n4\n"),
            ("partial-call", ["4", "0"], "4\n"),
        ] {
            let mut cmd = vec!["--tier", tier, "--entry", entry, "--script", file];
            cmd.extend(args);
            checked_with_gc(&cmd, Ok(answer), true);
        }
    }
    let mut cmd = vec!["--tier", "osr", "--trace", "--entry", "partial", "--script"];
    cmd.extend([file, "10", "1/2", "1"]);
    let (_, trace) = checked_with_gc(&cmd, Ok("(1/2 . 10)\n(1/2 . 10)\n5\n"), true);
    assert!(trace.contains("deoptimizations=8 "), "{trace}");
    assert!(trace.contains("osr-entries=9 "), "{trace}");
}

#[test]
#[cfg(target_arch = "x86_64")]
fn automatic_borrowed_pair() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/borrow.lisp");
    check_borrow(file, "heat", "promoted=BORROW ", "lea rdi,[rsp+1]");
}

#[test]
#[cfg(target_arch = "x86_64")]
fn automatic_shared_pair() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/extent.lisp");
    check_borrow(file, "heat-opaque", "promoted=OPAQUE ", "mov rsi,rdi");
}

#[test]
#[cfg(target_arch = "x86_64")]
fn automatic_borrowed_vector() {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/aggregate.lisp");
    check_borrow(file, "heat-vectors", "promoted=LEND ", "lea rdi,[rsp+7]");
}

#[cfg(target_arch = "x86_64")]
fn check_borrow(file: &str, entry: &str, promoted: &str, operand: &str) {
    let output = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
        .env("EGCL_DUMP_PROMOTIONS", "1")
        .env("EGCL_GC_STRESS", "0")
        .args([
            "--tier", "auto", "--trace", "--entry", entry, "--script", file, "3000", "--next",
            "10",
        ])
        .output()
        .unwrap();
    let trace = String::from_utf8(output.stderr).unwrap();
    assert!(output.status.success(), "{trace}");
    assert_eq!(output.stdout, b"4498500\n45\n");
    assert!(trace.contains(promoted), "{trace}");
    assert!(trace.contains(operand), "{trace}");
}

#[test]
fn native_control_and_values() {
    run(
        &["--entry", "catch-wide", "--script", CONTROL],
        Ok("9\n7\n1\n:RAN\n"),
    );
    run(
        &["--script", CONTROL, "4"],
        Ok(":DONE\n(6 4 2 0)\n4\nT\n(4 . 7)\n"),
    );
    run(
        &["--entry", "left", "--script", CONTROL, "0"],
        Ok(":RIGHT\n"),
    );
    run(&["--eval", "(values)"], Ok(""));
    run(
        &["--eval", "(list #+egcl :present #-egcl :absent nil)"],
        Ok("(:PRESENT NIL)\n"),
    );
    run(
        &["--tier", "ssa", "--eval", "(values 2 3 4 5)"],
        Ok("2\n3\n4\n5\n"),
    );
}

#[test]
fn forced_t2_numeric_operations() {
    let log = run(
        &[
            "--tier", "T2", "--trace", "--eval",
            "(let ((x 1.5d0)) (if (= (* x 4d0) 6d0) 1 0))",
        ],
        Ok("1\n"),
    );
    assert!(log.contains("tier=T2 "), "{log}");
    // A floating constant must not hide a separate unsupported operation.
    run(
        &["--tier", "T2", "--eval", "(catch 'done 1d0)"],
        Err("cannot lower"),
    );
}

#[test]
fn fail_without_running_a_partial_unit() {
    run(&["--tier", "invalid", "--eval", "1"], Err("unknown tier"));
    run(
        &["--tier", "T2", "--eval", "(catch 'done 1)"],
        Err("cannot lower"),
    );
    run(&["--eval", "(missing 1)"], Err("Undefined function"));
    run(&["--script", SUM], Err("expects 1 arguments"));
    run(&["--script", SUM, "4/0"], Err("numeric argument"));
    run(&["--eval", "1 2"], Err("one form"));
    run(&["--eval", "(car 42)"], Err("type error"));
}

#[test]
fn target_identity_and_literals() {
    run(
        &[
            "--tier",
            "T2",
            "--eval",
            "(if :egcl (lisp-implementation-type) nil)",
        ],
        Ok("\"Evergreen Common Lisp\"\n"),
    );
    run(
        &["--eval", "(values (lisp-implementation-type) *features*)"],
        // *FEATURES* names the architecture and byte order egcl runs on.
        Ok(if cfg!(target_arch = "s390x") {
            "\"Evergreen Common Lisp\"\n(:EGCL :COMMON-LISP :PACKAGE-LOCAL-NICKNAMES :UNIX :LINUX :S390X :64-BIT :BIG-ENDIAN)\n"
        } else if cfg!(target_os = "android") {
            "\"Evergreen Common Lisp\"\n(:EGCL :COMMON-LISP :PACKAGE-LOCAL-NICKNAMES :UNIX :LINUX :ANDROID :ARM64 :64-BIT :LITTLE-ENDIAN)\n"
        } else if cfg!(target_arch = "aarch64") {
            "\"Evergreen Common Lisp\"\n(:EGCL :COMMON-LISP :PACKAGE-LOCAL-NICKNAMES :UNIX :LINUX :ARM64 :64-BIT :LITTLE-ENDIAN)\n"
        } else if cfg!(target_arch = "powerpc64") {
            "\"Evergreen Common Lisp\"\n(:EGCL :COMMON-LISP :PACKAGE-LOCAL-NICKNAMES :UNIX :LINUX :PPC64 :PPC64LE :64-BIT :LITTLE-ENDIAN)\n"
        } else {
            "\"Evergreen Common Lisp\"\n(:EGCL :COMMON-LISP :PACKAGE-LOCAL-NICKNAMES :UNIX :LINUX :X86-64 :64-BIT :LITTLE-ENDIAN)\n"
        }),
    );
    // Poll inside a temporary dynamic binding and print both the moved
    // list and the global default restored after the binding expires.
    run(
        &[
            "--eval",
            r#"(values (let ((*features* (list :private "π🦀")))
                       (dotimes (i 3 *features*))) (car *features*))"#,
        ],
        Ok("(:PRIVATE \"π🦀\")\n:EGCL\n"),
    );
    run(
        &[
            "--tier",
            "ssa",
            "--eval",
            r#"(values "" "a\"b\\c" "雪☃🌲abc")"#,
        ],
        Ok("\"\"\n\"a\\\"b\\\\c\"\n\"雪☃🌲abc\"\n"),
    );
}

#[test]
fn expansion_scopes_reach_native_code() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/expansion.lisp"
    );
    for (entry, out) in [
        ("main", "12\n"),
        ("rewritten", "10\n"),
        ("scoped", "22\n"),
        ("through-top-level", "15\n"),
        ("shadow-expansion", "22\n11\n"),
    ] {
        run(&["--entry", entry, "--script", FILE, "11"], Ok(out));
    }
    run(&["--entry", "phases", "--script", FILE], Ok("1\n2\n"));
}

#[test]
fn notinline_blocks_both_rewrites() {
    let log = run(
        &[
            "--trace",
            "--tier",
            "T2",
            "--script",
            concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../tests/preview/notinline.lisp"
            ),
            "11",
        ],
        Ok("12\n"),
    );
    assert!(log.contains("guards=0 "));
}

#[test]
fn compiler_macros_query_target_declarations() {
    run(
        &[
            "--entry",
            "call-reader",
            "--script",
            concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../tests/preview/information.lisp"
            ),
            "19",
        ],
        Ok("19\n73\n19\n"),
    );
    run(
        &[
            "--script",
            concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../tests/preview/information.lisp"
            ),
            "11",
        ],
        Ok("15\n8\n:NO\n:YES\n3\n2\n"),
    );
}

#[test]
fn cross_file_inline_scope() {
    const PROVIDER: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/provider.lisp"
    );
    const CONSUMER: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/consumer.lisp"
    );
    for tier in ["T1", "ssa", "allocated", "T2"] {
        let log = run(
            &[
                "--tier",
                tier,
                "--trace",
                "--provider",
                PROVIDER,
                "--script",
                CONSUMER,
                "39",
            ],
            Ok("42\n"),
        );
        assert!(log.contains("deoptimizations=0"));
        if tier == "T2" {
            assert!(log.contains("guards=1"));
        }
    }
    let log = run(
        &[
            "--tier",
            "T2",
            "--trace",
            "--provider",
            PROVIDER,
            "--eval",
            "(locally (declare (notinline math:add)) (math:add 41 1))",
        ],
        Ok("42\n"),
    );
    assert!(log.contains("guards=0"));
    run(
        &["--provider", PROVIDER, "--eval", "(math::private-add 2 3)"],
        Err("Undefined function PRIVATE-ADD"),
    );
}

#[test]
fn compound_type_tests() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/compound-types.lisp"
    );
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", FILE],
            Ok(concat!(
                "(T NIL T NIL T NIL T NIL T NIL T NIL)\n",
                "(T NIL T NIL T NIL T NIL T NIL T NIL)\n",
                "T\nNIL\n2\n(T)\n",
            )),
        );
    }
}

#[test]
fn typep_intervals() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/typep.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, input, output) in [
            ("main", "-3", "101\n"),
            ("main", "4", "1\n"),
            ("byte-test", "255", ":BYTE\n"),
            ("byte-test", "-1", ":OTHER\n"),
            ("byte-test", "1/2", ":NONINTEGER\n"),
            ("loop-test", "1000", "5\n"),
        ] {
            let trace = run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", FILE, input,
                ],
                Ok(output),
            );
            assert!(trace.contains("deoptimizations=0"));
        }
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "boundary",
                "--script",
                FILE,
                "-4611686018427387904",
                "4611686018427387903",
            ],
            Ok("T\n"),
        );
    }
}

#[test]
fn format_plans_and_dynamic_controls() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/format.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, expected, parses) in [
            ("main", "\"λ~ n=19 \\\"ok\\\" DONE\"\n", 0),
            ("dynamic", "\"n=19\"\n", 20),
            ("ordered", "\"20 21 21 22\"\n", 0),
            ("generic", "\"20\"\n", 1),
            (
                "iteration",
                "\"1,20/3!\"\n\"1,20/3!\"\n\",20,\"\n\"20\"\n",
                1,
            ),
            (
                "optional-fields",
                "\"20\"\n\"20!\"\n\"20+20!\"\n\"20\"\n",
                2,
            ),
        ] {
            let trace = run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", FILE, "20",
                ],
                Ok(expected),
            );
            assert!(
                trace.contains(&format!("deoptimizations=0 format-parses={parses}\n")),
                "{trace}"
            );
        }
        // Keep inline cons allocation out of the no-deoptimization fixture.
        run(
            &[
                "--tier",
                tier,
                "--eval",
                r#"(format nil "~{~D~^.~}" (list 3 3 7))"#,
            ],
            Ok("\"3.3.7\"\n"),
        );
        // Converting integers exercises fixed-point formatting without
        // requiring the caller to materialize a double literal.
        let trace = run(
            &[
                "--tier",
                tier,
                "--trace",
                "--eval",
                r#"(format nil "~F/~f" 20 -2)"#,
            ],
            Ok("\"20.0/-2.0\"\n"),
        );
        assert!(trace.contains("deoptimizations=0 format-parses=0\n"), "{trace}");
        let trace = run(
            &[
                "--tier",
                tier,
                "--trace",
                "--eval",
                r#"(format nil "~X ~4,'0D" -255 3)"#,
            ],
            Ok("\"-FF 0003\"\n"),
        );
        assert!(trace.contains("format-parses=0"), "{trace}");
        // An unsupported static directive must still reach the dynamic parser.
        let trace = run(
            &[
                "--tier",
                tier,
                "--trace",
                "--eval",
                r#"(format nil "~@X" -255)"#,
            ],
            Ok("\"-FF\"\n"),
        );
        assert!(trace.contains("format-parses=1"));
        run(
            &["--tier", tier, "--eval", r#"(format nil "~D")"#],
            Err("PROGRAM-ERROR: Invalid number of arguments"),
        );
    }
    // A FORMAT failure must pass through the owning frame's cleanups.
    run(
        &[
            "--eval",
            r#"(catch 'done (unwind-protect (format nil "~A") (throw 'done 42)))"#,
        ],
        Ok("42\n"),
    );
    run(
        &[
            "--eval",
            r#"(values (format nil "") (format nil "~A~%~S" nil :ok))"#,
        ],
        Ok("\"\"\n\"NIL\n:OK\"\n"),
    );
}

#[test]
fn generated_strings_survive_native_polls() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/format.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        let trace = run(
            &["--tier", tier, "--trace", "--script", FILE, "20000"],
            Ok("\"λ~ n=19999 \\\"ok\\\" DONE\"\n"),
        );
        let counter = |name: &str| {
            trace
                .split_once(name)
                .unwrap()
                .1
                .split_whitespace()
                .next()
                .unwrap()
                .parse::<usize>()
                .unwrap()
        };
        assert!(counter("string-moves=") > 0, "{trace}");
        assert!(counter("string-bytes=") < 128 * 1024, "{trace}");
        assert_eq!(counter("format-parses="), 0);
    }
    // A requested poll must still leave the legacy loop through its
    // mapped T1 continuation, even when library cons allocation is armed.
    let (_, forced) = checked_with_gc(
        &["--tier", "T2", "--trace", "--script", FILE, "2"],
        Ok("\"λ~ n=1 \\\"ok\\\" DONE\"\n"),
        true,
    );
    assert!(
        forced.contains("deoptimizations=1 format-parses=0"),
        "{forced}"
    );
    let (_, trace) = checked_with_gc(
        &[
            "--trace",
            "--eval",
            r#"(let ((s (format nil "λ~A" 42)))
              (let ((p (cons s nil)))
                (multiple-value-prog1 (values s (car p) s s)
                  (format nil "~A" (car p))
                  (format nil "~A" s))))"#,
        ],
        Ok("\"λ42\"\n".repeat(4).as_str()),
        true,
    );
    // The Lisp renderer has its own mapped polls and temporary strings.
    // Check all aliases after forcing collections through both cleanups.
    let moves = string_moves(&trace);
    assert!(moves >= 3, "{trace}");
}

#[test]
fn scalar_character_access() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/characters.lisp"
    );
    for tier in ["T1", "ssa", "allocated", "T2"] {
        let trace = run(
            &["--tier", tier, "--trace", "--script", FILE, "16"],
            Ok("\"255 955 128512 128512\"\n"),
        );
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        run(
            &["--tier", tier, "--entry", "via-aref", "--script", FILE, "2"],
            Ok("#\\😀\n"),
        );
        run(
            &["--tier", tier, "--entry", "snapshot", "--script", FILE, "1"],
            Ok("#\\β\n"),
        );
        for index in ["-1", "17", "1/2"] {
            let report =
                format!("unhandled TYPE-ERROR: The value {index} is not of type (INTEGER 0 (17))");
            // s390x T1 still reports the fatal error instead of signalling.
            let expected = if cfg!(any(
                target_arch = "x86_64",
                target_arch = "aarch64",
                target_arch = "powerpc64"
            )) {
                report.as_str()
            } else {
                "type error"
            };
            run(&["--tier", tier, "--script", FILE, index], Err(expected));
        }
        run(
            &["--tier", tier, "--eval", r#"(char-code "X")"#],
            Err("type error"),
        );
        run(
            &["--tier", tier, "--eval", "(char :keyword 0)"],
            Err("type error"),
        );
    }
    run(
        &[
            "--trace",
            "--eval",
            r#"(let ((s (format nil "x😀")))
         (cons nil nil) (format nil "~A" s)
         (values (char s 1) #\a #\Space #\Newline #\)))"#,
        ],
        Ok("#\\😀\n#\\a\n#\\Space\n#\\Newline\n#\\)\n"),
    );
}

#[test]
fn native_type_predicates() {
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (form, result) in [
            (
                "(if (listp nil) (if (consp nil) nil (if (atom nil) (symbolp nil))))",
                "T\n",
            ),
            (
                "(if (symbolp t) (if (funcall #'symbolp :a) (null nil)))",
                "T\n",
            ),
            (
                "(if (symbolp \"x\") t (if (characterp 9) t (listp 1)))",
                "NIL\n",
            ),
            (
                "(if (stringp \"abc\") (if (typep \"λ\" 'string) (simple-string-p \"🐈\")))",
                "T\n",
            ),
            ("(if (stringp :x) nil (typep #\\a 'character))", "T\n"),
            (
                "(if (typep nil 'symbol) (if (typep nil 'list) (not (typep nil 'cons))))",
                "T\n",
            ),
            ("(if (typep 2 'atom) (typep t 'null) t)", "NIL\n"),
            ("(simple-vector-p \"x\")", "NIL\n"),
        ] {
            run(&["--tier", tier, "--eval", form], Ok(result));
        }
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let ((x (cons 1 2))) (values (listp x) (consp x) (atom x) (symbolp x) (not x)))",
            ],
            Ok("T\nT\nNIL\nNIL\nNIL\n"),
        );
    }
}

#[test]
fn optimized_result_packets() {
    for (form, expected) in [
        ("(values)", ""),
        ("(if nil (values 1) (values :two 3))", ":TWO\n3\n"),
        ("(values 1 2 3)", "1\n2\n3\n"),
        ("(values 1 2 3 4)", "1\n2\n3\n4\n"),
        (
            r#"(let ((x (format nil "~A" 42)))
              (values x :b x 4 5 6 7 8 9 10 11 12 13 14 x))"#,
            "\"42\"\n:B\n\"42\"\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n\"42\"\n",
        ),
    ] {
        let trace = run(&["--tier", "T2", "--trace", "--eval", form], Ok(expected));
        assert!(trace.contains("deoptimizations=0"));
    }
}

#[test]
fn forward_variable_count() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/packets.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, input, output) in [
            ("main", "0", ""),
            ("main", "5", "6\n5\n:THIRD\n5\n6\n"),
            ("main", "11", ":OUTSIDE\n11\n"),
            ("primary", "0", "NIL\n:DONE\n"),
            ("primary", "5", "6\n:DONE\n"),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", FILE, input],
                Ok(output),
            );
        }
    }
}

// A library allocation can trigger a collection without exiting the
// caller's T2 frame. Request a poll explicitly to exercise deoptimization
// even when the small workload fits entirely in the nursery.
fn check_packet_poll(tier: &str, form: &str, expected: &str) {
    let (_, trace) = checked_with_gc(
        &["--tier", tier, "--trace", "--eval", form],
        Ok(expected),
        true,
    );
    assert!(
        trace.contains("string-moves=") && !trace.contains("string-moves=0 "),
        "{trace}"
    );
    if tier == "T2" {
        assert!(trace.contains("deoptimizations=1 "), "{trace}");
    }
}

#[test]
fn bind_result_packets() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/packets.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, input, output) in [
            ("bind-results", "0", "NIL\nNIL\nNIL\nNIL\nNIL\nNIL\n"),
            ("bind-results", "5", "NIL\n6\n5\n:THIRD\n5\n6\n"),
            ("nested", "0", "30\n"),
            ("nested", "5", "11\n"),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", FILE, input],
                Ok(output),
            );
        }
        for (form, output) in [
            ("(let ((x 2)) (multiple-value-bind () (setf x 7) x))", "7\n"),
            (
                "(+ 1 (multiple-value-bind (x) (values 8 9) (values x 5)))",
                "9\n",
            ),
            (
                "(multiple-value-bind (x y) (values 1 2) (declare (type fixnum x)) (setf x y) (values x y))",
                "2\n2\n",
            ),
        ] {
            run(&["--tier", tier, "--eval", form], Ok(output));
        }
        // Trigger a minor while the tail is on the packet stack, then
        // allocate again after binding it into the caller's frame.
        let form = r#"(multiple-value-bind (a b c d)
                       (multiple-value-prog1 (values 1 2 3 (format nil "~D" 41))
                         (dotimes (i 10000) (format nil "~D" i)))
                       (dotimes (i 10000) (format nil "~D" i))
                       (values a d))"#;
        let trace = run(
            &["--tier", tier, "--trace", "--eval", form],
            Ok("1\n\"41\"\n"),
        );
        assert!(
            trace.contains("string-moves=") && !trace.contains("string-moves=0 "),
            "{trace}"
        );
        if tier == "T2" {
            check_packet_poll(tier, &form.replace("10000", "2"), "1\n\"41\"\n");
        }
    }
    run(
        &[
            "--eval",
            "(let ((x 9)) (multiple-value-bind (x y) (values 1 x) (declare (special x)) (values x y)))",
        ],
        Ok("1\n9\n"),
    );
}

#[test]
fn deopt_with_suspended_packet() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/packets.lisp");
    let trace = run(
        &[
            "--tier",
            "T2",
            "--trace",
            "--entry",
            "recover-saved",
            "--script",
            FILE,
            "1/2",
        ],
        Ok("1/2\n2\n3\n1/2\n"),
    );
    assert!(trace.contains("deoptimizations=1 "));
}

#[test]
fn compiler_names() {
    assert!(run(&["--trace", "--eval", "7"], Ok("7\n")).contains("tier=T1 "));
    for (option, name) in [
        ("t1", "T1"),
        ("template", "T1"),
        ("t2", "T2"),
        ("optimized", "T2"),
    ] {
        let log = run(&["--tier", option, "--trace", "--eval", "7"], Ok("7\n"));
        assert!(log.contains(&format!("tier={name} ")));
    }
}

#[test]
fn concatenate_result_packets() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/packets.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, args, result) in [
            ("gather", &["5"][..], Ok("6\n5\n:THIRD\n5\n6\n5\n")),
            ("gather", &["0"][..], Err("wrong argument count")),
            ("nested-call", &["10"][..], Ok("15\n")),
            ("select-result", &["4"][..], Ok("42\n")),
            ("empty-call", &[][..], Ok(":EMPTY\n:SECOND\n")),
            ("excess", &[][..], Err("wrong argument count")),
        ] {
            let mut cmd = vec!["--tier", tier, "--entry", entry, "--script", FILE];
            cmd.extend_from_slice(args);
            run(&cmd, result);
        }
        let form = r#"(multiple-value-call #'values
                   (values 1 2 3 (format nil "~D" 41))
                   (dotimes (i 10000 (values 6 7)) (format nil "~D" i)))"#;
        let expected = "1\n2\n3\n\"41\"\n6\n7\n";
        let trace = run(&["--tier", tier, "--trace", "--eval", form], Ok(expected));
        assert!(
            trace.contains("string-moves=") && !trace.contains("string-moves=0 "),
            "{trace}"
        );
        if tier == "T2" {
            check_packet_poll(tier, &form.replace("10000", "2"), expected);
        }
        for (form, result) in [
            ("(multiple-value-call #'values)", ""),
            ("(multiple-value-call #'values (values) (values))", ""),
            ("(values (multiple-value-call #'values) 1)", "NIL\n1\n"),
            (
                "(let ((x 0)) (multiple-value-call #'values (values (setf x (+ x 1)) x) (values) (setf x (+ x 1))))",
                "1\n1\n2\n",
            ),
            (
                "(multiple-value-call #'values (values) (values 1 2 3 4 5) (values 6 7 8 9))",
                "1\n2\n3\n4\n5\n6\n7\n8\n9\n",
            ),
        ] {
            run(&["--tier", tier, "--eval", form], Ok(result));
        }
    }
    run(
        &[
            "--eval",
            "(catch 'done (multiple-value-call #'values (values 1 2 3 4) (throw 'done (values 7 8 9 10))))",
        ],
        Ok("7\n8\n9\n10\n"),
    );
}

#[test]
fn select_saved_value_by_runtime_index() {
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (form, expected) in [
            (
                "(values (nth-value 0 (values))
                         (nth-value 2 (values 1 2 3 4))
                         (nth-value 3 (values 1 2 3 4))
                         (nth-value 4 (values 1 2 3 4))
                         (nth-value 4611686018427387903 (values 1)))",
                Ok("NIL\n3\n4\nNIL\nNIL\n"),
            ),
            (
                "(let ((i 3)) (values (nth-value i (values (setf i 0) 2 3 4)) i))",
                Ok("4\n0\n"),
            ),
            (
                r#"(multiple-value-call #'values (values 7 8)
                     (nth-value 3
                       (multiple-value-prog1 (values 1 2 3 (format nil "~D" 5))
                         (dotimes (i 10000) (format nil "~D" i)))))"#,
                Ok("7\n8\n\"5\"\n"),
            ),
            ("(nth-value -1 (values 1 2))", Err("type error")),
            ("(nth-value :bad (values 1 2))", Err("type error")),
        ] {
            run(&["--tier", tier, "--eval", form], expected);
        }
    }
}

#[test]
fn register_list_operations() {
    let log = run(
        &[
            "--tier",
            "T2",
            "--trace",
            "--eval",
            "(let* ((x (cons 1 2)) (y (list x x nil)))
           (values (car x) (cdr x) (car (cdr y)) y (car nil) (cdr nil)))",
        ],
        Ok("1\n2\n(1 . 2)\n((1 . 2) (1 . 2) NIL)\nNIL\nNIL\n"),
    );
    assert!(log.contains("deoptimizations=0 "), "{log}");
    for form in ["(car 42)", "(cdr :bad)"] {
        run(&["--tier", "T2", "--eval", form], Err("type error"));
    }
}

#[test]
fn collect_result_lists() {
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (form, expected) in [
            (
                "(values (multiple-value-list (values)) (multiple-value-call #'list))",
                "NIL\nNIL\n",
            ),
            (
                "(let ((x 0)) (multiple-value-call 'list
                (values (setf x (+ x 1)) nil 3 4)
                (values) (values (setf x (+ x 1)) :six 7)))",
                "(1 NIL 3 4 2 :SIX 7)\n",
            ),
            (
                "(multiple-value-call #'values (values 1 2)
                 (multiple-value-call #'list (values nil 3) (values 4 5))
                 (values 6))",
                "1\n2\n(NIL 3 4 5)\n6\n",
            ),
        ] {
            run(&["--tier", tier, "--eval", form], Ok(expected));
        }
        let form = r#"(multiple-value-list
                 (values (format nil "~D" 10) (cons :x 2) nil (format nil "~D" 20) (list 5)))"#;
        let expected = "(\"10\" (:X . 2) NIL \"20\" (5))\n";
        run(&["--tier", tier, "--eval", form], Ok(expected));
        check_packet_poll(tier, form, expected);
    }
}

#[test]
fn return_values_from_lists() {
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (form, expected) in [
            ("(values-list nil)", Ok("")),
            ("(values-list (list nil))", Ok("NIL\n")),
            (
                "(values-list (multiple-value-list (values 1 nil 3 :four 5)))",
                Ok("1\nNIL\n3\n:FOUR\n5\n"),
            ),
            (
                "(let ((n 0)) (values (values-list (list (setf n (+ n 1)) 2)) n (values-list nil)))",
                Ok("1\n1\nNIL\n"),
            ),
            (
                "(multiple-value-call #'values (values :first)
                 (funcall #'values-list (list 2 nil 4 5)) (values :last))",
                Ok(":FIRST\n2\nNIL\n4\n5\n:LAST\n"),
            ),
            ("(values-list (cons 1 0))", Err("type error")),
            ("(values-list :bad)", Err("type error")),
        ] {
            run(&["--tier", tier, "--eval", form], expected);
        }
    }
}

#[test]
fn spread_apply_arguments() {
    const FILE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/packets.lisp");
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (entry, expected) in [
            ("apply-results", Ok("6\n5\n4\n3\nNIL\n1\n")),
            ("apply-empty", Ok(":EMPTY\n:SECOND\n")),
            ("apply-excess", Err("wrong argument count")),
            ("apply-improper", Err("type error")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", FILE],
                expected,
            );
        }
        for (form, expected) in [
            (
                "(let ((f #'values)) (values (functionp f) (eq f #'values)))",
                Ok("T\nT\n"),
            ),
            (
                "(let ((x 1)) (apply #'values x (setf x (+ x 1)) (values 3 99)
                (values) (list (setf x (+ x 2)) x)))",
                Ok("1\n2\n3\nNIL\n4\n4\n"),
            ),
            (
                "(multiple-value-call #'values (values :start)
                 (funcall #'apply 'list 1 (list 2 nil 4)) (values :end))",
                Ok(":START\n(1 2 NIL 4)\n:END\n"),
            ),
            (
                "(values (apply #'values nil) (apply #'values 2 (list 3)))",
                Ok("NIL\n2\n"),
            ),
            ("(apply #'values nil)", Ok("")),
            ("(apply #'list 1 (cons 2 :bad))", Err("type error")),
            ("(apply #'values)", Err("unhandled PROGRAM-ERROR")),
        ] {
            run(&["--tier", tier, "--eval", form], expected);
        }
    }
    run(
        &[
            "--eval",
            "(catch 'done (apply #'values 1 (throw 'done (values 2 3))))",
        ],
        Ok("2\n3\n"),
    );
}

#[test]
fn stack_arguments() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/stack-arguments.lisp"
    );
    for tier in ["T1", "ssa", "allocated", "T2"] {
        for (name, args, expected) in [
            (
                "seven",
                &["1", "2", "3", "4", "5", "6", "7"][..],
                Ok("7\n1\n2\n3\n4\n5\n6\n"),
            ),
            ("forward", &["9"][..], Ok("7\n9\n2\n3\n4\n5\n6\n")),
            ("scalar", &["9"][..], Ok("18\n")),
            ("spread", &["9"][..], Ok("9\n1\n2\n3\n4\n5\n6\n")),
            ("collect-eight", &["8"][..], Ok("8\n7\n6\n5\n4\n3\n2\n1\n")),
            ("short", &[][..], Err("wrong argument count")),
            ("excess", &[][..], Err("wrong argument count")),
        ] {
            let mut cmd = vec!["--tier", tier, "--entry", name, "--script", FILE];
            cmd.extend_from_slice(args);
            run(&cmd, expected);
        }
    }
}

#[test]
fn packed_arguments() {
    let dir = fixture_dir("wide");
    let script = dir.join("wide.lisp");
    let words = |prefix: &str, start| {
        (start..257)
            .map(|i| format!("{prefix}{i}"))
            .collect::<Vec<_>>()
            .join(" ")
    };
    let args = words("", 0);
    std::fs::write(
        &script,
        format!(
            "(defun wide ({}) (values x256 x255 x127 x6 x0))
             (defun direct () (wide {args}))
             (defun spread () (apply #'wide (list {args})))
             (defun grouped ()
               (multiple-value-call #'wide (values 0 1 2) (values) (values {})))",
            words("x", 0),
            words("", 3),
        ),
    )
    .unwrap();
    for tier in ["T1", "T2"] {
        for entry in ["direct", "spread", "grouped"] {
            run(
                &[
                    "--tier",
                    tier,
                    "--entry",
                    entry,
                    "--script",
                    script.to_str().unwrap(),
                ],
                Ok("256\n255\n127\n6\n0\n"),
            );
        }
    }
    std::fs::remove_file(script).unwrap();
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn sequential_aux_bindings() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/aux-bindings.lisp");
    for tier in ["T1", "T2"] {
        run(
            &["--tier", tier, "--script", script],
            Ok("NIL\n4\n7\n7\n3\n30\n"),
        );
        let trace = run(
            &[
                "--tier", tier, "--trace", "--entry", "recover", "--script", script, "1/2",
            ],
            Ok("3/2\n1\n10\n"),
        );
        if tier == "T2" {
            assert!(trace.contains("deoptimizations=1"));
        }
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let ((x 1)) (declare (special x missing)) (values x missing))",
            ],
            Err("unbound special variable"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let ((x 3)) (declare (special x)) (setf x 8) (values x (+ x 1)))",
            ],
            Ok("8\n9\n"),
        );
    }
}

#[test]
fn optional_parameters() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/optional.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, args: &[&str], expected| {
            let mut options = vec![
                "--tier", tier, "--trace", "--entry", entry, "--script", script,
            ];
            options.extend_from_slice(args);
            run(&options, expected)
        };
        call("main", &[], Err("expects 1 to 3 arguments"));
        call("main", &["5", "7"], Ok("5\n7\nT\n7\nNIL\n12\n"));
        let trace = call("main", &["1/2"], Ok("1/2\n3/2\nNIL\n44\nNIL\n2\n"));
        if tier == "T2" {
            assert!(trace.contains("deoptimizations=1"));
        }
        call(
            "exercise",
            &[],
            Ok("1\nNIL\n1\nNIL\nNIL\nNIL\nT\n2\nNIL\nNIL\n7\nT\n8\nT\n9\n2\n"),
        );
        call("nested", &[], Ok("4\n3\n4\n5\n6\nT\n7\nT\n7\nNIL\n"));
        call("bad-short", &[], Err("wrong argument count"));
        call("bad-long", &[], Err("wrong argument count"));
    }
}

#[test]
fn rest_parameters() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/rest.lisp");
    for tier in ["T1", "T2"] {
        let call = |entry: &str, args: &[&str], expected| {
            let mut options = vec!["--tier", tier, "--entry", entry, "--script", script];
            options.extend_from_slice(args);
            run(&options, expected)
        };
        call(
            "main",
            &[],
            Ok("NIL\n(NIL 1 2 3)\n(1 2 3 4 5 6 7 8)\n(9 NIL 10 11)\n"),
        );
        call("sample", &["1/2"], Ok("1/2\n3/2\nNIL\nNIL\nNIL\n"));
        call(
            "sample",
            &["1", "2", "3", "4", "5", "6", "7"],
            Ok("1\n2\nT\n(3 4 5 6 7)\n3\n"),
        );
        call("nested", &["3"], Ok("3\n(3 3)\nNIL\n"));
    }
}

#[test]
fn keyword_parameters() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/keywords.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        call(
            "main",
            Ok(
                "4\nNIL\n6\nNIL\n10\nNIL\n7\nT\n9\nT\n16\n(:SECOND 9 :X 7 :X 8)\n0\nT\n0\nNIL\n0\n(:X 0)\nNIL\n5\n6\n42\n8\n12\n",
            ),
        );
        let trace = call("fast", Ok("NIL\nT\nNIL\nNIL\n3\nNIL\n0\nT\n4\nT\n1\nT\n"));
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        for entry in ["bad-odd", "bad-key", "bad-allow"] {
            call(entry, Err("wrong argument count"));
        }
    }
}

#[test]
fn nested_source_location() {
    let source = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/source-error.lisp"
    );
    for args in [
        vec!["--script", source],
        vec!["--provider", source, "--script", SUM],
    ] {
        let message = run(&args, Err("Duplicate parameter"));
        assert!(
            message.contains("source-error.lisp:10: in PREVIEW-LOCATION DEFUN DUPLICATE"),
            "{message}"
        );
    }
}

#[test]
fn ordinary_structures() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/structures.lisp"
    );
    let gc = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/structure-gc.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        let trace = call(
            "main",
            Ok("T\nT\nNIL\nNIL\nT\n2\n4\n4\n2\n:RED\n42\n9\n8\n3\nT\n"),
        );
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        call("order-test", Ok("9\n9\n3\n"));
        call("explicit-writer", Ok("T\n0\n0\n"));
        for entry in ["invalid", "invalid-write", "invalid-init"] {
            let trace = call(entry, Err("type error"));
            if tier == "T2" {
                assert!(trace.contains("deoptimizations=1"), "{trace}");
            }
        }
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "collect-structure",
                "--provider",
                script,
                "--script",
                gc,
            ],
            Ok("T\n:SPECIAL\n(42)\nNIL\n"),
        );
    }
}

#[test]
fn uninterned_literals_and_list_tails() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let ((x '#1=#:test) (y '(#1# #:test)))
                (values x y (eq x (car y)) (eq x (car (cdr y))) (symbol-name x)
                        (symbol-package x) (keywordp x)))",
            ],
            Ok("#:TEST\n(#:TEST #:TEST)\nT\nNIL\n\"TEST\"\nNIL\nNIL\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let* ((xs '(1 2 . :end)) (ys (list 3 4))
                     (zs (loop for x in (list nil ys) nconc x)))
                (values (last xs) (last xs 0) (eq xs (last xs 99999999999))
                        (last nil) (eq ys zs)
                        (loop for x in (list nil ys) append x collect :tail)
                        ys
                        (handler-case (last xs -1) (type-error (c) (type-error-datum c)))
                        (handler-case (last 7) (type-error (c) (type-error-datum c)))))",
            ],
            Ok("(2 . :END)\n:END\nT\nNIL\nT\n(:TAIL 3 4 :TAIL)\n(3 4)\n-1\n7\n"),
        );
    }
}

#[test]
fn quoted_cons_graphs() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/literals.lisp"
    );
    for tier in ["T1", "T2"] {
        let trace = run(
            &["--tier", tier, "--trace", "--script", script],
            Ok(concat!(
                "T\nT\nT\nT\nT\nT\n:START\n((A . B) (A . B))\n",
                "(-4611686018427387904 4611686018427387903 #\\Z \"λ\" NIL :OK (A B . C))\n"
            )),
        );
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        run(
            &["--tier", tier, "--eval", "'#1=(42 . #1#)"],
            Err("circular list"),
        );
    }
}

#[test]
fn mixed_literal_graphs() {
    let source = "(let ((v #1=#(#2=(42 . #1#) #2# #1# #() #(:x 99))) (cell '#2#))
                    (values (eq cell (aref v 0)) (eq cell (aref v 1))
                            (eq (cdr cell) v) (eq v (aref v 2))
                            (length (aref v 3)) (aref (aref v 4) 0)
                            (car cell) (aref (car '(#(3 4))) 1)))";
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--eval", source],
            Ok("T\nT\nT\nT\n0\n:X\n42\n4\n"),
        );
    }
}

#[test]
fn initial_contents_errors() {
    for tier in ["T1", "allocated"] {
        for expr in [
            "(make-array 2 :initial-contents '(1))",
            "(make-array 1 :initial-contents #(1 2))",
            "(make-array 1 :element-type '(unsigned-byte 8) :initial-contents '(256))",
            "(make-array 1 :element-type 'character :initial-contents '(1))",
        ] {
            run(&["--tier", tier, "--eval", expr], Err("type error"));
        }
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(make-array 0 :initial-element nil :initial-contents nil)",
            ],
            Err("Conflicting MAKE-ARRAY initializers"),
        );
    }
}

#[test]
fn managed_simple_vectors() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/vectors.lisp");
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        for (entry, expected) in [
            ("main", "T\n4\n0\n:SAME\nT\n0\n0\nNIL\nNIL\nNIL\n"),
            ("order-test", "0\n1\n:NEW\n:NEW\n1\n0\n"),
            ("lengths", "12\n2\n0\n3\nA\n:Y\n"),
        ] {
            let trace = call(entry, Ok(expected));
            assert!(trace.contains("deoptimizations=0"), "{trace}");
        }
        let trace = call("pressure", Ok("T\n:LIVE\n64\n2\n-4294967297\n"));
        if tier == "T2" {
            assert!(!trace.contains("deoptimizations=0"), "{trace}");
        }
        for entry in [
            "bad-index",
            "negative-index",
            "bad-length",
            "bad-target",
            "bad-svref",
        ] {
            let trace = call(entry, Err("type error"));
            if tier == "T2" {
                assert!(trace.contains("deoptimizations=1"), "{trace}");
            }
        }
    }
}

// The runtime retains the working directory components as strings.
// Compare with a control in the same process environment and directory.
fn string_moves(trace: &str) -> usize {
    trace
        .split_once("string-moves=")
        .unwrap()
        .1
        .split_whitespace()
        .next()
        .unwrap()
        .parse()
        .unwrap()
}

#[test]
fn adjustable_vectors() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/adjustable.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        let trace = call(
            "main",
            Ok(concat!(
                "0\n3\n0\n1\nNIL\nT\nT\nNIL\n4\n0\n:C\n3\nNIL\n3\n8\n",
                "T\n:A\n:C\n:D\n3\nNIL\n:OLD\n0\n:NEW\n"
            )),
        );
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        let trace = call("hidden-child", Ok("0\n64\n\"live7\"\n63\n"));
        // The hidden child survives two moves beyond the linked strings.
        let baseline = call("string-control", Ok("NIL\n"));
        assert_eq!(string_moves(&trace), string_moves(&baseline) + 2);
        call("pressure", Ok("T\n:LIVE\nT\n8194\nT\n254\n255\n2\n65537\n"));
        for entry in [
            "bad-fill",
            "bad-set",
            "missing",
            "full",
            "bad-svref",
            "bad-byte",
        ] {
            let trace = call(entry, Err("type error"));
            // SVREF fails a speculative guard in the user body. The
            // assigned library helpers signal their errors directly.
            let exits = usize::from(tier == "T2" && entry == "bad-svref");
            assert!(
                trace.contains(&format!("deoptimizations={exits} ")),
                "{trace}"
            );
        }
    }
}

#[test]
fn displaced_vectors() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/displaced.lisp"
    );
    for tier in ["T1", "T2", "allocated"] {
        let call = |entry: &str, expected| {
            checked_with_gc(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
                true,
            )
        };
        call(
            "main",
            Ok(":FIRST\n:NEW\n:YOUNG\nT\n2\n1\n2\n5\n1\nNIL\n1\n2\nNIL\n:NEW\n:THIRD\n0\n"),
        );
        call("fixnum-store", Ok("-123\n10\n20\n-123\n40\n"));
        call(
            "specialized",
            Ok("254\n42\n1\n1\nT\nT\n#\\λ\n#\\é\n\"aaλéaa\"\n\"λé\"\n"),
        );
        for entry in ["overrun", "outside", "wrong-type"] {
            call(entry, Err("type error"));
        }
    }
}

#[test]
fn mutable_strings() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/mutable-strings.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        let trace = call("main", Ok("#\\z\n\"abλ😀c\"\n\"xz\"\nT\n0\nT\n"));
        // Both mutable strings must survive two moves apiece.
        let baseline = call("string-control", Ok("NIL\n"));
        assert_eq!(string_moves(&trace), string_moves(&baseline) + 4);
        for entry in [
            "bad-element",
            "bad-init",
            "bad-target",
            "bad-index",
            "literal",
            "latin-literal",
            "bmp-literal",
        ] {
            call(entry, Err("type error"));
        }
    }
}

#[test]
fn lexical_closures() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/closures.lisp"
    );
    for tier in ["T1", "allocated"] {
        for (entry, expected) in [
            (
                "main",
                Ok(concat!(
                    "T\n6\n6\n10\n21\n10\n(11 1 10)\n(12 2 4)\n",
                    "(13 1 12)\n37\n30\n17\n17\n107\n10\n23\n"
                )),
            ),
            ("control", Ok("(42 5)\n1\n3\n45\n")),
            ("implicit", Ok("(1 2)\n(8 9)\n")),
            ("expired", Err("invalid control transfer")),
            ("lexical", Ok("17\n")),
            ("callbacks", Ok("(1 3 6)\n6\n6\n")),
            ("iteration", Ok("(3 2 1 0)\n")),
            ("pressure", Ok("11\n19\n")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
            );
        }
    }
}

#[test]
fn generic_sequences() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/generic-sequences.lisp"
    );
    for tier in ["T1", "allocated"] {
        let call = |entry: &str, expected| {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
            )
        };
        call(
            "scans",
            Ok(concat!(
                ":B\n(:B :A)\n:B\n(:B :A)\n2\n1\n2\n2\n2\nNIL\n3\n0\n",
                "(:B 2 1 (1 2 2 3) (#\\a #\\b) \"ab\")\n"
            )),
        );
        call(
            "results",
            Ok(concat!(
                "(11 22)\n(2 1)\n(11 22)\n(2 1)\nNIL\n(2 1 2 1)\n",
                "(21 42)\n\"aλ😀\"\n255\nT\n2\n(7 7)\nNIL\n"
            )),
        );
        call(
            "removals",
            Ok(concat!(
                "(11 22)\n(2 1)\n(13)\n(3 2 1)\n(2 3)\n",
                "((1 . :A) (2 . :B) (1 . :D))\n(:C 3 2 1)\n(1 1)\n(NIL 1 NIL)\n",
                "((2 . :B) (1 . :D))\n((1 . :A) (2 . :B))\n",
                "\"λλa😀\"\n(2 2)\n(T (255 0))\n"
            )),
        );
        // No static reference to COUNT can pull in the library here.
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(funcall (car '(count)) 3 '(2 3 4 3))",
            ],
            Ok("2\n"),
        );
        for entry in ["bad-range", "past-end", "bad-dimension"] {
            call(entry, Err("type error"));
        }
    }
}

#[test]
fn sequence_results() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/sequence-results.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, expected| {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", script,
                ],
                expected,
            )
        };
        call(
            "mapping",
            Ok("T\n2\n12\n13\n7\nNIL\n32\n(10 10)\n\"aλ😀\"\nNIL\n32\n"),
        );
        call(
            "copies",
            Ok("7\n\"aλ😀\"\n255\n17\nT\nT\nT\nT\nT\n(1 2)\n\"ab\"\n(1 2 3)\n\"\"\n0\n"),
        );
        call("capacity", Ok("T\nNIL\n4\n2\n7\n"));
        call("pressure", Ok("40001\n955\n128512\n955\n"));
        for entry in ["bad-size", "bad-character", "bad-octet"] {
            call(entry, Err("type error"));
        }
    }
}

#[test]
fn sequence_scans() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/scans.lisp");
    for tier in ["T1", "T2"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(":B\n2\n2\n6\n1\n8\n2\n-2\nNIL\n2\n1\n#\\a\n2\n3\nNIL\n0\n1\n"),
        );
        run(
            &["--tier", tier, "--entry", "stop-on-nil", "--script", script],
            Ok("NIL\n2\n"),
        );
    }
}

#[test]
fn bootstrap_hash_tables() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/hash-tables.lisp"
    );
    for tier in ["T1", "T2"] {
        let call = |entry: &str, args: &[&str], expected| {
            let mut flags = vec![
                "--tier", tier, "--trace", "--entry", entry, "--script", script,
            ];
            flags.extend_from_slice(args);
            run(&flags, expected)
        };
        call(
            "main",
            &[],
            Ok(concat!(
                "7\nT\n15\n1\nNIL\nT\n:ABSENT\n:ORIGINAL\n",
                "T\nNIL\n0\nT\n0\nT\nNIL\nT\n"
            )),
        );
        call("pressure", &[], Ok("44850\n300\n0\n512\n"));
        call(
            "reuse",
            &[],
            Ok("8\n48\nT\n:GONE\n:GONE\n5\n42\nT\n80\n79\n"),
        );
        call("collisions", &[], Ok("T\n:MISSING\n14\n0\n19\n"));
        call("numeric", &["1/2", "2/4"], Ok(":RATIO\nT\n"));
        call("numeric", &["1/2", "2/3"], Ok(":MISSING\nNIL\n"));
        call("strings", &[], Ok("NIL\nT\n:UNICODE\n:MISSING\n"));
        for entry in ["bad-test", "bad-size"] {
            call(entry, &[], Err("type error"));
        }
    }
}

#[test]
fn packed_octets() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/octets.lisp");
    for tier in ["T1", "T2"] {
        let call = |entry: &str, args: &[&str], expected| {
            let mut options = vec![
                "--tier", tier, "--trace", "--entry", entry, "--script", script,
            ];
            options.extend_from_slice(args);
            run(&options, expected)
        };
        let trace = call(
            "main",
            &[],
            Ok("17\n17\nNIL\nT\nNIL\n255\n128\n0\n0\n255\n128\n255\n0\n"),
        );
        assert!(trace.contains("deoptimizations=0"), "{trace}");
        call("pressure", &[], Ok("17\n254\n65537\n"));
        for (entry, args) in [
            ("bad-value", &["-1"][..]),
            ("bad-value", &["256"]),
            ("bad-value", &["1/2"]),
            ("bad-index", &["17"]),
            ("bad-svref", &[]),
            ("bad-reader", &[]),
            ("bad-field", &[]),
            ("bad-init", &[]),
        ] {
            let trace = call(entry, args, Err("type error"));
            if tier == "T2" {
                assert!(trace.contains("deoptimizations=1"), "{trace}");
            }
        }
    }
}

#[cfg(target_arch = "x86_64")]
#[test]
fn profile_source_loop_completions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-source-trips.lisp"
    );
    let log = run(
        &["--profile", "--script", script],
        Ok(concat!(
            "4\n16\n4\n6\n8\n10\n7\n3\n8192\n7\n4611686018427387867\n51200\n",
            "4611686018427387906\n4611686018427387900\n163\n",
            "3\n-1\n-3\n-60\n-140\n-4611686018427387868\n",
            "-4611686018427387907\n-4611686018427387900\n"
        )),
    );
    let batch = log
        .lines()
        .find(|s| s.starts_with("(:egcl-profile"))
        .unwrap();
    // DO uses a floating bound. Its slow comparison returns an ordering,
    // not the four iterations completed by the induction variable.
    for row in [
        "(1 1 8 25 1 0 (3 1))",
        "(2 1 9 25 1 0 (4 1))",
        "(3 1 6 25 1 0 (3 1))",
        "(4 1 8 25 1 0 (2 1))",  // three trips from seed 3
        "(5 1 8 25 1 0 (3 1))",  // four trips at stride 2
        "(9 1 8 25 0 0)",        // early return bypasses exhaustion
        "(10 1 6 25 1 0 (1 1))", // reversed equality, zero trips
        "(11 1 8 25 1 0 (3 1))", // 64-bit thresholds, four trips
        "(13 1 8 25 1 0 (4 1))", // bignum exit
        "(15 1 8 25 1 0 (2 1))", // two threshold sets in one body
        "(15 1 38 25 1 0 (4 1))",
        "(16 1 8 25 1 0 (3 1))", // increasing through zero
        "(17 1 8 25 1 0 (1 1))", // negative seed, zero trips
        "(18 1 8 25 1 0 (2 1))", // descending through zero
        "(19 1 8 25 1 0 (4 1))", // exactly sixteen decrements
        "(20 1 6 25 1 0 (3 1))", // reversed equality, negative thresholds
        "(21 1 8 25 1 0 (3 1))", // last threshold is the minimum fixnum
        "(22 1 8 25 1 0 (4 1))", // negative bignum exit
        "(24 1 37 25 1 0 (4 1))",
        "(24 1 64 25 1 0 (4 1))",
    ] {
        assert!(batch.contains(row), "{batch}");
    }
    for site in ["(8 1 8 25 1024 0 ", "(12 1 8 25 1024 0 "] {
        let nested = batch.split_once(site).unwrap().1;
        let bins = nested.split_once("))").unwrap().0;
        assert!(bins.contains("(2 ") && bins.contains("(4 "), "{bins}");
        assert!(!bins.contains("(1 ") && !bins.contains("(3 "), "{bins}");
    }
    // Mutation, alternate entry and out-of-range thresholds
    // must not introduce sites even with zero heat.
    assert_eq!(
        batch
            .split(" (")
            .filter(|row| row.split_whitespace().nth(3) == Some("25"))
            .count(),
        22,
        "{batch}"
    );
}

#[cfg(target_arch = "x86_64")]
#[test]
fn profile_inclusive_loop_completions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-inclusive-trips.lisp"
    );
    let log = run(
        &["--profile", "--script", script],
        Ok("16\n9\n18\n4\n2\n11\n2\n8192\n"),
    );
    let batch = log.lines().find(|s| s.starts_with("(:egcl-profile")).unwrap();
    for row in [
        "(1 1 10 14 17 0 (2 2))", // taken branch still means continue
        "(1 1 10 25 1 0 (4 1))", // sixteen trips, one completion
        "(2 1 8 25 1 0 (3 1))",  // floating bound, stride two
        "(3 1 8 25 1 0 (2 1))",  // one descending iteration
        "(4 1 25 25 1 0 (3 1))", // typed fixnum comparison
        "(6 1 8 25 0 0)",        // early return bypasses exhaustion
        "(8 1 10 25 1 0 (1 1))", // zero trips
    ] {
        assert!(batch.contains(row), "{batch}");
    }
    assert!(!batch.contains("(7 1 8 25 "), "{batch}"); // mutated counter
    let nested = batch.split_once("(9 1 8 25 1024 0 ").unwrap().1;
    let bins = nested.split_once("))").unwrap().0;
    assert!(bins.contains("(2 ") && bins.contains("(4 "), "{bins}");
    assert!(!bins.contains("(1 ") && !bins.contains("(3 "), "{bins}");
}

#[test]
fn profile_completed_loops() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-trips.lisp"
    );
    let log = run(&["--profile", "--script", script, "512"], Ok("8192\n"));
    let row = log
        .split_once("(1 1 5 25 1024 0 ")
        .unwrap()
        .1
        .split_once("))")
        .unwrap()
        .0;
    assert!(row.contains("(2 ") && row.contains("(4 "), "{row}");
    assert!(!row.contains("(1 ") && !row.contains("(3 "), "{row}");
    let changed = run(
        &["--profile", "--entry", "mutated", "--script", script, "10"],
        Ok("10\n"),
    );
    assert!(!changed.contains("(3 1 5 25 "), "{changed}");
    assert!(changed.contains("(3 1 11 25 5 0 (2 1))"), "{changed}");
    let log = run(
        &["--profile", "--entry", "boundaries", "--script", script],
        Ok("0\n1\n3\n4\n15\n16\n"),
    );
    let bins: Vec<_> = log
        .split(" 25 1 0 (")
        .skip(1)
        .map(|s| s.as_bytes()[0])
        .collect();
    assert_eq!(bins, b"122334", "{log}");
}

#[cfg(target_arch = "x86_64")]
#[test]
fn indirect_profile_feedback() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-indirect.lisp"
    );
    let hot = run(
        &["--profile", "--script", script, "20000"],
        Ok("200010000\n"),
    );
    assert!(hot.contains(" 29 20000 0 (12884901889 "), "{hot}");
    assert!(hot.contains(":REASON :INDIRECT :TARGETS NIL"), "{hot}");
    assert!(!hot.contains(":INLINE-PATH ("), "{hot}");
}

#[test]
fn native_profile_feedback() {
    let folded = run(&["--profile", "--eval", "(+ 1 2)"], Ok("3\n"));
    assert!(folded.contains(":ARITHMETIC ((3 :CONSTANT 3))"), "{folded}");
    let log = run(&["--profile", "--script", SUM, "20000"], Ok("199990000\n"));
    assert!(log.contains("(:egcl-profile 1 "), "{log}");
    // AArch64 and ppc64le do not verify inline exits yet, so they plan no
    // inlining.
    let inline = |path: &str| {
        if cfg!(any(target_arch = "aarch64", target_arch = "powerpc64")) {
            ":INLINE-PATH NIL :INLINE-BYTES NIL".to_string()
        } else {
            format!(":INLINE-PATH {path} :INLINE-BYTES ")
        }
    };
    assert!(log.contains(&inline("(1 2)")), "{log}");
    assert!(log.contains(" 13 20000 0 (8589934593 "), "{log}");
    assert!(log.contains(" 12 20000 0)"), "{log}");
    assert!(log.contains(" 14 20001 0 "), "{log}");
    assert!(log.contains(" 15 20000 0 (1 "), "{log}");
    assert!(
        log.contains(":REASON :MONOMORPHIC :TARGETS (8589934593)"),
        "{log}"
    );
    assert!(!log.contains("WARNING"), "{log}");
    let cold = run(&["--profile", "--script", SUM, "3"], Ok("3\n"));
    assert!(cold.contains(":REASON :COLD"), "{cold}");
    assert!(log.contains(":GUARDS ((1 :GUARD-ADD))"), "{log}");
    assert!(
        log.contains(":GUARDS NIL :ARITHMETIC ((12 :FIXNUM NIL))"),
        "{log}"
    );
    assert!(!cold.contains(":GUARD-ADD"), "{cold}");
    let chain = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-calls.lisp"
    );
    let hot = run(
        &["--profile", "--script", chain, "20000"],
        Ok("200010000\n"),
    );
    assert!(hot.contains(&inline("(2 3)")), "{hot}");
    let cold = run(&["--profile", "--script", chain, "3"], Ok("6\n"));
    assert!(!cold.contains(":INLINE-PATH ("), "{cold}");
    let array = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-array.lisp"
    );
    let hot = run(&["--profile", "--script", array, "20000"], Ok("5100000\n"));
    assert!(hot.contains(":REASON :MONOMORPHIC :LAYOUT 8"), "{hot}");
    assert!(hot.contains(":GUARD-AREF"), "{hot}");
    let entry = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/profile-entry.lisp"
    );
    let hot = run(&["--profile", "--script", entry, "10000"], Ok("25000\n"));
    assert!(hot.contains(":ENTRY-CHECKS ((0 . 4) (1) (2))"), "{hot}");
    // 10,000 iterations give enough samples for entry guards but
    // fewer than the 1,024 sampled branches needed for grouping.
    assert!(hot.contains(":GROUPED-LOOPS 0 :GROUPED-BYTES NIL"), "{hot}");
    let grouped = run(&["--profile", "--script", entry, "16384"], Ok("40960\n"));
    let size = grouped
        .split_once(":GROUPED-LOOPS 1 :GROUPED-BYTES ")
        .and_then(|(_, rest)| rest.split_whitespace().next())
        .and_then(|n| n.parse::<usize>().ok());
    assert!(size.is_some_and(|n| n > 0), "{grouped}");
    let mixed = run(
        &["--profile", "--entry", "mixed", "--script", entry, "16384"],
        Ok("41728\n"),
    );
    assert!(mixed.contains(":ENTRY-CHECKS ((0 . 4) (1) (2))"), "{mixed}");
    assert!(!mixed.contains(":GROUPED-LOOPS 1"), "{mixed}");
    let cold = run(&["--profile", "--script", entry, "3"], Ok("6\n"));
    assert!(!cold.contains(":GROUPED-LOOPS 1"), "{cold}");
    assert!(!log.contains(":GROUPED-LOOPS 1"), "{log}");
    assert!(!cold.contains(":ENTRY-CHECKS ("), "{cold}");
    run(
        &["--profile", "--tier", "T2", "--script", SUM, "3"],
        Err("requires T1"),
    );
    run(&["--profile", "--script", SUM], Err("expects 1 arguments"));
    run(
        &["--profile", "--eval", "(missing 1)"],
        Err("Undefined function"),
    );
    let control = run(
        &["--profile", "--entry", "catch-wide", "--script", CONTROL],
        Ok("9\n7\n1\n:RAN\n"),
    );
    assert!(!control.contains(":DECLINED"), "{control}");
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/stack-arguments.lisp"
    );
    for (entry, expected) in [
        ("forward", "7\n9\n2\n3\n4\n5\n6\n"),
        ("spread", "9\n1\n2\n3\n4\n5\n6\n"),
        ("collect-eight", "9\n7\n6\n5\n4\n3\n2\n1\n"),
    ] {
        run(
            &["--profile", "--entry", entry, "--script", file, "9"],
            Ok(expected),
        );
    }
}

#[test]
fn assigned_arithmetic() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/assigned.lisp"
    );
    let bytes = |tier| {
        let trace = run(
            &["--tier", tier, "--trace", "--script", FILE, "42"],
            Ok("126\n"),
        );
        trace
            .split_whitespace()
            .find_map(|word| word.strip_prefix("entry-bytes="))
            .unwrap()
            .parse::<usize>()
            .unwrap()
    };
    assert!(bytes("allocated") < bytes("ssa"));
}

#[test]
fn assigned_arithmetic_guard() {
    // The trace counts exits for the whole compilation unit. Give ADD
    // its own unit so a guard in a caller cannot affect the count.
    let dir = fixture_dir("guarded-add");
    let script = dir.join("add.lisp");
    std::fs::write(&script, "(defun add (a b) (+ a b))\n").unwrap();
    for (a, b, value, exits) in [
        ("5", "2", "7\n", 0),
        ("5", "1/2", "11/2\n", 1),
        ("1/2", "5", "11/2\n", 1),
        ("4611686018427387903", "1", "4611686018427387904\n", 1),
    ] {
        let log = run(
            &[
                "--tier",
                "allocated",
                "--trace",
                "--entry",
                "add",
                "--script",
                script.to_str().unwrap(),
                a,
                b,
            ],
            Ok(value),
        );
        assert!(log.contains("guards=1 "), "{log}");
        assert!(log.contains(&format!("deoptimizations={exits} ")), "{log}");
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn osr_collections_follow_the_selected_header() {
    // SUM calls ADD on each iteration. Only stress mode should collect
    // on every such call after the transition.
    for stress in [false, true] {
        let result = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .args(["--tier", "osr", "--trace", "--script", SUM, "100"])
            .env("EGCL_GC_TRACE", "1")
            .env("EGCL_GC_STRESS", if stress { "1" } else { "0" })
            .output()
            .unwrap();
        let log = String::from_utf8(result.stderr).unwrap();
        assert!(result.status.success(), "{log}");
        assert_eq!(result.stdout, b"4950\n");
        assert!(log.contains("osr-visits=3 osr-entries=1 "), "{log}");
        let collections = log.matches("gc trigger ").count();
        assert_eq!(collections >= 100, stress, "{log}");
    }
}

#[test]
fn osr_enters_requested_body_below_initializers() {
    let log = run(
        &[
            "--tier",
            "osr",
            "--trace",
            "--eval",
            "(let ((v (make-array 32 :element-type 'bit :initial-element 0)))
               (dotimes (i 32) (setf (sbit v i) 1))
               (count 1 v))",
        ],
        Ok("32\n"),
    );
    assert!(log.contains("osr-body=MAIN"), "{log}");
    assert!(log.contains("osr-visits=3 osr-entries=1 osr-refusal=None"), "{log}");
}

#[test]
fn forced_loop_entry() {
    let ranged = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/osr-ranged.lisp"
    );
    for (args, result, exits) in [(vec!["10"], "20\n", 0), (vec!["10", "1/2"], "5\n", 8)] {
        let mut cmd = vec![
            "--tier",
            "osr",
            "--trace",
            "--entry",
            "optional-loop",
            "--script",
            ranged,
        ];
        cmd.extend(args);
        let log = run(&cmd, Ok(result));
        assert!(log.contains("osr-refusal=None"), "{log}");
        assert!(log.contains(&format!("deoptimizations={exits} ")), "{log}");
        assert!(
            log.contains(&format!("osr-entries={} ", exits + 1)),
            "{log}"
        );
    }
    let log = run(
        &["--tier", "osr", "--trace", "--script", SUM, "100"],
        Ok("4950\n"),
    );
    assert!(
        log.contains("osr-visits=3 osr-entries=1 osr-refusal=None"),
        "{log}"
    );
    let log = run(
        &[
            "--tier",
            "osr",
            "--trace",
            "--script",
            concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/osr.lisp"),
            "1/2",
        ],
        Ok("5\n"),
    );
    assert!(log.contains("deoptimizations=8 "), "{log}");
    run(
        &["--tier", "osr", "--eval", "(+ 1 2)"],
        Err("OSR requires a natural loop"),
    );
}

#[test]
fn local_dynamic_landings() {
    for tier in ["ssa", "allocated"] {
        run(
            &["--tier", tier, "--entry", "catch-wide", "--script", CONTROL],
            Ok("9\n7\n1\n:RAN\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                r#"(catch 'done (unwind-protect (format nil "~A") (throw 'done 42)))"#,
            ],
            Ok("42\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(catch 11 (catch 12 (throw 11 (values 7 8))))",
            ],
            Ok("7\n8\n"),
        );
    }
}

#[test]
fn lexical_control() {
    for tier in ["ssa", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(block outer (block outer (return-from outer 9)) (return-from outer (values 1 2 3 4)))",
            ],
            Ok("1\n2\n3\n4\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(let ((x 0)) (tagbody (tagbody (go done) unused (setf x 7)) (setf x 8) done) x)",
            ],
            Ok("0\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--eval",
                "(block out (unwind-protect (return-from out 1) (return-from out (values))))",
            ],
            Ok(""),
        );
    }
    let log = run(
        &[
            "--tier",
            "osr",
            "--trace",
            "--script",
            concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/lexical.lisp"),
            "1/2",
            "77",
            "1",
            "1",
        ],
        Ok("3/2\n77\n3\n"),
    );
    assert!(
        log.contains("osr-visits=3 osr-entries=1 osr-refusal=None"),
        "{log}"
    );
    assert!(log.contains("deoptimizations=1 "), "{log}");
}

const CALLABLE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../tests/preview/callable.lisp"
);

#[test]
fn profile_computed_calls() {
    let log = run(
        &["--profile", "--entry", "changing", "--script", CALLABLE],
        Ok("10\n20\n40\nT\n"),
    );
    assert!(log.contains("(:EGCL-DECISIONS "), "{log}");
    assert!(!log.contains(":DECLINED"), "{log}");
}

#[test]
fn computed_calls() {
    for tier in ["T1", "allocated"] {
        for (entry, expected) in [
            ("predicates", Ok("T\nT\nNIL\nNIL\nNIL\n")),
            ("changing", Ok("10\n20\n40\nT\n")),
            ("through-vector", Ok(":B\n:A\n")),
            ("many", Ok(":A\n8\n:B\n")),
            ("packed", Ok(":A\n300\n299\n")),
            ("producers", Ok(":B\n:A\n")),
            ("named-spread", Ok("42\n8\n8\n1\n")),
            ("bad", Err("type error")),
        ] {
            run(
                &[
                    "--tier", tier, "--trace", "--entry", entry, "--script", CALLABLE,
                ],
                expected,
            );
        }
        run(
            &[
                "--tier", tier, "--entry", "spread", "--script", CALLABLE, "256",
            ],
            Ok("42\n256\n256\n1\n"),
        );
        run(
            &[
                "--tier", tier, "--entry", "across", "--script", CALLABLE, "17",
            ],
            Ok("42\n17\n"),
        );
    }
}

#[test]
fn symbol_designators() {
    const FILE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/designators.lisp"
    );
    for tier in ["T1", "allocated"] {
        for (entry, expected) in [
            ("main", Ok("2\n1\n4\n3\n6\n5\nNIL\n")),
            ("packages", Ok("3\n4\n")),
            ("argument-exit", Ok(":EVALUATED\n")),
            (
                "primitives",
                Ok("T\nT\n:OK\n(1 2 3)\n(4 . 5)\n(:A :B)\nNIL\nNIL\n(1 2 3 4 5)\n"),
            ),
            ("arithmetic", Ok("0\n-7\n36\n35\n(42)\n7\n")),
            ("non-function", Err("type error")),
            ("unknown", Err("UNDEFINED-FUNCTION: Undefined function MISSING")),
            ("nil-target", Err("UNDEFINED-FUNCTION: Undefined function NIL")),
            ("wrong-count", Err("PROGRAM-ERROR: Invalid number of arguments")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", FILE],
                expected,
            );
        }
        for (n, expected) in [("256", "255\n249\n0\nNIL\n"), ("257", "256\n250\n0\nNIL\n")] {
            run(
                &["--tier", tier, "--entry", "overflow", "--script", FILE, n],
                Ok(expected),
            );
        }
    }
}

#[test]
fn indexed_store_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = concat!(
        "(T SIMPLE-STRING)\nSIMPLE-STRING\n(T CHARACTER)\n(-1 (INTEGER 0 (1)))\n",
        "(256 (UNSIGNED-BYTE 8) 3)\nBIT\nSIMPLE-VECTOR\n(:BAD ARRAY)\n",
        "(#\\a 42 1 #\\b #\\b)\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "store-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn array_read_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = concat!(
        "(T ARRAY 2)\n",
        "((-1 (INTEGER 0 (2))) 30 40 (2 (INTEGER 0 (2))))\n",
        "T\n(T STRING)\n(T (INTEGER 0 (1)))\n(INTEGER 0 (2))\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "array-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn float_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    // Fixnum overflow and rational parts beyond fixnums are exact bignums.
    let expected = concat!(
        "(+ T T)\n-\n*\n(/ T)\n/\n4611686018427387904\n(:BAD RATIONAL)\n(T RATIONAL)\n",
        "4611686018427387905\n6917529027641081859\n(* * *)\nT\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "float-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn sign_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = "(T REAL)\n(T REAL)\n(T NUMBER)\n(T NUMBER)\n(T NUMBER)\n(T T T T T)\n";
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "sign-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn comparison_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = "(T REAL)\n(:BAD REAL)\n(8 T)\nT\nREAL\nNUMBER\nNUMBER\n1/2\n2\n";
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "comparison-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn arithmetic_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = concat!(
        "(T NUMBER)\nT\n(:BAD NUMBER)\n(2 T)\n",
        // Fixnum overflow yields the exact bignum.
        "4611686018427387904\n-4611686018427387905\n",
        "9223372036854775806\n5/2\n7\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "arithmetic-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn division_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = "(/ (3 0))\n(0)\n(12 3 0)\nTRUNCATE\n(FLOOR (5/2 0))\nCEILING\nROUND\nMOD\nREM\n/\nTRUNCATE\n(:BAD NUMBER)\n(:BAD REAL)\n2\n";
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "division-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn svref_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = concat!(
        "(T SIMPLE-VECTOR 2)\n",
        "((-1 (INTEGER 0 (1))) 42 (1 (INTEGER 0 (1))) (:BAD (INTEGER 0 (1))))\n",
        "(INTEGER 0 (0))\nT\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "svref-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn character_conversion_conditions() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    let expected = concat!(
        "(T CHARACTER 1)\n",
        "((-1 (INTEGER 0 1114111)) (1114112 (INTEGER 0 1114111)) (:BAD (INTEGER 0 1114111)))\n",
        "17\n(0 NIL NIL 1114111)\n",
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "character-failures",
                "--script",
                script,
            ],
            Ok(expected),
            true,
        );
    }
}

#[test]
fn primitive_list_failures_signal_before_cleanup() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    for tier in ["T1", "allocated"] {
        checked_with_gc(
            &[
                "--tier",
                tier,
                "--entry",
                "list-failures",
                "--script",
                script,
            ],
            Ok("(42 LIST)\n(T LIST (:CLEANUP T) 1)\n:BAD\n:INVALID\n(NIL NIL 1 2)\n"),
            true,
        );
    }
}

#[test]
fn condition_clusters_and_transfers() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/conditions.lisp"
    );
    for tier in ["T1", "allocated"] {
        for (entry, expected) in [
            ("main", Ok("(7 3 2 1)\nT\nNIL\nT\nNIL\n")),
            (
                "transfer",
                Ok("(42 (1))\n(3 2)\n(NIL T \"bad ~A\" (17))\nNIL\n"),
            ),
            ("unhandled", Err("unhandled CHILD-TROUBLE: Code 55")),
            ("report-writes", Err("unhandled MULTI-WRITE: Code 19!")),
            (
                "simple-report",
                Err("unhandled SIMPLE-ERROR: Bad RESULT at 34"),
            ),
            ("handler-pressure", Ok("601\nNIL\n601\n")),
            (
                "compound-handlers",
                Ok("(:EITHER :OUTER :EITHER :PREDICATE :OUTER)\n1\n42\n"),
            ),
            ("replaced", Ok("8\n")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
            );
        }
    }
}

#[test]
fn unix_namestring_primitives() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--eval",
                r#"(let ((s (make-string-output-stream)) (word (copy-seq "ÆBΣZ")))
                     (values (string-downcase word :start 1 :end 3) word
                             (string-downcase :ASDF) (char-downcase #\Λ)
                             (eq word (princ word s)) (princ #\/ s)
                             (get-output-stream-string s)))"#,
            ],
            Ok("\"ÆbσZ\"\n\"ÆBΣZ\"\n\"asdf\"\n#\\λ\nT\n#\\/\n\"ÆBΣZ/\"\n"),
        );
    }
}

#[test]
fn string_output_streams() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/output.lisp");
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(concat!(
                "T\n\"a:b\"\n\"λ\"\nT\n#\\x\n#\\!\nNIL\n\"λλ!17\"\n\"\"\n",
                "NIL\n\"5-:OK\"\n\"123456789\"\n\"n=7\"\n"
            )),
        );
        let trace = run(
            &[
                "--tier", tier, "--trace", "--entry", "pressure", "--script", script,
            ],
            Ok("1000\n#\\λ\n#\\λ\n\"again\"\n"),
        );
        assert!(
            trace.contains("string-moves=") && !trace.contains("string-moves=0 "),
            "{trace}"
        );
    }
}

#[test]
fn ordered_initializers() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--provider",
                concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/../tests/preview/initializers.lisp"
                ),
                "--script",
                concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/../tests/preview/initialize.lisp"
                ),
            ],
            Ok(
                "(21 22 21 (4 3) NIL)\n(3)\nNIL\nNIL\n\"INIT-SOURCE\"\n(13 12 11)\n14\n16\n14\n(1)\n2\n(1)\n",
            ),
        );
    }
}

#[test]
fn symbol_properties() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--script",
                concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/plists.lisp"),
            ],
            Ok("T\n(4 3 2 1)\nNIL\nNIL\n1\nNIL\nT\n3\nNIL\n42\nT\nT\n(12)\n"),
        );
    }
}

#[test]
fn debugger_hook_batch_fallback() {
    for tier in ["T1", "allocated"] {
        for (form, report) in [
            (
                r#"(let ((*debugger-hook* (lambda (c hook) 42))) (error "original"))"#,
                "unhandled SIMPLE-ERROR: original",
            ),
            (
                r#"(let ((*debugger-hook* (lambda (c hook) (error "inner")))) (error "outer"))"#,
                "unhandled SIMPLE-ERROR: inner",
            ),
            (
                r#"(let ((*debugger-hook* (lambda (c hook) (error "intercepted")))) (break "stop"))"#,
                "Debugger invoked on SIMPLE-CONDITION: stop",
            ),
        ] {
            run(&["--tier", tier, "--eval", form], Err(report));
        }
    }
}

#[test]
fn restart_transfer_and_correctable_places() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/restarts.lisp"
    );
    let expected = concat!(
        "(42 T 42 ((T T NIL) (T T NIL)))\n",
        "(NIL T NIL 17)\n\"kept42\"\n(NIL 3 2)\n((1 42) 5 (:AGAIN :BAD))\n(8 T 10)\n(FIX NIL T)\n",
        "(NIL T)\n42\n:EXPIRED\n(11 12 (13 NIL) NIL NIL)\n-1\n",
    );
    for tier in ["T1", "allocated"] {
        run(&["--tier", tier, "--script", script], Ok(expected));
    }
}

#[test]
fn compound_iteration() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/loop.lisp");
    let reference = concat!(
        "(((1 10) (2 1) (3 2)) 13 1 9 0 2 (0 1 3) 2 (2 3 4) 2 3 ",
        "(:ITEM :ITEM :ITEM) (1 2) (1 5) (1 11 2 12) 3 33 2 2 2)\n",
    );
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(&reference.repeat(2)),
        );
    }
}

#[test]
fn list_iteration() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--script",
                concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/../tests/preview/list-loop.lisp"
                ),
            ],
            Ok("(2 1 (2 1) (3) NIL)\n(2 1 (2 1) (3) NIL)\n"),
        );
    }
}

#[test]
fn symbol_iteration() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/symbol-loop.lisp"
    );
    let visit = r#"(NIL 1 ("A" "AA" "AB" "B" "MASKED" "Λ") ("AA" "B") T :FOUND)"#;
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(&format!("{visit}\n{visit}\nT\nT\n2\nNIL\nT\nT\nNIL\n")),
        );
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "remove-current",
                "--script",
                script,
            ],
            Ok("90\nNIL\nT\n"),
        );
    }
}

#[test]
fn bootstrap_random() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/random.lisp");
    let batch = "(0 2 19 530178 693394082144822115 2066289913028223614)\n";
    for tier in ["T1", "allocated"] {
        run(&["--tier", tier, "--script", script], Ok(&batch.repeat(2)));
    }
}

#[test]
fn lexical_function_bindings() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/local-functions.lisp"
    );
    for tier in ["T1", "allocated"] {
        let trace = run(
            &["--tier", tier, "--trace", "--script", script],
            Ok(concat!(
                "(3 9 T)\n(3 9 T)\n\"keep7\"\n(5 :DONE)\n(7 :DONE)\n(12 13 13)\n6\n5\n",
                "((2 1 2) (9 8 2))\n:HIT\n1\nNIL\n(:OTHER (MEMBER NIL :OK T))\n"
            )),
        );
        assert!(trace.contains("deoptimizations=0 "), "{trace}");
        // The condition wrapper also moves strings. Compare identical
        // pressure with and without a string in the captured binding.
        let moves = |n: &str, expected: &str| {
            let trace = run(
                &[
                    "--tier",
                    tier,
                    "--trace",
                    "--entry",
                    "captured-string",
                    "--script",
                    script,
                    n,
                ],
                Ok(expected),
            );
            assert!(trace.contains("deoptimizations=0 "), "{trace}");
            string_moves(&trace)
        };
        assert_eq!(moves("1", "\"kkkkk\"\n"), moves("0", "NIL\n") + 2);
    }
}

#[test]
fn reconcile_packages_and_sequences() {
    let root = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/");
    let factory = concat!(
        r#"((T T T T T :INTERNAL NIL T T T NIL ("Declared") "Created" "Callable" 42 NIL (NIL) T T NIL NIL) "#,
        "(:NAME NIL :USE NIL NIL NIL NIL))\n",
    );
    let difference =
        r#"(("OLD") ("A" "OLD" "B") ((2 :B)) "aaλa" T ((2 :B)) (3) ((3 :C)) ("OLD") NIL T)"#;
    for tier in ["T1", "allocated"] {
        let check = |name: &str, output: &str| {
            run(
                &["--tier", tier, "--script", &format!("{root}{name}.lisp")],
                Ok(output),
            )
        };
        check(
            "difference",
            &format!("{difference}\n{difference}\n(1 2)\n(2 3)\n"),
        );
        check("package-creation", &factory.repeat(2));
        let stderr = check("warning", "(NIL T)\n(NIL T)\nNIL\n:REJECTED\n");
        assert!(!stderr.contains("Hidden"));
        assert_eq!(stderr.matches("WARNING: Count 42").count(), 1);
    }
}

#[test]
fn sequence_sort_and_copy() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/sorting.lisp");
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(concat!(
                "1\n2\nNIL\n1\n((\"a\" 3) (\"b\" 2) (\"c\" 1))\n",
                "(\"a\" \"b\" \"z\")\n\"z\"\nNIL\n(1 2 3)\nT\nNIL\n(A . :END)\n(1 2 . :END)\nNIL\nNIL\n"
            )),
        );
    }
}

#[test]
fn generalized_places() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/places.lisp");
    let expected = "(10 (:PLACE :ITEM) (11 12) (:RHS :RECEIVER :PLACE :ITEM) 11 12)";
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(&format!(
                "{expected}\n{expected}\n1\n(30 40)\n(30 . 40)\n5\n0\n"
            )),
        );
        run(
            &["--tier", tier, "--entry", "writers", "--script", script],
            Ok("(7 . 5)\n(7 . 5)\n"),
        );
    }
}

#[test]
fn top_level_actions_and_read_time_values() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/top-forms.lisp"
    );
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok("(:READ :COMPILE :BOTH)\n:FIRST\n(:LAST :SECOND :FIRST :LOAD :BOTH)\n(1)\n"),
        );
    }
}

fn asdf_prefix_probe(name: &str, boundary: &str, probe: &str, expected: &str) {
    let (prefix, _) = include_str!("../../lisp/asdf.lisp")
        .split_once(boundary)
        .unwrap();
    let dir = fixture_dir(name);
    let script = dir.join(format!("{name}.lisp"));
    std::fs::write(&script, format!("{prefix}\n{probe}")).unwrap();
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script.to_str().unwrap()],
            Ok(expected),
        );
    }
    std::fs::remove_file(script).unwrap();
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn asdf_with_upgradability() {
    asdf_prefix_probe(
        "upgrade",
        ";;; Magic debugging help",
        include_str!("../../tests/asdf/upgrade.lisp"),
        "(:DEFINITION 1)\n(:DEFINITION 1)\n(:EMPTY 1)\n(:KEY 1)\n(NIL 1)\n(:READY 1)\nNIL\n1\n",
    );
}

#[test]
fn asdf_character_hierarchy() {
    let source = include_str!("../../lisp/asdf.lisp");
    let start = source.find(";;; Characters").unwrap();
    let end = source.find(";;; Strings").unwrap();
    let definitions = &source[start..end];
    let probe = include_str!("../../tests/asdf/characters.lisp");
    // EGCL includes Latin-1 in BASE-CHAR even on a 7-bit BASE-CHAR host.
    let prefix = "(0 0 1 0 1 1 T T NIL T NIL (T T) (NIL T) 2 BASE-CHAR 1 T :READ-FEATURE :READER";
    asdf_prefix_probe(
        "characters",
        ";;; Magic debugging help",
        &format!("{definitions}\n{probe}"),
        &format!(
            "{prefix} :COMPILE :PRESENT)\n{prefix} :LOAD :PRESENT)\n((:KEY :PLACE :ITEM) T T)\n(1 3)\n"
        ),
    );
}

#[test]
fn asdf_appendf() {
    // LOAD-UIOP-DEBUG-UTILITY still requires a native reader. Run the
    // original APPENDF definition under the actual WITH-UPGRADABILITY.
    let source = include_str!("../../lisp/asdf.lisp");
    let start = source.find("  (define-modify-macro appendf ").unwrap();
    let end = source.find("  (defun length=n-p ").unwrap();
    let definition = &source[start..end];
    let probe = include_str!("../../tests/asdf/appendf.lisp");
    let result = "((:SECOND :FIRST :PLACE) (1 2 3 4) T 11 13 (13 :A :B :C) (13 :A :B :C))";
    asdf_prefix_probe(
        "appendf",
        ";;; Magic debugging help",
        &format!("(with-upgradability ()\n{definition})\n{probe}"),
        &format!("{result}\n{result}\n(1 2)\n(1 2)\n"),
    );
}

#[test]
fn composed_accessors() {
    // Build the argument from the inside out. A single wrong CAR/CDR
    // step takes the empty branch instead of reaching the leaf.
    let mut forms = vec![];
    for depth in 2..=4 {
        for bits in 0..(1 << depth) {
            let mut path = String::new();
            let mut tree = "41".to_string();
            for index in 0..depth {
                if bits & (1 << index) == 0 {
                    path.push('a');
                    tree = format!("(cons {tree} nil)");
                } else {
                    path.push('d');
                    tree = format!("(cons nil {tree})");
                }
            }
            forms.push(format!(
                "(let ((x {tree})) (setf (c{path}r x) (+ (c{path}r x) 1)) (funcall 'c{path}r x))"
            ));
        }
    }
    let expression = format!("(values {})", forms.join(" "));
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--eval", &expression],
            Ok(&"42\n".repeat(28)),
        );
    }
}

#[test]
fn asdf_list_utilities() {
    let source = include_str!("../../lisp/asdf.lisp");
    let start = source.find(";;; List manipulation\n").unwrap();
    let end = start + source[start..].find(";;; Sequences\n").unwrap();
    let lists = &source[start..end];
    let probe = include_str!("../../tests/asdf/list-utils.lisp");
    asdf_prefix_probe(
        "lists",
        ";;; Magic debugging help",
        &format!("{lists}\n{probe}"),
        &"(T T NIL NIL NIL :NEGATIVE (:ITEM) (:B 2) (:B 2))\n".repeat(2),
    );
}

#[test]
fn unbounded_integer_intervals() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/intervals.lisp"
    );
    let expected = concat!(
        "((T NIL T NIL T NIL NIL) (T T NIL NIL T NIL NIL) ",
        "(T T NIL T T NIL NIL) (NIL NIL NIL NIL NIL NIL NIL))\n",
    );
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", script],
            Ok(&expected.repeat(2)),
        );
    }
}

#[test]
fn asdf_substring_search() {
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--script",
                concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/search.lisp"),
            ],
            Ok("\"result\"\n(T T T T NIL NIL NIL T T T)\n3\n1\n3\n1\n1\n1\n1\n1\n2\nNIL\nNIL\n"),
        );
    }
    asdf_prefix_probe(
        "frob",
        ";;;; General Purpose Utilities for ASDF",
        include_str!("../../tests/asdf/frob.lisp"),
        &"(\"a*a*\" \"\" T \"!abc!abc\")\n".repeat(2),
    );
}

#[test]
fn asdf_package_definition() {
    let source = include_str!("../../lisp/asdf.lisp");
    let (prefix, _) = source
        .split_once(";;; ensure-package, define-package")
        .unwrap();
    let probe = include_str!("../../tests/asdf/definition.lisp");
    let (dependencies, _) = probe.split_once("(defpackage :pd (").unwrap();
    let reference = concat!(
        r#"(DEFPACKAGE "PD" (:NICKNAMES "PROBE") (:USE "PD-SOURCE") (:SHADOW "PRIVATE") "#,
        r#"(:SHADOWING-IMPORT-FROM "PD-ORIGIN" "SHARED") (:IMPORT-FROM "PD-ORIGIN" "BLUE" "RED") "#,
        r#"(:EXPORT "A" "PRIVATE" "Z") (:INTERN "INTERNAL"))"#,
    );
    let dir = fixture_dir("asdf-definition");
    let script = dir.join("definition.lisp");
    for tier in ["T1", "allocated"] {
        let args = ["--tier", tier, "--script", script.to_str().unwrap()];
        std::fs::write(&script, format!("{prefix}\n{probe}")).unwrap();
        let (out, _) = checked_output(&args, Ok(&format!("{reference}\n{reference}\nNIL\n")));
        // Read the native result in a new world with only its dependencies.
        let native = out.lines().nth(1).unwrap();
        std::fs::write(
            &script,
            format!(
                r#"{dependencies}
{native}
(defun main ()
  (values (eq (find-package :pd) (find-package :probe))
          (eq (find-symbol "SHARED" :pd) 'pd-origin:shared)
          (eq (find-symbol "BLUE" :pd) 'pd-origin:blue)
          (nth-value 1 (find-symbol "SOURCE" :pd))
          (nth-value 1 (find-symbol "PRIVATE" :pd))
          (nth-value 1 (find-symbol "INTERNAL" :pd))
          (length (package-shadowing-symbols :pd))))"#
            ),
        )
        .unwrap();
        run(&args, Ok("T\nT\nT\n:INHERITED\n:EXTERNAL\n:INTERNAL\n2\n"));
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn asdf_package_lookup() {
    // Link the complete EVAL-WHEN ending with NOTE-PACKAGE-FISHINESS.
    let source =
        std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../lisp/asdf.lisp")).unwrap();
    let (prefix, _) = source
        .split_once(
            "(eval-when (:load-toplevel :compile-toplevel :execute)\n  #+(or clisp clozure)\n  (defun get-setf-function-symbol ",
        )
        .unwrap();
    let dir = fixture_dir("asdf-condition");
    let provider = dir.join("provider.lisp");
    // Reading the probe interns its local variable names in CL-USER.
    // Keep it out of the provider used for first-INTERN assertions.
    std::fs::write(&provider, prefix).unwrap();
    // Include the complete EVAL-WHEN ending with RENAME-PACKAGE-AWAY.
    let dummy = dir.join("dummy.lisp");
    let (through_names, _) = source
        .split_once(";;; Communicable representation")
        .unwrap();
    let checks = include_str!("../../tests/asdf/dummy.lisp");
    std::fs::write(&dummy, format!("{through_names}\n{checks}")).unwrap();
    // Close the surrounding EVAL-WHEN after ENSURE-EXPORT.
    let imports = dir.join("imports.lisp");
    let (through_exports, _) = source
        .split_once("  #+package-local-nicknames\n  (defun install-package-local-nicknames ")
        .unwrap();
    let checks = include_str!("../../tests/asdf/imports.lisp");
    std::fs::write(&imports, format!("{through_exports})\n{checks}")).unwrap();
    let reexport = dir.join("reexport.lisp");
    let (through_reexport, _) = source.split_once(";;;; compatfmt:").unwrap();
    let checks = include_str!("../../tests/asdf/reexport.lisp");
    std::fs::write(&reexport, format!("{through_reexport}\n{checks}")).unwrap();
    let parser = dir.join("parser.lisp");
    let (through_parser, _) = source.split_once("(defmacro define-package ").unwrap();
    let checks = include_str!("../../tests/asdf/parser.lisp");
    std::fs::write(&parser, format!("{through_parser}\n{checks}")).unwrap();
    let ensure = dir.join("ensure.lisp");
    let (through_ensure, _) = source.split_once("(eval-when (:load-toplevel :compile-toplevel :execute)\n  (defun parse-define-package-form ").unwrap();
    let checks = include_str!("../../tests/asdf/ensure.lisp");
    std::fs::write(&ensure, format!("{through_ensure}\n{checks}")).unwrap();
    let fish = dir.join("fishiness.lisp");
    let checks = include_str!("../../tests/asdf/fishiness.lisp");
    std::fs::write(&fish, format!("{prefix}\n{checks}")).unwrap();
    let reify = dir.join("reify.lisp");
    let checks = include_str!("../../tests/asdf/reify.lisp");
    std::fs::write(&reify, format!("{prefix}\n{checks}")).unwrap();
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--script", reexport.to_str().unwrap()],
            Ok("T\nT\nT\n:EXTERNAL\n:EXTERNAL\n"),
        );
        run(
            &["--tier", tier, "--script", parser.to_str().unwrap()],
            Ok(&include_str!("../../tests/asdf/parser.expected").repeat(2)),
        );
        let reference = r#"((T "First" :INTERNAL :EXTERNAL :INHERITED) T NIL T "Second" T :INTERNAL T :EXTERNAL NIL NIL)"#;
        run(
            &["--tier", tier, "--script", ensure.to_str().unwrap()],
            Ok(&format!("{reference}\n{reference}\n")),
        );
        run(
            &["--tier", tier, "--script", imports.to_str().unwrap()],
            Ok(&"(T T T T T T T :INTERNAL NIL T :CONFLICT)\n".repeat(2)),
        );
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "check-fishy",
                "--script",
                fish.to_str().unwrap(),
            ],
            Ok("(:HOST T)\n(T)\n((:NATIVE 42) T)\nNIL\n((:NATIVE 42) T)\nNIL\n"),
        );
        run(
            &["--tier", tier, "--script", dummy.to_str().unwrap()],
            Ok(concat!(
                "(T T T T T T)\n(T T T T T T)\n",
                "(1 NIL NIL NIL NIL NIL T T T T)\n(1 NIL NIL NIL NIL NIL T T T T)\n",
                "(T :INTERNAL T :EXTERNAL T NIL)\n(T :INTERNAL T :EXTERNAL T NIL)\n",
                "(:INHERITED T T (NIL NIL NIL NIL) :INHERITED)\n",
                "(:INHERITED T T (NIL NIL NIL NIL) :INHERITED)\n",
                "(:INHERITED T NIL NIL T NIL NIL NIL NIL NIL NIL T T T)\n",
                "(:INHERITED T NIL NIL T NIL NIL NIL NIL NIL NIL T T T)\n",
                "(:INHERITED T NIL NIL T NIL NIL NIL NIL NIL NIL NIL NIL T)\n",
                "(:INHERITED T NIL NIL T NIL NIL NIL NIL NIL NIL NIL NIL T)\n",
                "(\"EDGE-PROVIDER\" \"EDGE-LEFT\" \"EDGE-RIGHT\")\n",
                "(\"EDGE-PROVIDER\" \"EDGE-LEFT\" \"EDGE-RIGHT\")\n",
                "(\"BUSY-2\" T NIL NIL T T T NIL)\n",
                "(\"BUSY-2\" T NIL NIL T T T NIL)\n",
            )),
        );
        // The first list comes from a macro executing the host helpers.
        // The second exercises the same supplied UIOP definitions natively.
        let reference = "(\"COMMON-LISP\" T T T \"REIFICATION-RESULTS\" T T T \"NEW\" NIL NIL)\n";
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "round-trip",
                "--script",
                reify.to_str().unwrap(),
            ],
            Ok(&reference.repeat(2)),
        );
        run(
            &[
                "--tier",
                tier,
                "--provider",
                provider.to_str().unwrap(),
                "--eval",
                "(error 'uiop/package::no-such-package-error :datum :missing)",
            ],
            Err("unhandled UIOP/PACKAGE::NO-SUCH-PACKAGE-ERROR: No package named MISSING"),
        );
        run(
            &[
                "--tier",
                tier,
                "--provider",
                provider.to_str().unwrap(),
                "--eval",
                "(uiop/package::package-designator (make-condition 'uiop/package::no-such-package-error :datum :missing))",
            ],
            Ok(":MISSING\n"),
        );
        run(
            &[
                "--tier",
                tier,
                "--provider",
                provider.to_str().unwrap(),
                "--script",
                concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/asdf/lookup.lisp"),
            ],
            Ok(
                "\"UIOP/PACKAGE\"\nNIL\n:MISSING\n(CAR :INHERITED)\n(NIL :EXTERNAL)\n(NIL NIL)\n(FRESH NIL)\n(FRESH :INTERNAL)\n42\n",
            ),
        );
        run(
            &[
                "--tier",
                tier,
                "--provider",
                provider.to_str().unwrap(),
                "--entry",
                "changes",
                "--script",
                concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/asdf/lookup.lisp"),
            ],
            Ok(
                "NIL\n\"MOVABLE\"\nT\nT\nT\n:EXTERNAL\nT\nNIL\nT\nT\nT\n(#:MOVABLE :INTERNAL)\nNIL\n(NIL NIL)\n",
            ),
        );
    }
    std::fs::remove_file(reexport).unwrap();
    std::fs::remove_file(parser).unwrap();
    std::fs::remove_file(ensure).unwrap();
    std::fs::remove_file(imports).unwrap();
    std::fs::remove_file(dummy).unwrap();
    std::fs::remove_file(fish).unwrap();
    std::fs::remove_file(reify).unwrap();
    std::fs::remove_file(provider).unwrap();
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn condition_precedence_and_slots() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/condition-inheritance.lisp"
    );
    for tier in ["T1", "allocated"] {
        // One default argument initializes both A and B. The two slots
        // share a value even if constructing it has side effects.
        for (entry, expected) in [
            (
                "main",
                Ok("20\n20\n1\n1\n35\nNIL\nNIL\n7\n1\nNIL\nNIL\nT\n13\n13\nT\nNIL\n35\nT\nT\n"),
            ),
            ("inherited-report", Err("unhandled DIAMOND: right 20")),
            (
                "unbound-slots",
                Ok("(T OPTIONAL)\n(T OPTIONAL)\n(T ITEM)\n(42)\nNIL\n"),
            ),
            ("dynamic-report", Err("Debugger invoked on DERIVED-DEFAULT: 8 at 10")),
            ("pressure", Ok("(999)\n")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
            );
        }
    }
    run(
        &[
            "--script",
            concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../tests/preview/condition-conflict.lisp"
            ),
        ],
        Err("Inconsistent class precedence"),
    );
}

#[test]
fn standard_method_combination() {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/generic.lisp");
    for tier in ["T1", "allocated"] {
        for (entry, expected) in [
            ("main", Ok("11\n12\n0\n4\n5\n2\n1\n3\n")),
            ("combination", Ok("(42 NIL)\n(8 4 3 5 6 1 2 7)\n")),
            ("continuations", Ok("41\n(14 99)\n(14 99)\n")),
            ("changed", Err("Changed applicable methods")),
            ("missing", Err("No applicable method for REDIRECT")),
            ("one-primary", Ok("42\nNIL\n:YES\n")),
            ("wrong-key", Err("Unknown method keyword")),
            ("wrong-specializer", Err("No applicable method for SINGLE")),
            ("no-next", Err("There is no next method for")),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                expected,
            );
        }
    }
}

#[test]
fn replace_method_across_files() {
    let provider = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/preview/generic.lisp");
    let user = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/generic-user.lisp"
    );
    for tier in ["T1", "allocated"] {
        run(
            &[
                "--tier",
                tier,
                "--entry",
                "consumer",
                "--provider",
                provider,
                "--script",
                user,
            ],
            Ok("100\n12\n"),
        );
    }
}

#[test]
fn independent_package_indexes() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/packages.lisp"
    );
    run(
        &[
            "--tier",
            "auto",
            "--entry",
            "package-index-order",
            "--script",
            script,
            "0",
            "--next",
            "1",
            "--next",
            "0",
        ],
        Ok("T\nT\nT\nT\nT\nT\nT\nT\nT\nT\nT\nT\n"),
    );
}

#[test]
fn target_packages_and_conditionals() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/packages.lisp"
    );
    for tier in ["T1", "allocated"] {
        run(
            &["--tier", tier, "--eval", "(funcall (make-symbol \"FOO\"))"],
            Err("UNDEFINED-FUNCTION: Undefined function #:FOO"),
        );
        for (entry, output) in [
            (
                "main",
                concat!(
                    "\"LOOKUP-PROVIDER\"\n\"LOOKUP-PROVIDER\"\nT\nT\nT\nT\nNIL\n(\"LP\")\n",
                    "\"COMMON-LISP-USER\"\nNIL\nNIL\nNIL\n(NIL :EXTERNAL)\n(NIL NIL)\n",
                    ":INTERNAL\n:EXTERNAL\n:INHERITED\n:INTERNAL\n42\nT\n\"KEYWORD\"\n"
                ),
            ),
            (
                "conditional",
                "T\nNIL\nNIL\n1\n1\nNIL\n(4 5)\n(6 7)\n(8 9)\n(1 10)\n",
            ),
            ("absent", ":ABSENT\n"),
            ("missing-designator", "T\nT\nT\nT\n4\n"),
            (
                "use-conflicts",
                "\"COMMON-LISP\"\n\"COMMON-LISP\"\nT\nNIL\nNIL\nNIL\nT\nT\nT\nT\nT\n:INTERNAL\nT\nT\nT\nNIL\nNIL\n",
            ),
            ("rename-conflict", "T\nT\nNIL\nNIL\nT\nT\nT\n\"LP\"\n"),
            ("export-conflict", "\"TWO-PARENTS\"\n:INTERNAL\nT\n"),
            (
                "mutate",
                concat!(
                    "T\nT\nT\nT\nT\nNIL\nT\n:INTERNAL\nT\n:INHERITED\nT\nT\n",
                    "\"#:OLD-HOME\"\nT\n\"LOOKUP-PROVIDER::OLD-HOME\"\n",
                    "T\n\"LOOKUP-PROVIDER::MOVE\"\nT\n\"#:MOVE\"\n42\n"
                ),
            ),
            (
                "cells",
                "NIL\nT\n0\n0\nNIL\nNIL\nT\nT\nNIL\n(42)\n:DYNAMIC\n:LITERAL\nT\nNIL\nT\nT\n10\n8\n14\n",
            ),
            (
                "intern-probe",
                concat!(
                    "(LOOKUP-PROVIDER::λλ NIL)\n(LOOKUP-PROVIDER::λλ :INTERNAL)\n",
                    "T\nT\nT\n\"λλ\"\nNIL\nNIL\nNIL\n\"#:|λλ| λλ\"\n",
                    "(:NEW-KEY NIL)\nT\nNIL\n(:NEW-KEY :EXTERNAL)\n",
                    "(NIL :EXTERNAL)\n(LOOKUP-PROVIDER::VISIBLE :INHERITED)\nT\n"
                ),
            ),
        ] {
            run(
                &["--tier", tier, "--entry", entry, "--script", script],
                Ok(output),
            );
        }
    }
}

#[test]
fn real_branch_recovery() {
    let script = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/real-branch.lisp"
    );
    for (x, answer, count) in [
        ("2", "11\n1\n", 0),
        ("0", "12\n1\n", 0),
        ("3/2", "11\n1\n", 1),
    ] {
        let trace = run(
            &["--tier", "T2", "--trace", "--script", script, x],
            Ok(answer),
        );
        assert!(
            trace.contains(&format!("deoptimizations={count} ")),
            "{trace}"
        );
    }
    run(
        &["--tier", "T2", "--eval", "(if (< 0 :bad) 11 12)"],
        Err("type error"),
    );
}

#[test]
fn checked_result_packets() {
    let file = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../tests/preview/checked-packet.lisp"
    );
    for tier in ["T1", "T2"] {
        for (entry, input, result) in [
            ("main", "7", Ok("7\n:B\n7\n:D\n7\n")),
            ("saved", "8", Ok("8\n:D\n8\n:B\n8\n")),
            ("main", "0", Err("type error")),
            ("saved", "1", Err("type error")),
        ] {
            checked_with_gc(
                &["--tier", tier, "--entry", entry, "--script", file, input],
                result,
                true,
            );
        }
    }
}
