// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Verify, install and execute the trusted local corpus from bench/templates.
use egcl_runtime::{code::Window, object::verify};
use std::{env, fs, time::Instant};

fn word(input: &mut &[u8]) -> usize {
    usize::from_le_bytes(input.split_off(..8).unwrap().try_into().unwrap())
}

fn main() {
    let bytes = fs::read(env::args().nth(1).unwrap()).unwrap();
    let mut input = bytes.as_slice();
    let mut window = Window::reserve(1).unwrap();
    let mut rows = Vec::with_capacity(10000);
    for id in 1..=10000 {
        let emit = word(&mut input);
        let size = word(&mut input);
        let obj = input.split_off(..size).unwrap();
        let start = Instant::now();
        let verified = verify(obj).unwrap();
        let verify_ns = start.elapsed().as_nanos();
        let start = Instant::now();
        let body = window.install(verified).unwrap();
        let install = start.elapsed().as_nanos();
        let start = Instant::now();
        // Each trusted body takes a fixnum and returns x + 27 * id.
        let result = unsafe { window.invoke(body, &[14]) }.unwrap();
        let first = start.elapsed().as_nanos();
        assert_eq!(&result[..2], &[1, 2 * (7 + 27 * id)]);
        let text = window.text(body).unwrap().len();
        rows.push((
            id,
            emit,
            verify_ns,
            install,
            first,
            text,
            size - text,
            result[1] >> 1,
        ));
    }
    assert!(input.is_empty());
    println!("id,emit_ns,verify_ns,install_ns,first_ns,text,metadata,checksum");
    for (id, emit, verify_ns, install, first, text, meta, checksum) in rows {
        println!("{id},{emit},{verify_ns},{install},{first},{text},{meta},{checksum}");
    }
}
