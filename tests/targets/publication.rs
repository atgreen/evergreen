// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The same sealed inline body and original callables are used on both ISAs.
use egcl_runtime::{code::Window, object::LoadError};

pub fn check(w: &mut Window, caller: usize, leaf: usize, replacement: usize, hot: usize) {
    w.bind(2, caller).unwrap();
    let original = w.entry(caller);
    let snapshot = |w: &Window| w.begin_compilation(2, caller, &[(1, leaf)]).unwrap();
    let incomplete = w.begin_compilation(2, caller, &[]).unwrap();
    assert_eq!(w.promote(incomplete, hot), Err(LoadError::Stale));
    let stale = snapshot(w);
    w.bind(1, replacement).unwrap();
    let wrong = w.begin_compilation(2, caller, &[(1, replacement)]).unwrap();
    assert_eq!(w.promote(wrong, hot), Err(LoadError::Stale));
    w.bind(1, leaf).unwrap();
    assert_eq!(w.promote(stale, hot), Err(LoadError::Stale));
    let stale = snapshot(w);
    w.bind(2, replacement).unwrap();
    w.bind(2, caller).unwrap();
    assert_eq!(w.promote(stale, hot), Err(LoadError::Stale));
    assert_eq!(w.entry(caller), original);
    let first = snapshot(w);
    let late = snapshot(w);
    w.bind(1, leaf).unwrap(); // No change of identity.
    w.promote(first, hot).unwrap();
    assert_eq!(w.entry(caller), w.entry(hot));
    assert_ne!(w.entry(caller), original);
    assert_eq!(w.promote(late, hot), Err(LoadError::Stale));
    // Still bound to the original callable, now executing the new text.
    let _next = snapshot(w);
    assert_eq!(
        unsafe { w.invoke_values(caller, &[4], None) }.unwrap(),
        [6, 2]
    );
    assert_eq!(w.last_deopts, 0);
    w.bind(1, replacement).unwrap();
    assert_eq!(
        unsafe { w.invoke_values(caller, &[4], None) }.unwrap(),
        [84, 0]
    );
    assert_eq!(w.last_deopts, 1);
    w.bind(1, leaf).unwrap();
}
