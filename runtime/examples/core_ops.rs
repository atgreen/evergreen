// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Install and run the bodies written by tests/targets/core-ops.lisp and
//! print each result packet as hex words, so two targets can be compared.
use egcl_runtime::{code::Window, object::verify};
use std::{env, fs};

fn word(input: &mut &[u8]) -> usize {
    usize::from_le_bytes(input.split_off(..8).unwrap().try_into().unwrap())
}

fn main() {
    let bytes = fs::read(env::args().nth(1).unwrap()).unwrap();
    let mut input = bytes.as_slice();
    let cases = word(&mut input);
    let mut window = Window::reserve(1).unwrap();
    for id in 1..=cases {
        let size = word(&mut input);
        let obj = input.split_off(..size).unwrap();
        let argc = word(&mut input);
        let args: Vec<usize> = (0..argc).map(|_| word(&mut input)).collect();
        let body = window.install(verify(obj).unwrap()).unwrap();
        // The bodies are trusted fixtures. Arguments are immediates.
        match unsafe { window.invoke(body, &args) } {
            Ok(result) => {
                // Words beyond the returned count are not part of the result.
                let count = result[0].min(result.len() - 1);
                let words: Vec<String> = result[1..=count]
                    .iter()
                    .map(|w| format!("{w:#x}"))
                    .collect();
                println!("{id}: {count} {}", words.join(" "));
            }
            Err(e) => println!("{id}: error {e:?}"),
        }
    }
    assert!(input.is_empty());
}
