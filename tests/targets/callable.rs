use super::{install, unit};
use egcl_runtime::code::Window;

fn reject_corruption(w: &mut Window, id: usize) {
    let (text, maps) = unit(id);
    let word = |bytes: &[u8]| u32::from_le_bytes(bytes[..4].try_into().unwrap());
    let site = |kind| {
        (44..maps.len())
            .step_by(12)
            .find(|&i| word(&maps[i + 4..]) == kind)
            .unwrap()
    };
    let load = site(26);
    let store = word(&maps[load..]) as usize + 8;
    let ret = site(5);
    let pc = word(&maps[ret..]) as usize;
    for at in [store, pc - 24, pc - 20, pc - 16, pc - 12, pc - 8, pc - 4] {
        let mut bad = text.clone();
        bad[at] ^= 1;
        assert!(w.install_arm64(&bad, &maps).is_err(), "instruction at {at}");
    }
    // A B.NE with the right opcode must still reach the error path.
    let mut bad = text.clone();
    bad[pc - 12] ^= 0x20;
    assert!(w.install_arm64(&bad, &maps).is_err());
    for at in [load, ret] {
        let mut bad = maps.clone();
        bad.drain(at..at + 12);
        assert!(w.install_arm64(&text, &bad).is_err());
    }
}

pub fn check() {
    for (caller, callee) in [(500, 520), (520, 500)] {
        let mut w = Window::with_symbols(12, 4).unwrap();
        let [truth, a, b] = [0, 1, 2].map(|i| w.symbol(i).unwrap());
        let nil = w.conses.nil();
        let mut functions = Vec::new();
        for i in 0..12 {
            let offset = if matches!(i, 0 | 1 | 5 | 7) {
                callee
            } else {
                caller
            };
            let body = install(&mut w, offset + i);
            w.bind(i as u32, body).unwrap();
            functions.push(body);
        }
        reject_corruption(&mut w, caller + 3);
        let mut call = |i: usize, args: &[usize]| unsafe {
            w.invoke_values(functions[i], args, Some(&mut []))
        };
        assert_eq!(call(3, &[]).unwrap(), [20, 40, 80, truth]);
        assert_eq!(call(4, &[]).unwrap(), [b, a]);
        assert_eq!(call(6, &[]), Err(2));
        assert_eq!(call(9, &[]).unwrap(), [truth, truth, nil, nil, nil]);
        // One fixed argument precedes the spread list. Exercise both
        // stack parities and the first packed argument vector.
        assert_eq!(call(11, &[]).unwrap(), [84, 16, 16, 2]);
        assert_eq!(call(8, &[0]).unwrap(), [84, nil, 0, nil]);
        for n in [1, 5, 6, 7, 255, 256, 300] {
            assert_eq!(call(8, &[2 * n]).unwrap(), [84, 2 * n, 2 * n, 2]);
        }
        // The suspended caller owns the only Lisp reference to this
        // cons. The rest binder polls while materializing its list.
        let pair = w.conses.cons(20, 40).unwrap();
        let mut external = [pair];
        let out = unsafe { w.invoke_values(functions[10], &[pair], Some(&mut external)) }.unwrap();
        assert_ne!(external[0], pair);
        assert_eq!(out, [84, external[0]]);
        assert_eq!(w.conses.fields(out[1]), Some((20, 40)));
    }
    println!("AArch64 computed calls, saved values and packed APPLY passed");
}
