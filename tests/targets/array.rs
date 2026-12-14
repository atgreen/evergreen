// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Both native backends consume the same little-endian heap fixtures.
// The read operation has no poll, so these owners never enter a GC map.
use egcl_runtime::{abi::*, code::Window};

#[repr(C, align(16))]
struct Array([usize; 4]);

pub fn check(w: &mut Window, mut install: impl FnMut(&mut Window, usize) -> usize) {
    let character = |code: usize| (code << 4) | CHARACTER_TAG as usize;
    let cases = [
        (SIMPLE_VECTOR_LAYOUT, [2, 84], 84),
        (BIT_VECTOR_LAYOUT, [2, 0], 2),
        (OCTET_VECTOR_LAYOUT, [0xff01, 0], 510),
        (LATIN1_STRING_LAYOUT, [0xe961, 0], character(0xe9)),
        (BMP_STRING_LAYOUT, [0x03bb0061, 0], character(0x3bb)),
        (STRING_LAYOUT, [0x1f60000000061, 0], character(0x1f600)),
    ];
    for (expected, _, _) in cases {
        let hot = install(w, 200 + expected as usize);
        for (layout, [a, b], result) in cases {
            let size = if layout == SIMPLE_VECTOR_LAYOUT { 4 } else { 3 };
            let owner = Array([(size << 32) | layout as usize, 4, a, b]);
            let ptr = owner.0.as_ptr().expose_provenance() + HEAP_TAG as usize;
            assert_eq!(unsafe { w.invoke(hot, &[ptr, 2]) }.unwrap()[1], result);
            assert_eq!(w.last_deopts, usize::from(layout != expected));
            for bad in [4, usize::MAX - 1, w.conses.nil()] {
                assert_eq!(unsafe { w.invoke(hot, &[ptr, bad]) }, Err(2));
                assert_eq!(w.last_deopts, 1);
            }
        }
        let bits = Array([(4 << 32) | BIT_VECTOR_LAYOUT as usize, 256, 1 << 63, 1]);
        let ptr = bits.0.as_ptr().expose_provenance() + HEAP_TAG as usize;
        for i in [0, 62, 63, 64, 65, 127] {
            assert_eq!(
                unsafe { w.invoke(hot, &[ptr, 2 * i]) }.unwrap()[1],
                2 * usize::from(matches!(i, 63 | 64))
            );
            assert_eq!(w.last_deopts, usize::from(expected != BIT_VECTOR_LAYOUT));
        }
        assert_eq!(unsafe { w.invoke(hot, &[0, 0]) }, Err(2));
        assert_eq!(w.last_deopts, 1);
    }
}
