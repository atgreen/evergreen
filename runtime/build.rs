// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use std::{env, process::Command};

fn main() {
    // The Android app library compiles its bundled image in, named by an ID
    // so the app extracts it once per build, and loads by a fixed SONAME.
    if env::var_os("CARGO_FEATURE_ANDROID_APP").is_some()
        && env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android")
    {
        use std::hash::{DefaultHasher, Hasher};
        println!("cargo::rerun-if-env-changed=EGCL_ANDROID_IMAGE");
        let image = env::var("EGCL_ANDROID_IMAGE")
            .expect("set EGCL_ANDROID_IMAGE to the bundled egcl executable for the app library");
        println!("cargo::rerun-if-changed={image}");
        let mut hash = DefaultHasher::new();
        hash.write(&std::fs::read(&image).expect("EGCL_ANDROID_IMAGE"));
        println!("cargo::rustc-env=EGCL_ANDROID_IMAGE_ID={:016x}", hash.finish());
        println!("cargo::rustc-cdylib-link-arg=-Wl,-soname,libegcl_android.so");
        // Android 15 devices may use 16 KiB pages, which LOAD segments and
        // the end of RELRO must respect.
        println!("cargo::rustc-cdylib-link-arg=-Wl,-z,max-page-size=16384");
        println!("cargo::rustc-cdylib-link-arg=-Wl,-z,common-page-size=16384");
    }
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        for symbol in ["__jit_debug_descriptor", "__jit_debug_register_code"] {
            println!("cargo::rustc-link-arg-bin=egcl-bootstrap=-Wl,--export-dynamic-symbol={symbol}");
        }
    }
    // Compiled Lisp joins the runtime's own function table.
    if env::var("CARGO_CFG_TARGET_FAMILY").as_deref() == Ok("wasm") {
        println!("cargo::rustc-link-arg=--export-table");
        println!("cargo::rustc-link-arg=--growable-table");
        // Engines differ in the most memory they allow, so runtime/wasm/host.mjs
        // makes it. INITIAL there must match.
        println!("cargo::rustc-link-arg=--import-memory");
        println!("cargo::rustc-link-arg=--export-memory");
        println!("cargo::rustc-link-arg=--initial-memory=16777216");
    }
    println!("cargo::rerun-if-changed=../abi/schema.sexp");
    println!("cargo::rerun-if-changed=../abi/generate.lisp");
    println!("cargo::rerun-if-env-changed=EGCL_HOST_LISP");
    let out_dir = env::var_os("OUT_DIR").unwrap();
    // SBCL is the primary bootstrap host. Where it has no port, such as
    // s390x, EGCL_HOST_LISP names another host that takes FILE -- ARGS.
    // Such a host need not bind *LOAD-TRUENAME* for FILE, so LOAD the
    // generator, which finds its schema beside itself.
    let status = match env::var_os("EGCL_HOST_LISP") {
        Some(host) => {
            let generator = std::path::Path::new(&env::var_os("CARGO_MANIFEST_DIR").unwrap())
                .join("../abi/generate.lisp")
                .canonicalize()
                .expect("abi/generate.lisp");
            let generator = generator.to_str().expect("UTF-8 source path");
            let loader = std::path::Path::new(&out_dir).join("generate-abi.lisp");
            // The host prelude marks a non-target EGCL as :EGCL-HOST.
            println!("cargo::rerun-if-changed=../compiler/bootstrap/legacy-host.lisp");
            let prelude = include_str!("../compiler/bootstrap/legacy-host.lisp");
            std::fs::write(
                &loader,
                format!(
                    "{prelude}\n(load \"{}\")\n",
                    generator.replace('\\', "\\\\").replace('"', "\\\"")
                ),
            )
            .expect("ABI loader");
            Command::new(host)
                .arg(&loader)
                .arg("--")
                .arg(&out_dir)
                .status()
        }
        None => Command::new("sbcl")
            .args(["--script", "../abi/generate.lisp"])
            .arg(&out_dir)
            .status(),
    }
    .expect("SBCL or EGCL_HOST_LISP is required to generate the bootstrap ABI");
    assert!(status.success(), "invalid ABI schema");
    if env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("x86_64") {
        println!("cargo::rerun-if-changed=src/entry-x86_64.S");
        let source = include_str!("src/entry-x86_64.S");
        // Keep one instruction stream with format-specific unwind records.
        let coff = env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows");
        if coff {
            println!("cargo::rustc-link-arg-bin=egcl-bootstrap=-Wl,--stack,33554432");
        }
        let lines = source.lines().filter(|line| {
            let line = line.trim_start();
            if coff {
                !(line.starts_with(".type ")
                    || line.starts_with(".size ")
                    || line.starts_with(".cfi_")
                    || line.starts_with(".section .note.GNU-stack"))
            } else {
                !line.starts_with(".seh_")
            }
        });
        std::fs::write(
            std::path::Path::new(&out_dir).join("entry-x86_64.S"),
            lines.collect::<Vec<_>>().join("\n"),
        )
        .unwrap();
    }
    if env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("aarch64") {
        println!("cargo::rerun-if-changed=src/entry-aarch64.S");
        let source = include_str!("src/entry-aarch64.S");
        // Mach-O has no .type, .size or GNU-stack note, C symbols carry
        // a leading underscore, and local labels begin with L, not .L.
        let macho = env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos");
        let lines = source
            .lines()
            .filter(|line| {
                let line = line.trim_start();
                !(macho
                    && (line.starts_with(".type ")
                        || line.starts_with(".size ")
                        || line.starts_with(".section .note.GNU-stack")))
            })
            .map(|line| {
                if macho {
                    line.replace("egcl_enter", "_egcl_enter")
                        .replace("egcl_closure_entry", "_egcl_closure_entry")
                        .replace(".L", "L")
                } else {
                    line.to_string()
                }
            });
        std::fs::write(
            std::path::Path::new(&out_dir).join("entry-aarch64.S"),
            lines.collect::<Vec<_>>().join("\n"),
        )
        .unwrap();
    }
    if env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("powerpc64") {
        assemble_ppc64le(std::path::Path::new(&out_dir));
    }
}

