// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Exports each #[test] so that run.mjs can run it in a fresh instance.
//! A failure traps, because WebAssembly builds abort on panic.
extern crate test;
use std::sync::OnceLock;
use test::{ShouldPanic, TestDescAndFn, TestFn};

#[link(wasm_import_module = "egcl")]
unsafe extern "C" {
    fn log(text: *const u8, len: usize);
}
fn print(text: &str) {
    // SAFETY: the host copies the text before returning.
    unsafe { log(text.as_ptr(), text.len()) }
}

static TESTS: OnceLock<&'static [&'static TestDescAndFn]> = OnceLock::new();

pub fn runner(tests: &[&TestDescAndFn]) {
    // The list lives in a static of the generated main.
    let tests = unsafe { std::mem::transmute::<&[&TestDescAndFn], &'static [&'static TestDescAndFn]>(tests) };
    // main's own array is a temporary, so keep a copy.
    let _ = TESTS.set(Box::leak(tests.to_vec().into_boxed_slice()));
}

#[unsafe(no_mangle)]
pub extern "C" fn egcl_test_count() -> usize {
    std::panic::set_hook(Box::new(|info| print(&info.to_string())));
    super::test_main();
    TESTS.get().unwrap().len()
}

/// Log a test's name and say whether to run it (0), expect a trap (1) or skip it (2).
#[unsafe(no_mangle)]
pub extern "C" fn egcl_test_kind(i: usize) -> u32 {
    let desc = &TESTS.get().unwrap()[i].desc;
    print(desc.name.as_slice());
    match (desc.ignore, desc.should_panic) {
        (true, _) => 2,
        (_, ShouldPanic::No) => 0,
        _ => 1,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn egcl_test_run(i: usize) {
    match TESTS.get().unwrap()[i].testfn {
        TestFn::StaticTestFn(f) => f().unwrap(),
        _ => panic!("unsupported test kind"),
    }
}
