// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Every object in the golden dumps passes the object verifier.
//!
//! tests/golden/run.sh writes each port's and tier's compiler stream to
//! build/golden. Each object there is a u32 length and then the object,
//! which starts with OBJECT_MAGIC. This checks the verifiers of all five
//! ports against every real object without QEMU. The golden script runs
//! it; by hand:
//!
//!   tests/golden/run.sh && cargo test --release --test golden_verify -- --ignored

use egcl_runtime::{abi::OBJECT_MAGIC, object::verify};
use std::{env, fs, path::PathBuf};

#[test]
#[ignore = "needs build/golden from tests/golden/run.sh"]
fn golden_objects_verify() {
    let dir = env::var_os("EGCL_GOLDEN_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../build/golden")));
    let magic = OBJECT_MAGIC.to_le_bytes();
    let mut streams = 0;
    let mut objects = 0;
    let mut failures = Vec::new();
    let mut entries: Vec<_> = fs::read_dir(&dir)
        .unwrap_or_else(|e| panic!("cannot read {}: {e}", dir.display()))
        .map(|e| e.unwrap().path())
        .filter(|p| {
            p.is_file()
                && p.extension()
                    .is_some_and(|x| x.to_str().is_some_and(|x| x.starts_with("T")))
        })
        .collect();
    entries.sort();
    for path in entries {
        let bytes = fs::read(&path).unwrap();
        streams += 1;
        let mut i = 4;
        while i + 4 <= bytes.len() {
            if bytes[i..i + 4] != magic {
                i += 1;
                continue;
            }
            let len = u32::from_le_bytes(bytes[i - 4..i].try_into().unwrap()) as usize;
            if len < 8 || i + len > bytes.len() {
                i += 1;
                continue;
            }
            objects += 1;
            if let Err(e) = verify(&bytes[i..i + len]) {
                failures.push(format!("{} at {i}: {e:?}", path.display()));
            }
            i += len;
        }
    }
    assert!(streams > 0, "no golden streams in {}", dir.display());
    assert!(
        objects > 1000,
        "only {objects} objects in {streams} streams"
    );
    assert!(
        failures.is_empty(),
        "{} of {objects} objects rejected:\n{}",
        failures.len(),
        failures.join("\n")
    );
    eprintln!("verified {objects} objects in {streams} golden streams");
}
