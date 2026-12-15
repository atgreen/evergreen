// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Full tracing cost for a stable cyclic graph. Print ns per collection.
use egcl_runtime::abi::FIRST_INSTANCE_LAYOUT;
use egcl_runtime::heap::ConsSpace;
use std::time::Instant;

fn main() {
    let mut heap = ConsSpace::new(16);
    let parent = heap.vector(65536, heap.nil()).unwrap();
    for i in 0..65536 {
        let item = heap
            .instance(FIRST_INSTANCE_LAYOUT, &[parent, i * 2])
            .unwrap();
        assert!(heap.store_element(parent, i, item));
    }
    let mut roots = [parent];
    for major in [false, false, true] {
        heap.collect(&mut roots, major).unwrap();
    }
    let start = Instant::now();
    for _ in 0..10 {
        assert_eq!(heap.collect(&mut roots, true).unwrap().moved(), 0);
    }
    println!("{}", start.elapsed().as_nanos() / 10);
    for i in 0..65536 {
        let item = heap.element(roots[0], i).unwrap();
        assert_eq!(heap.slot(item, 0), Some(roots[0]));
        assert_eq!(heap.slot(item, 1), Some(i * 2));
    }
}
