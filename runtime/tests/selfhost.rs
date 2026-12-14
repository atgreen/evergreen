// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use egcl_runtime::{code::Window, object::verify};
use std::{fs, io::Write, process::Command};

#[test]
fn install_target_emitted_increment() {
    let path = std::env::temp_dir().join(format!("egcl-emitter-{}.lisp", std::process::id()));
    let mut file = fs::File::create_new(&path).unwrap();
    for source in [
        include_str!(concat!(env!("OUT_DIR"), "/abi.lisp")),
        include_str!("../../compiler/core.lisp"),
        include_str!("../../compiler/template.lisp"),
        include_str!("../../tests/selfhost/native.lisp"),
    ] {
        writeln!(file, "{source}").unwrap();
    }
    drop(file);
    let reference = Command::new("sbcl")
        .args([
            "--noinform",
            "--no-sysinit",
            "--no-userinit",
            "--non-interactive",
            "--load",
        ])
        .arg(&path)
        .args([
            "--eval",
            "(let ((*print-pretty* nil)) (prin1 (egcl.abi::main)) (terpri))",
        ])
        .output()
        .unwrap();
    assert!(
        reference.status.success(),
        "{}",
        String::from_utf8_lossy(&reference.stderr)
    );
    for tier in ["T1", "allocated"] {
        let result = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .args(["--tier", tier, "--script"])
            .arg(&path)
            .output()
            .unwrap();
        assert!(
            result.status.success(),
            "{tier}: {}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, reference.stdout, "{tier}");
        let text = std::str::from_utf8(&result.stdout).unwrap().trim();
        let bytes: Vec<u8> = text
            .strip_prefix('(')
            .unwrap()
            .strip_suffix(')')
            .unwrap()
            .split_whitespace()
            .map(|s| s.parse().unwrap())
            .collect();
        let mut window = Window::reserve(1).unwrap();
        let body = window.install(verify(&bytes).unwrap()).unwrap();
        // SAFETY: The trusted compiler fixture matches the host emission
        // exactly and accepts one tagged fixnum with no external references.
        let values = unsafe { window.invoke_values(body, &[41 << 1], None) }.unwrap();
        assert_eq!(values, [42 << 1], "{tier}");
    }
    fs::remove_file(path).unwrap();
}

#[test]
fn reuse_temporaries_within_one_region() {
    // More than 1024 temporaries between labels. Repeated operands must
    // release only one slot. Both packet outputs must remain distinct.
    let expr = format!(
        "(let ((x 0)) {} (multiple-value-bind (a b) (values x (+ x x))
          (if (eq x 600) (values b a (+ a b)) (values 0))))",
        "(setf x (+ x 1)) ".repeat(600)
    );
    for tier in ["T1", "allocated"] {
        let result = Command::new(env!("CARGO_BIN_EXE_egcl-bootstrap"))
            .args(["--tier", tier, "--eval", &expr])
            .output()
            .unwrap();
        assert!(
            result.status.success(),
            "{tier}: {}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, b"1200\n600\n1800\n", "{tier}");
    }
}
