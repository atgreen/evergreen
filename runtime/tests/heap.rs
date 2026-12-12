use egcl_runtime::heap::{ConsSpace, PromotionFailure};

#[test]
fn preserve_cycles_aliases_and_hashes() {
    let mut h = ConsSpace::new(8);
    let nil = h.nil();
    let a = h.cons(42, nil).unwrap();
    let b = h.cons(a, a).unwrap();
    assert!(h.store(a, true, b));
    let hash = h.identity_hash(a);
    let mut roots = [a, a, b, nil, 12];
    let stats = h.collect(&mut roots, false).unwrap();
    assert_eq!(stats.copied, 2);
    assert_ne!(roots[0], a);
    assert_eq!(h.fields(a), None);
    assert_eq!(roots[0], roots[1]);
    assert_eq!(h.fields(roots[2]), Some((roots[0], roots[0])));
    assert_eq!(h.fields(roots[0]), Some((42, roots[2])));
    assert_eq!(h.identity_hash(roots[0]), hash);
    assert_eq!(h.collect(&mut roots, false).unwrap().promoted, 2);
    assert_eq!(h.identity_hash(roots[0]), hash);
    assert_eq!(h.fields(roots[0]), Some((42, roots[2])));
    assert_eq!(h.fields(nil), Some((nil, nil)));
    assert!(!h.store(nil, false, 42));
    let old = roots[0];
    h.collect(&mut roots, true).unwrap();
    assert_eq!(roots[0], old);
    h.collect(&mut [], true).unwrap();
    assert_eq!(h.fields(old), None);
    let fresh = h.cons(2, nil).unwrap();
    assert_ne!(h.identity_hash(fresh), hash);
}

#[test]
fn remember_both_promotion_and_mutation() {
    let mut h = ConsSpace::new(8);
    let nil = h.nil();
    let mut roots = [h.cons(2, nil).unwrap()];
    h.collect(&mut roots, false).unwrap();
    let child = h.cons(4, nil).unwrap();
    h.store(roots[0], true, child);
    let stats = h.collect(&mut roots, false).unwrap();
    assert_eq!((stats.copied, stats.promoted), (1, 1));
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 1);
    let old_child = h.fields(roots[0]).unwrap().1;
    assert_eq!(h.fields(old_child), Some((4, nil)));
    let fresh = h.cons(8, nil).unwrap();
    assert!(h.store(old_child, false, fresh));
    for _ in 0..2 {
        assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 1);
        assert_eq!(h.fields(h.fields(old_child).unwrap().0), Some((8, nil)));
    }
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 0);
}

#[test]
fn reject_before_moving_if_promotion_cannot_fit() {
    let mut h = ConsSpace::with_old_capacity(3, 1);
    let mut roots = [h.cons(2, 4).unwrap(), h.cons(6, 8).unwrap()];
    h.collect(&mut roots, false).unwrap();
    let saved = roots;
    assert_eq!(h.collect(&mut roots, false), Err(PromotionFailure));
    assert_eq!(roots, saved);
    assert_eq!(h.fields(roots[1]), Some((6, 8)));
    h.collect(&mut roots[..1], false).unwrap();
    assert_eq!(h.fields(roots[0]), Some((2, 4)));
}

#[test]
fn relocate_string_aliases_then_sweep_old_storage() {
    let mut heap = ConsSpace::new(8);
    let text = "aλ😀\0";
    let word = heap.string(text).unwrap();
    let hash = heap.identity_hash(word).unwrap();
    let pair = heap.cons(word, word).unwrap();
    let mut roots = [word, pair, word];
    for _ in 0..2 {
        let before = roots[0];
        assert_eq!(heap.collect(&mut roots, false).unwrap().string_moves, 1);
        assert_ne!(roots[0], before);
        assert_eq!(heap.string_value(before), None);
        assert_eq!(heap.string_value(roots[0]).as_deref(), Some(text));
        assert_eq!(heap.identity_hash(roots[0]), Some(hash));
        assert_eq!(roots[0], roots[2]);
        assert_eq!(heap.fields(roots[1]), Some((roots[0], roots[0])));
    }
    assert_eq!(
        heap.collect(&mut roots[1..2], true).unwrap().string_moves,
        0
    );
    assert_eq!(heap.string_bytes(), 32);
    heap.collect(&mut [], true).unwrap();
    assert_eq!(heap.string_bytes(), 0);
    assert_eq!(heap.identity_hash(roots[0]), None);
}

#[test]
fn remember_promoted_and_mutated_string_edges() {
    let mut h = ConsSpace::new(8);
    let mut roots = [h.cons(0, 0).unwrap()];
    h.collect(&mut roots, false).unwrap();
    let first = h.string("on promotion").unwrap();
    assert!(h.store(roots[0], false, first));
    assert_eq!(h.collect(&mut roots, false).unwrap().promoted, 1);
    let report = h.collect(&mut roots, false).unwrap();
    assert_eq!((report.scanned_cards, report.string_moves), (1, 1));
    let second = h.string("after promotion").unwrap();
    assert!(h.store(roots[0], true, second));
    for _ in 0..2 {
        let report = h.collect(&mut roots, false).unwrap();
        assert_eq!((report.scanned_cards, report.string_moves), (1, 1));
    }
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 0);
    let (a, b) = h.fields(roots[0]).unwrap();
    assert_eq!(h.string_value(a).as_deref(), Some("on promotion"));
    assert_eq!(h.string_value(b).as_deref(), Some("after promotion"));
}

#[test]
fn repeated_string_promotion_triggers_major_collection() {
    let mut h = ConsSpace::new(8);
    let text = "λ".repeat(1024);
    for _ in 0..200 {
        let mut roots = [h.string(&text).unwrap()];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        assert_eq!(h.string_value(roots[0]).as_deref(), Some(text.as_str()));
        assert!(h.string_bytes() < 80 * 1024);
    }
}
