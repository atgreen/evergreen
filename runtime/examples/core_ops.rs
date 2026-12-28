// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Install and run the bodies written by tests/targets/core-ops.lisp and
//! print each result packet as hex words, so two targets can be compared.
use egcl_runtime::{code::Window, object::verify};
use std::fmt::Write;

fn word(input: &mut &[u8]) -> usize {
    usize::from_le_bytes(input.split_off(..8).unwrap().try_into().unwrap())
}

/// An address differs from run to run. Show what is there instead, to a few
/// levels.
fn show(w: usize, depth: usize) -> String {
    let words = |base: usize, n: usize| unsafe { std::slice::from_raw_parts(base as *const usize, n) };
    match w & 15 {
        // Only bignums, whose cells have four words or more, can be here.
        7 => format!("{:x?}", words(w - 7, 4)),
        1 if depth == 0 => "...".into(),
        1 => {
            let pair = words(w - 1, 2);
            format!("({} . {})", show(pair[0], depth - 1), show(pair[1], depth - 1))
        }
        _ => format!("{w:#x}"),
    }
}

fn run(mut input: &[u8]) -> String {
    let mut output = String::new();
    let cases = word(&mut input);
    let mut window = Window::reserve(1).unwrap();
    for id in 1..=cases {
        let size = word(&mut input);
        let obj = input.split_off(..size).unwrap();
        let argc = word(&mut input);
        let args: Vec<usize> = (0..argc).map(|_| word(&mut input)).collect();
        let body = window.install(verify(obj).unwrap()).unwrap();
        // The bodies are trusted fixtures. Arguments are immediates.
        match unsafe { window.invoke_with_gc(body, &args, Some(&mut [])) } {
            Ok(result) => {
                // Words beyond the returned count are not part of the result.
                let count = result[0].min(result.len() - 1);
                let words: Vec<String> = result[1..=count]
                    .iter()
                    .map(|w| show(*w, 6))
                    .collect();
                writeln!(output, "{id}: {count} {}", words.join(" ")).unwrap();
            }
            Err(e) => writeln!(output, "{id}: error {e:?}").unwrap(),
        }
    }
    assert!(input.is_empty());
    output
}

#[cfg(not(target_family = "wasm"))]
fn main() {
    let bytes = std::fs::read(std::env::args().nth(1).unwrap()).unwrap();
    print!("{}", run(&bytes));
}

// Called by runtime/tests/wasm/core-ops.mjs, which has no files to pass.
#[cfg(target_family = "wasm")]
mod host {
    #[link(wasm_import_module = "egcl")]
    unsafe extern "C" {
        fn log(text: *const u8, len: usize);
    }
    #[unsafe(no_mangle)]
    extern "C" fn egcl_buffer(len: usize) -> *mut u8 {
        Box::leak(vec![0u8; len].into_boxed_slice()).as_mut_ptr()
    }
    #[unsafe(no_mangle)]
    unsafe extern "C" fn egcl_core_ops(input: *const u8, len: usize) {
        let print = |text: &str| unsafe { log(text.as_ptr(), text.len()) };
        std::panic::set_hook(Box::new(move |info| print(&info.to_string())));
        print(&super::run(unsafe { std::slice::from_raw_parts(input, len) }));
    }
}
#[cfg(target_family = "wasm")]
fn main() {}
