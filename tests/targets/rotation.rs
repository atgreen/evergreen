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

pub fn grouped(w: &mut Window, bodies: [usize; 2], profiled: bool) {
    let half = w.numbers.rational(1, 2).unwrap();
    for (tier, body) in bodies.into_iter().enumerate() {
        for position in 0..4 {
            let owner = w.conses.vector(4, 2).unwrap();
            let seed = isize::MAX as usize - 1 - 2 * position;
            assert_eq!(unsafe { w.invoke(body, &[0, 8, 10, owner, seed]) }, Err(4));
            assert_eq!(w.last_deopts, tier);

            let short = w.conses.vector(position, 2).unwrap();
            assert_eq!(unsafe { w.invoke(body, &[0, 8, 10, short, 0]) }, Err(2));
            assert_eq!(w.last_deopts, usize::from(tier == 1 && profiled));
        }
        for count in 0..=12 {
            for (stop, change) in [(20, 20), (count, 20), (20, count)] {
                let n = if stop == 20 && change == 20 {
                    count
                } else {
                    13
                };
                let owner = w.conses.vector(13, 2).unwrap();
                if change < n {
                    assert!(w.conses.store_element(owner, change, half));
                }
                let mut root = [owner];
                let result = unsafe {
                    w.invoke_values(body, &[0, n * 2, stop * 2, owner, 6], Some(&mut root))
                }
                .unwrap();
                let trips = n.min(stop);
                let sum = (3 + trips) as i128;
                let expected = if change < trips {
                    (2 * sum - 1, 2)
                } else {
                    (sum, 1)
                };
                assert_eq!(unsafe { rational_parts(result[0]) }, Some(expected));
                assert_eq!(result[1], trips * 2);
                assert_eq!(result[2], root[0]);
                if n == 0 {
                    assert_ne!(result[2], owner);
                }
                assert_eq!(w.last_deopts, usize::from(tier == 1 && change < trips));
            }
        }
    }
}
