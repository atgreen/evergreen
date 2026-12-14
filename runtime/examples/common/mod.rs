// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use std::io::{self, Write};

pub fn cpu_ns() -> u64 {
    unsafe extern "C" {
        fn clock_gettime(clock: i32, out: *mut [i64; 2]) -> i32;
    }
    let mut ts = [0; 2];
    // Linux x86-64 timespec is two signed 64-bit fields.
    assert_eq!(unsafe { clock_gettime(2, &mut ts) }, 0);
    (ts[0] * 1_000_000_000 + ts[1]) as u64
}

pub fn sync() {
    io::stdout().flush().unwrap();
    let mut input = String::new();
    assert!(io::stdin().read_line(&mut input).unwrap() > 0);
}
