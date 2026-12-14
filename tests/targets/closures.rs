// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

use egcl_runtime::{
    abi::{CALLABLE_TAG, TAG_MASK},
    code::Window,
};

pub fn check(install: impl Fn(&mut Window, usize) -> usize) {
    for (owner, target) in [(540, 550), (550, 540)] {
        let mut w = Window::reserve(1).unwrap();
        let body = install(&mut w, target + 1);
        let invoke = install(&mut w, owner + 2);
        let replacement = install(&mut w, target + 3);
        w.bind(0, body).unwrap();
        let make = install(&mut w, owner);
        let pair = w.conses.cons(12, 42).unwrap();
        // Both the closure and its sole captured reference move on the
        // factory's first poll. The caller has no copy of the environment.
        let mut roots = unsafe { w.invoke_values(make, &[pair], Some(&mut [])) }.unwrap();
        assert_eq!(roots.len(), 1);
        assert_eq!(roots[0] & TAG_MASK as usize, CALLABLE_TAG as usize);
        let before = roots[0];
        w.bind(0, replacement).unwrap();
        let hash = w.conses.identity_hash(before).unwrap();
        let stats = w.conses.collect(&mut roots, false).unwrap();
        assert_eq!(stats.closure_moves, 1);
        assert_ne!(roots[0], before);
        assert_eq!(w.conses.identity_hash(roots[0]), Some(hash));
        w.conses.collect(&mut roots, true).unwrap();
        let result = unsafe { w.invoke_values(invoke, &[roots[0], 80], Some(&mut [])) }.unwrap();
        assert_eq!(result.len(), 2);
        assert_eq!(result[1], 80);
        assert_ne!(pair, result[0]);
        assert_eq!(w.conses.fields(result[0]), Some((12, 42)));
        w.conses.collect(&mut [], true).unwrap();
        assert_eq!(w.conses.identity_hash(roots[0]), None);

        // The &rest entry must save the environment before calling
        // the packet helper, even with no fixed positional arguments.
        let rest = install(&mut w, target + 4);
        w.bind(0, rest).unwrap();
        let saved = unsafe { w.invoke_values(make, &[24], None) }.unwrap()[0];
        let result = unsafe { w.invoke_values(invoke, &[saved, 36], Some(&mut [])) }.unwrap();
        assert_eq!(result, [24, 36, 2]);
    }
}
