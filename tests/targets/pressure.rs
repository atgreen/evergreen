use egcl_runtime::{code::Window, data::rational_parts};

// Long enough to span many occupancy words. Two GP registers force
// repeated spill-slot reuse on both sides of a moving poll.
pub fn check(w: &mut Window, bodies: [usize; 2]) {
    let mut expected = [1i128, 2, 3, 4, 5, 6, 7, 8];
    for _ in 0..16 {
        for i in 0..8 {
            let previous = expected[(i + 7) % 8];
            expected[i] += if i % 2 == 0 { previous } else { -previous };
        }
    }
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        for extra in [0, half] {
            let owner = w.conses.cons(22, 44).unwrap();
            let args = [2, 4, 6, 8, 10, 12, 14, 16, owner, extra];
            let out = unsafe { w.invoke_values(body, &args, Some(&mut [])) }.unwrap();
            assert_eq!(out.len(), 10);
            assert_eq!(w.last_deopts, if extra == half { tier } else { 0 });
            for (i, value) in expected.iter().enumerate() {
                let sum = if i == 0 && extra == half {
                    (value * 2 + 1, 2)
                } else {
                    (*value, 1)
                };
                assert_eq!(unsafe { rational_parts(out[i]) }, Some(sum));
            }
            assert_ne!(out[8], owner);
            assert_eq!(out[8], out[9]);
            assert_eq!(w.conses.fields(out[8]), Some((22, 44)));
        }
    }
}