/// Stable Rust has no PowerPC global_asm!, so the target's C compiler
/// assembles the entry stubs after the generated ABI constants. The
/// compiler is CC_<triple>, else the Cargo linker, else cc on a native
/// host and the GNU cross compiler elsewhere. Its own ar packs the object for rustc.
fn assemble_ppc64le(out: &std::path::Path) {
    println!("cargo::rerun-if-changed=src/entry-ppc64le.S");
    let triple = env::var("TARGET").unwrap();
    let key = triple.replace('-', "_");
    println!("cargo::rerun-if-env-changed=CC_{key}");
    let linker = format!("CARGO_TARGET_{}_LINKER", key.to_uppercase());
    println!("cargo::rerun-if-env-changed={linker}");
    let cc = env::var(format!("CC_{key}"))
        .or_else(|_| env::var(&linker))
        .unwrap_or_else(|_| {
            let native = env::var("HOST").as_ref() == Ok(&triple);
            if native { "cc" } else { "powerpc64le-linux-gnu-gcc" }.into()
        });
    // .S runs the C preprocessor, which removes the // comments GNU as
    // rejects on PowerPC.
    let source = out.join("entry-ppc64le.S");
    let text = std::fs::read_to_string(out.join("abi.inc")).unwrap()
        + &std::fs::read_to_string("src/entry-ppc64le.S").unwrap();
    std::fs::write(&source, text).unwrap();
    let object = out.join("entry-ppc64le.o");
    let run = |command: &mut Command| {
        let status = command.status().unwrap_or_else(|e| panic!("{command:?}: {e}"));
        assert!(status.success(), "{command:?} failed");
    };
    run(Command::new(&cc).arg("-c").arg(&source).arg("-o").arg(&object));
    // TRIPLE-gcc pairs with TRIPLE-ar. Otherwise ask the compiler.
    let ar = cc
        .strip_suffix("gcc")
        .map(|prefix| format!("{prefix}ar"))
        .filter(|ar| Command::new(ar).arg("--version").output().is_ok())
        .unwrap_or_else(|| {
            let ar = Command::new(&cc).arg("-print-prog-name=ar").output().unwrap();
            String::from_utf8(ar.stdout).unwrap().trim().to_owned()
        });
    let archive = out.join("libegcl_entry.a");
    let _ = std::fs::remove_file(&archive);
    run(Command::new(ar)
        .arg("crs")
        .arg(&archive)
        .arg(&object));
    println!("cargo::rustc-link-search=native={}", out.display());
    println!("cargo::rustc-link-lib=static=egcl_entry");
}
