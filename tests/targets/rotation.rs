use egcl_runtime::{code::Window, data::rational_parts};

pub fn check(w: &mut Window, bodies: [usize; 3]) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        // Zero trips, one trip, an odd bound, early exit, and a guard
        // miss after the header poll has moved the live owner.
        for (limit, stop, add, sum, index) in [
            (0, 20, 6, (0, 1), 0),
            (2, 20, 6, (3, 1), 4),
            (18, 20, 6, (15, 1), 20),
            (18, 8, 6, (6, 1), 8),
            (18, 20, half, (5, 2), 20),
        ] {
            let old = w.conses.cons(22, 44).unwrap();
            let result =
                unsafe { w.invoke_values(body, &[0, limit, stop, add, old], Some(&mut [])) }
                    .unwrap();
            assert_eq!(unsafe { rational_parts(result[0]) }, Some(sum));
            assert_eq!(result[1], index);
            assert_ne!(result[2], old);
            assert_eq!(w.conses.fields(result[2]), Some((22, 44)));
            assert_eq!(w.last_deopts, usize::from(tier != 0 && add == half));
        }
        let max = isize::MAX as usize - 1;
        assert_eq!(unsafe { w.invoke(body, &[max - 2, max, 0, 2, 0]) }, Err(4));
        assert_eq!(w.last_deopts, usize::from(tier != 0));
        assert_eq!(unsafe { w.invoke(body, &[0, half, 0, 2, 0]) }, Err(4));
    }
}
