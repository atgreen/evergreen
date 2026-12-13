// Shared native assertions for the two installed-code transports.
use egcl_runtime::code::{
    Window,
    recovery::{LoopSite, Refusal},
};

pub fn protected(w: &mut Window, baseline: usize, target: usize, callers: [usize; 3]) {
    let site = LoopSite {
        baseline,
        target,
        operation: 7,
        callers: 1,
        first_visit: 2,
    };
    for (index, root) in callers.into_iter().enumerate() {
        let cell = w.conses.cons(14, 22).unwrap();
        let half = w.numbers.rational(1, 2).unwrap();
        let (result, stats) = unsafe { w.invoke_loop(root, &[16, half, cell], site) }.unwrap();
        let v = result.unwrap();
        assert_eq!(v[0], 16);
        assert_eq!(v[2], v[3]);
        assert_eq!(w.conses.fields(v[2]), Some((14, 22)));
        assert_eq!(v[4], 2); // cleanup incremented the restored special exactly once
        assert_eq!(stats.visits, if index == 2 { 16 } else { 8 });
        if index == 2 {
            assert_eq!(stats.refused, Some(Refusal::Pending));
            assert_eq!((stats.entries, w.last_deopts), (7, 7));
            assert_eq!(v[1], half);
        } else if index == 1 {
            assert_eq!(stats.refused, Some(Refusal::Pending));
            assert_eq!((stats.entries, w.last_deopts), (0, 0));
            assert_eq!(v[1], half);
        } else {
            assert_eq!(stats.refused, None);
            assert_eq!((stats.entries, w.last_deopts), (7, 7));
            assert_eq!(
                unsafe { egcl_runtime::data::rational_parts(v[1]) },
                Some((4, 1))
            );
        }
    }
}

pub fn recursive(w: &mut Window, baseline: usize, target: usize) {
    let operation = w.metadata(baseline).unwrap().osr_sources[0].operation;
    for callers in 0..=4 {
        let site = LoopSite {
            baseline,
            target,
            operation,
            callers,
            first_visit: 4,
        };
        let (out, stats) = unsafe { w.invoke_loop(baseline, &[6, 10], site) }.unwrap();
        assert_eq!(out.unwrap(), [6, 10]);
        assert_eq!(stats.refused, None);
        assert_eq!(
            (stats.entries, stats.visits),
            match callers {
                0 | 1 => (1, 4),
                2 => (0, 3),
                3 => (0, 2),
                _ => (0, 0),
            }
        );
    }
}

// Both the cleanup and the catch belong to the frame that changes tier.
pub fn local(w: &mut Window, base: usize, hot: usize) {
    let operation = w.metadata(base).unwrap().osr_sources[0].operation;
    let nil = w.conses.nil();
    let half = w.numbers.rational(1, 2).unwrap();
    for (step, total, misses) in [(2, 12, 0), (half, 6, 4)] {
        for (escape, replace) in [(nil, nil), (2, nil), (nil, 2), (2, 2)] {
            let tag = w.conses.cons(18, 20).unwrap();
            let (out, stats) =
                unsafe { w.invoke_osr(base, &[step, tag, escape, replace], hot, operation, 3) }
                    .unwrap();
            let values = out.unwrap();
            assert_eq!(stats.refused, None);
            assert_eq!((stats.entries, w.last_deopts), (1 + misses, misses));
            let [a, b, sum, runs] = values[..] else {
                panic!("wrong number of results")
            };
            assert_eq!(runs, 2);
            assert_eq!(
                unsafe { egcl_runtime::data::rational_parts(sum) },
                Some((total / 2, 1))
            );
            let moved = if replace != nil {
                assert_eq!(a, 142);
                b
            } else if escape != nil {
                assert_eq!(a, sum);
                b
            } else {
                assert_eq!(b, sum);
                a
            };
            assert_eq!(w.conses.fields(moved), Some((18, 20)));
        }
    }
}

pub fn lexical(w: &mut Window, base: usize, hot: usize) {
    let sources = &w.metadata(base).unwrap().osr_sources;
    assert_eq!(sources.len(), 1);
    let site = sources[0].operation;
    let half = w.numbers.rational(1, 2).unwrap();
    for (step, result, entries, misses) in [(2, (3, 1), 1, 0), (half, (3, 2), 3, 3)] {
        let cell = w.conses.cons(34, 88).unwrap();
        let (out, stats) =
            unsafe { w.invoke_osr(base, &[step, cell, 2, 2], hot, site, 1) }.unwrap();
        assert_eq!(stats.refused, None);
        assert_eq!((stats.entries, w.last_deopts), (entries, misses));
        let out = out.unwrap();
        let [sum, moved, cleanups] = out[..] else {
            panic!("wrong value count")
        };
        assert_eq!(
            unsafe { egcl_runtime::data::rational_parts(sum) },
            Some(result)
        );
        assert_eq!(w.conses.fields(moved), Some((34, 88)));
        assert_eq!(cleanups, 6);
    }
}
