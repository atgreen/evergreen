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
