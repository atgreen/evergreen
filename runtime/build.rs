// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use std::{env, process::Command};

fn main() {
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
}
