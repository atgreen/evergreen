// Cross-linked against the runtime library, with no host Lisp in the process.
use egcl_runtime::{code::Window, data::rational_parts};
use std::fs::read;

fn unit(id: usize) -> (Vec<u8>, Vec<u8>) {
    let dir = std::env::args().nth(1).unwrap();
    let load = |suffix: &str| read(format!("{dir}/unit{id}.{suffix}")).unwrap();
    (load("text"), load("maps"))
}

fn main() {
    let mut w = Window::reserve(1).unwrap();
    let (text, maps) = unit(1);
    let leaf = w.install_arm64(&text, &maps).unwrap();
    w.bind(0, leaf).unwrap();
    let (text, maps) = unit(3);
    let replacement = w.install_arm64(&text, &maps).unwrap();
    let (text, maps) = unit(2);
    for at in [0, 4, 8, 12] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err());
    }
    let mut extra = maps.clone();
    extra[52] = 6; // five initialized words plus an uninitialized alignment word
    assert!(w.install_arm64(&text, &extra).is_err());
    for i in (44..maps.len()).step_by(12) {
        let mut bad = maps.clone();
        bad[i] ^= 4;
        assert!(w.install_arm64(&text, &bad).is_err());
    }
    let caller = w.install_arm64(&text, &maps).unwrap();
    let half = w.numbers.rational(1, 2).unwrap();
    for (x, expected, exits) in [(4, (3, 1), 0), (half, (3, 2), 1)] {
        let old = w.conses.cons(42, 44).unwrap();
        let mut roots = [old];
        let [count, a, b, c] =
            unsafe { w.invoke_with_gc(caller, &[old, x, 2], Some(&mut roots)) }.unwrap();
        assert_eq!(count, 3);
        assert_eq!(a, b);
        assert_eq!(a, roots[0]);
        assert_ne!(a, old);
        assert_eq!(w.conses.fields(a), Some((42, 44)));
        assert_eq!(unsafe { rational_parts(c) }, Some(expected));
        assert_eq!(w.last_deopts, exits);
    }
    let mut roots = [w.conses.cons(22, 24).unwrap()];
    let (values, changed) =
        unsafe { w.invoke_rebinding(caller, &[roots[0], 4, 2], &mut roots, leaf, 0, replacement) }
            .unwrap();
    assert!(changed);
    assert_eq!(values.unwrap(), [roots[0], roots[0], 6]);
    assert_eq!(w.last_deopts, 1);
    let [n, x, y, z] =
        unsafe { w.invoke_with_gc(caller, &[roots[0], 4, 2], Some(&mut roots)) }.unwrap();
    assert_eq!([n, x, y, z], [3, 34, roots[0], 6]);
    assert_eq!(w.last_deopts, 0);
    // Rebind at the active poll before the call. The seventh incoming
    // argument and first argument alias a moving object across recovery.
    w.bind(0, leaf).unwrap();
    let (text, maps) = unit(4);
    let active = w.install_arm64(&text, &maps).unwrap();
    let old = w.conses.cons(12, 16).unwrap();
    let (values, changed) = unsafe {
        w.invoke_rebinding(
            active,
            &[old, 2, 4, 6, 8, 10, old],
            &mut [],
            active,
            0,
            replacement,
        )
    }
    .unwrap();
    assert!(changed);
    let values = values.unwrap();
    assert_eq!(values.len(), 3);
    assert_eq!(values[0], 34);
    assert_eq!(values[1], values[2]);
    assert_ne!(values[1], old);
    assert_eq!(w.conses.fields(values[1]), Some((12, 16)));
    assert_eq!(w.last_deopts, 1);
    println!("AArch64 installed calls, moving GC, arithmetic fallback and redefinition passed");
}
