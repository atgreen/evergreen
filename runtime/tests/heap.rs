// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#![cfg_attr(
    target_family = "wasm",
    feature(custom_test_frameworks, test),
    test_runner(wasm_test::runner),
    reexport_test_harness_main = "test_main"
)]
#[cfg(target_family = "wasm")]
#[path = "wasm/harness.rs"]
mod wasm_test;

use egcl_runtime::abi::FIRST_INSTANCE_LAYOUT;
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
fn weak_hash_keys_do_not_follow_reused_nursery_addresses() {
    let mut heap = ConsSpace::new(4);
    let dead = heap.cons(2, 4).unwrap();
    let dead_hash = heap.identity_hash(dead).unwrap();
    let mut roots = [heap.cons(6, 8).unwrap(), heap.string("live").unwrap()];
    let hashes = roots.map(|key| heap.identity_hash(key).unwrap());
    // Duplicate lookups must leave just one weak record per key.
    assert_eq!(roots.map(|key| heap.identity_hash(key).unwrap()), hashes);
    heap.collect(&mut roots, false).unwrap();
    assert_eq!(roots.map(|key| heap.identity_hash(key).unwrap()), hashes);
    let transient = heap.string("unreachable").unwrap();
    heap.identity_hash(transient).unwrap();
    let report = heap.collect(&mut roots, false).unwrap();
    assert_eq!((report.promoted, report.string_moves), (1, 1));
    assert_eq!(roots.map(|key| heap.identity_hash(key).unwrap()), hashes);
    let reused = heap.cons(10, 12).unwrap();
    assert_eq!(reused, dead);
    assert_ne!(heap.identity_hash(reused).unwrap(), dead_hash);
    heap.collect(&mut roots, true).unwrap();
    assert_eq!(roots.map(|key| heap.identity_hash(key).unwrap()), hashes);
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
    let hashes = roots.map(|key| h.identity_hash(key).unwrap());
    assert_eq!(h.collect(&mut roots, false), Err(PromotionFailure));
    assert_eq!(roots, saved);
    assert_eq!(roots.map(|key| h.identity_hash(key).unwrap()), hashes);
    assert_eq!(h.fields(roots[1]), Some((6, 8)));
    h.collect(&mut roots[..1], false).unwrap();
    assert_eq!(h.identity_hash(roots[0]), Some(hashes[0]));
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

#[test]
fn instance_layout_and_bounds() {
    use egcl_runtime::abi::{INSTANCE_TAG, TAG_MASK};
    let mut heap = ConsSpace::new(1);
    for id in 0..FIRST_INSTANCE_LAYOUT {
        assert!(heap.instance(id, &[]).is_none());
    }
    let empty = heap.instance(FIRST_INSTANCE_LAYOUT, &[]).unwrap();
    assert_eq!(empty & TAG_MASK as usize, INSTANCE_TAG as usize);
    assert_eq!(heap.slot(empty, 0), None);
    assert!(!heap.store_slot(empty, 0, 2));
    assert!(heap.instance(FIRST_INSTANCE_LAYOUT, &[2]).is_none());
    let id = FIRST_INSTANCE_LAYOUT + 0x8001_0000;
    let full = heap.instance(id, &[10, 12]).unwrap();
    assert_eq!(heap.instance_layout(full), Some(id));
    assert_eq!(heap.slot(full, 1), Some(12));
    for index in [2, usize::MAX] {
        assert_eq!(heap.slot(full, index), None);
        assert!(!heap.store_slot(full, index, 42));
    }
    let string = heap.string("leaf").unwrap();
    for other in [string, heap.nil(), 0, INSTANCE_TAG as usize] {
        assert_eq!(heap.instance_layout(other), None);
        assert!(!heap.store_slot(other, 0, 2));
    }
    assert_eq!(heap.string_value(string).as_deref(), Some("leaf"));
    assert_eq!(heap.string_bytes(), 32);
}

#[test]
fn mixed_cycle_keeps_aliases_and_hashes_until_sweep() {
    let mut heap = ConsSpace::new(2);
    let text = heap.string("shared").unwrap();
    let left = heap.instance(FIRST_INSTANCE_LAYOUT, &[0, text]).unwrap();
    let link = heap.cons(left, text).unwrap();
    let right = heap
        .instance(FIRST_INSTANCE_LAYOUT + 1, &[link, left, 0])
        .unwrap();
    assert!(heap.store_slot(left, 0, right));
    assert!(heap.store_slot(right, 2, right));
    let hash = heap.identity_hash(right).unwrap();
    let mut roots = [left, left];
    for i in 0..3 {
        let before = roots[0];
        let report = heap.collect(&mut roots, i == 2).unwrap();
        assert_eq!(report.string_moves, usize::from(i != 2));
        assert_eq!(report.instance_moves, 2 * usize::from(i != 2));
        assert_eq!(roots[0] != before, i != 2);
        assert_eq!(roots[0], roots[1]);
        let left = roots[0];
        let right = heap.slot(left, 0).unwrap();
        let text = heap.slot(left, 1).unwrap();
        let link = heap.slot(right, 0).unwrap();
        assert_eq!(heap.slot(right, 1), Some(left));
        assert_eq!(heap.slot(right, 2), Some(right));
        assert_eq!(heap.fields(link), Some((left, text)));
        assert_eq!(heap.identity_hash(right), Some(hash));
        assert_eq!(heap.string_value(text).as_deref(), Some("shared"));
    }
    // A dead young instance pointing into the old cycle is not a root.
    let old = roots[0];
    let right = heap.slot(old, 0).unwrap();
    heap.instance(FIRST_INSTANCE_LAYOUT + 2, &[old]).unwrap();
    heap.collect(&mut [], true).unwrap();
    assert_eq!(heap.identity_hash(right), None);
    assert_eq!(heap.instance_layout(old), None);
    assert_eq!(heap.string_bytes(), 0);
}

#[test]
fn instance_cards_cover_promotion_and_both_sides_of_boundary() {
    let mut heap = ConsSpace::new(4);
    let mut roots = [heap.instance(FIRST_INSTANCE_LAYOUT, &[0; 128]).unwrap()];
    heap.collect(&mut roots, false).unwrap();
    let link = heap.cons(roots[0], 0).unwrap();
    assert!(heap.store_slot(roots[0], 62, link));
    heap.collect(&mut roots, false).unwrap();
    let owner = roots[0];
    let fresh = heap.instance(FIRST_INSTANCE_LAYOUT + 1, &[42]).unwrap();
    let string = heap.string("young").unwrap();
    // Slot zero follows the header. Slots 62 and 63 straddle a card.
    assert!(heap.store_slot(owner, 63, fresh));
    assert!(heap.store_slot(owner, 64, string));
    let report = heap.collect(&mut roots, false).unwrap();
    assert_eq!(report.scanned_cards, 2);
    let old_pair = heap.slot(owner, 62).unwrap();
    assert_eq!(heap.fields(old_pair), Some((owner, 0)));
    assert_ne!(heap.slot(owner, 63), Some(fresh));
    assert_eq!(heap.collect(&mut roots, true).unwrap().scanned_cards, 1);
    let child = heap.slot(owner, 63).unwrap();
    assert_eq!(heap.slot(child, 0), Some(42));
    assert_eq!(
        heap.string_value(heap.slot(owner, 64).unwrap()).as_deref(),
        Some("young")
    );
    assert_eq!(heap.collect(&mut roots, false).unwrap().scanned_cards, 0);

    let inner = heap.instance(FIRST_INSTANCE_LAYOUT + 1, &[child]).unwrap();
    assert!(heap.store(old_pair, true, inner));
    for _ in 0..2 {
        assert_eq!(heap.collect(&mut roots, false).unwrap().scanned_cards, 1);
        assert_eq!(heap.slot(heap.fields(old_pair).unwrap().1, 0), Some(child));
    }
    let dead = heap.instance(FIRST_INSTANCE_LAYOUT + 1, &[0]).unwrap();
    assert!(heap.store_slot(owner, 127, dead));
    assert_eq!(heap.collect(&mut [], true).unwrap().scanned_cards, 0);
}

#[test]
fn promotion_preflight_traces_instance_slots_before_moving() {
    let mut heap = ConsSpace::with_old_capacity(2, 1);
    let a = heap.cons(2, 4).unwrap();
    let b = heap.cons(6, 8).unwrap();
    let mut roots = [heap.instance(FIRST_INSTANCE_LAYOUT, &[a, b]).unwrap()];
    heap.collect(&mut roots, false).unwrap();
    let saved = roots[0];
    let hash = heap.identity_hash(saved).unwrap();
    assert_eq!(heap.collect(&mut roots, false), Err(PromotionFailure));
    assert_eq!(roots[0], saved);
    assert_eq!(heap.fields(heap.slot(saved, 1).unwrap()), Some((6, 8)));
    assert!(heap.store_slot(saved, 1, 0));
    assert_eq!(heap.collect(&mut roots, false).unwrap().promoted, 1);
    assert_eq!(heap.identity_hash(roots[0]), Some(hash));
    assert_eq!(heap.fields(heap.slot(roots[0], 0).unwrap()), Some((2, 4)));
}

#[test]
fn forward_minimum_size_objects_once_and_keep_identity() {
    let mut heap = ConsSpace::new(4);
    let objects = [
        heap.instance(FIRST_INSTANCE_LAYOUT, &[]).unwrap(),
        heap.vector(0, heap.nil()).unwrap(),
        heap.octets(0, 0).unwrap(),
        heap.string("").unwrap(),
    ];
    let hashes = objects.map(|key| heap.identity_hash(key).unwrap());
    let mut roots = objects.repeat(3);
    for major in [false, true] {
        let prior = roots.clone();
        let report = heap.collect(&mut roots, major).unwrap();
        assert_eq!(report.instance_moves, 1);
        assert_eq!(report.vector_moves, 2);
        assert_eq!(report.string_moves, 1);
        for (i, &key) in roots.iter().enumerate() {
            assert_ne!(key, prior[i]);
            assert_eq!(key, roots[i % objects.len()]);
            assert_eq!(heap.identity_hash(key), Some(hashes[i % objects.len()]));
        }
        assert_eq!(heap.string_value(roots[3]).as_deref(), Some(""));
    }
    heap.collect(&mut [], true).unwrap();
    for key in roots {
        assert_eq!(heap.identity_hash(key), None);
    }
}

#[test]
fn vector_cycles_and_card_boundaries() {
    let mut heap = ConsSpace::new(4);
    let vector = heap.vector(65, heap.nil()).unwrap();
    let hash = heap.identity_hash(vector).unwrap();
    let obj = heap.instance(FIRST_INSTANCE_LAYOUT, &[vector]).unwrap();
    assert!(heap.store_element(vector, 0, obj));
    assert!(heap.store_element(vector, 64, vector));
    let mut roots = [vector];
    for i in 0..2 {
        let before = roots[0];
        let report = heap.collect(&mut roots, false).unwrap();
        assert_eq!((report.instance_moves, report.vector_moves), (1, 1));
        let v = roots[0];
        assert_ne!(v, before);
        assert_eq!(heap.element(v, 64), Some(v));
        assert_eq!(heap.identity_hash(v), Some(hash));
        let slot = heap.element(v, 0).unwrap();
        assert_eq!(heap.slot(slot, 0), Some(v));
        if i == 0 {
            let text = heap.string("young").unwrap();
            assert!(heap.store_element(v, 61, text));
        }
    }
    let old = roots[0];
    let pair = heap.cons(42, old).unwrap();
    assert!(heap.store_element(old, 62, pair));
    assert!(heap.store_element(old, 63, pair));
    for n in [2, 1, 0] {
        let report = heap.collect(&mut roots, false).unwrap();
        assert_eq!(report.scanned_cards, n);
        let text = heap.element(old, 61).unwrap();
        assert_eq!(heap.string_value(text).as_deref(), Some("young"));
        let link = heap.element(old, 62).unwrap();
        assert_eq!(heap.element(old, 63), Some(link));
        assert_eq!(heap.fields(link), Some((42, old)));
    }
    heap.collect(&mut [], true).unwrap();
    assert_eq!(heap.identity_hash(old), None);
    assert_eq!(heap.element(old, 64), None);
}

#[test]
fn alternate_write_generations_across_collections() {
    let mut h = ConsSpace::new(8);
    let nil = h.nil();
    let mut roots = [h.vector(2, nil).unwrap()];
    for _ in 0..2 {
        h.collect(&mut roots, false).unwrap();
    }
    let old = roots[0];
    let child = h.vector(1, nil).unwrap();
    assert!(h.store_element(old, 0, child));
    assert!(h.store_element(child, 0, old));
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 1);

    // Only OLD is rooted. Write to a survivor after both an old owner
    // and a fresh owner, then cross the promotion boundary again.
    let survivor = h.element(old, 0).unwrap();
    let fresh = h.vector(1, nil).unwrap();
    assert!(h.store_element(old, 1, fresh));
    assert!(h.store_element(survivor, 0, old));
    assert!(h.store_element(fresh, 0, survivor));
    assert!(h.store_element(survivor, 0, fresh));
    assert!(h.store_element(old, 1, nil));
    for _ in 0..2 {
        h.collect(&mut roots, false).unwrap();
        let a = h.element(old, 0).unwrap();
        let b = h.element(a, 0).unwrap();
        assert_ne!(a, b);
        assert_ne!(b, old);
        assert_eq!(h.element(b, 0), Some(a));
    }
}

#[test]
fn remember_forwarded_aliases_on_every_card() {
    let mut h = ConsSpace::new(8);
    let nil = h.nil();
    let mut roots = [h.vector(130, nil).unwrap(), h.cons(nil, nil).unwrap()];
    h.collect(&mut roots, false).unwrap();
    h.collect(&mut roots, false).unwrap();
    let [owner, pair] = roots;
    let text = h.string("shared").unwrap();
    let child = h.cons(42, text).unwrap();
    // Each kind of forwarding hit must suffice on its own card.
    assert!(h.store_element(owner, 0, text));
    assert!(h.store_element(owner, 64, child));
    assert!(h.store_element(owner, 128, text));
    assert!(h.store_element(owner, 129, child));
    assert!(h.store(pair, false, text));
    assert!(h.store(pair, true, child));
    // Forward both children through roots before any old card is visited.
    let mut all = [owner, pair, text, child];
    assert_eq!(h.collect(&mut all, false).unwrap().scanned_cards, 4);
    // Only the remembered edges keep the children alive at promotion.
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 4);
    let (promoted_text, promoted_child) = h.fields(pair).unwrap();
    assert_ne!(promoted_text, all[2]);
    assert_ne!(promoted_child, all[3]);
    assert_eq!(h.string_value(promoted_text).as_deref(), Some("shared"));
    assert_eq!(h.fields(promoted_child), Some((42, promoted_text)));
    assert_eq!(h.element(owner, 0), Some(promoted_text));
    assert_eq!(h.element(owner, 64), Some(promoted_child));
    assert_eq!(h.element(owner, 128), Some(promoted_text));
    assert_eq!(h.element(owner, 129), Some(promoted_child));
    assert_eq!(h.collect(&mut roots, false).unwrap().scanned_cards, 0);
}

#[test]
fn vector_shape_and_storage_domains() {
    let mut heap = ConsSpace::new(1);
    assert!(heap.vector(usize::MAX, 0).is_none());
    for n in [0, 1, 2, 3] {
        let v = heap.vector(n, 42).unwrap();
        assert_eq!(heap.instance_layout(v), None);
        assert_eq!(heap.slot(v, 0), None);
        assert!(!heap.store_slot(v, 0, 20));
        for index in 0..n {
            assert_eq!(heap.element(v, index), Some(42));
        }
        for index in [n, usize::MAX] {
            assert!(!heap.store_element(v, index, 22));
            assert_eq!(heap.element(v, index), None);
        }
    }
    for value in [
        heap.instance(FIRST_INSTANCE_LAYOUT, &[0]).unwrap(),
        heap.string("s").unwrap(),
        heap.nil(),
    ] {
        assert_eq!(heap.element(value, 0), None);
        assert!(!heap.store_element(value, 0, 42));
    }
}

#[test]
fn promoted_vector_remembers_only_cards_with_survivors() {
    let mut heap = ConsSpace::new(128);
    let mut roots = [heap.vector(129, 42).unwrap()];
    heap.collect(&mut roots, false).unwrap();
    // Two header words leave 62 elements on the first card. The middle
    // card holds only fixnums. The last card has three elements and padding.
    let indices = (0..62).chain(126..129);
    for i in indices.clone() {
        let child = heap.cons(i * 2, roots[0]).unwrap();
        assert!(heap.store_element(roots[0], i, child));
    }
    // The owner promotes on the first pass. Every child must be forwarded
    // even when an earlier slot on its card already required remembering.
    for cards in [0, 2, 0] {
        let report = heap.collect(&mut roots, false).unwrap();
        assert_eq!(report.scanned_cards, cards);
        for i in indices.clone() {
            let child = heap.element(roots[0], i).unwrap();
            assert_eq!(heap.fields(child), Some((i * 2, roots[0])));
        }
        for i in 62..126 {
            assert_eq!(heap.element(roots[0], i), Some(42));
        }
    }
}

#[test]
fn pending_slot_buffers_survive_worklist_growth_and_forwarding_hits() {
    let mut h = ConsSpace::new(4);
    let parent = h.vector(513, h.nil()).unwrap();
    let mut hashes = Vec::new();
    for i in 0..512 {
        let child = h.instance(FIRST_INSTANCE_LAYOUT, &[parent, i * 2]).unwrap();
        hashes.push(h.identity_hash(child).unwrap());
        assert!(h.store_element(parent, i, child));
    }
    // Refer to the first child while its scan is still pending. The
    // worklist has grown several times since its address was published.
    assert!(h.store_element(parent, 512, h.element(parent, 0).unwrap()));
    let mut roots = [parent];
    for major in [false, false, true] {
        h.collect(&mut roots, major).unwrap();
        let v = roots[0];
        assert_eq!(h.element(v, 512), h.element(v, 0));
        for (i, &hash) in hashes.iter().enumerate() {
            let child = h.element(v, i).unwrap();
            assert_eq!(h.identity_hash(child), Some(hash));
            assert_eq!(h.slot(child, 0), Some(v));
            assert_eq!(h.slot(child, 1), Some(i * 2));
        }
    }
}

/// Keep allocation and collection outside the lookup timer. Run the same
/// test source against both runtime libraries for a paired comparison.
#[test]
#[ignore = "manual identity table lookup benchmark"]
fn identity_lookup_after_promotion() {
    for count in [1024, 65536] {
        let mut heap = ConsSpace::new(count);
        let mut roots: Vec<_> = (0..count)
            .map(|i| heap.cons(i * 2, heap.nil()).unwrap())
            .collect();
        let ids: Vec<_> = roots
            .iter()
            .map(|&v| heap.identity_hash(v).unwrap())
            .collect();
        heap.collect(&mut roots, false).unwrap();
        heap.collect(&mut roots, false).unwrap();
        for (&key, &id) in roots.iter().zip(&ids) {
            assert_eq!(heap.identity_hash(key), Some(id));
        }

        // An odd stride visits each element once per pass over a power of two.
        let lookups = 1usize << 22;
        let start = std::time::Instant::now();
        let mut sum = 0u64;
        for i in 0..lookups {
            let key = roots[(i.wrapping_mul(4051)) & (count - 1)];
            sum += u64::from(heap.identity_hash(key).unwrap());
        }
        let elapsed = start.elapsed().as_nanos();
        assert_eq!(
            sum,
            ids.iter().map(|&v| u64::from(v)).sum::<u64>() * (lookups / count) as u64
        );
        println!("lookup {count} {lookups} {elapsed}");
    }
}

#[test]
fn promoted_tail_on_later_card_keeps_young_car() {
    let mut h = ConsSpace::new(128);
    let nil = h.nil();
    let mut roots = vec![nil; 33];
    for root in &mut roots {
        *root = h.cons(nil, nil).unwrap();
    }
    for _ in 0..2 {
        h.collect(&mut roots, false).unwrap();
    }
    // The first card points to a tail that will move onto the second.
    let tail = h.cons(nil, nil).unwrap();
    assert!(h.store(roots[0], true, tail));
    h.collect(&mut roots, false).unwrap();
    let tail = h.fields(roots[0]).unwrap().1;
    let child = h.cons(42, nil).unwrap();
    assert!(h.store(tail, false, child));
    h.collect(&mut roots, false).unwrap();
    // Only the promoted tail now points to the surviving child.
    h.collect(&mut roots, false).unwrap();
    let tail = h.fields(roots[0]).unwrap().1;
    let child = h.fields(tail).unwrap().0;
    assert_eq!(h.fields(child), Some((42, nil)));
}

#[test]
fn store_only_to_published_cons_cells() {
    let mut heap = ConsSpace::new(4);
    let cell = heap.cons(2, 4).unwrap();
    let unpublished = cell + egcl_runtime::abi::ALIGNMENT as usize;
    for invalid in [heap.nil(), cell ^ 1, unpublished] {
        assert!(!heap.store(invalid, false, 6));
        assert!(!heap.store(invalid, true, 8));
    }
    assert_eq!(heap.fields(cell), Some((2, 4)));
    assert!(heap.store(cell, false, 10));
    assert!(heap.store(cell, true, 12));
    assert_eq!(heap.fields(cell), Some((10, 12)));
    let mut roots = [cell];
    for _ in 0..2 {
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(heap.fields(roots[0]), Some((10, 12)));
    }
    assert_ne!(roots[0], cell);
    assert!(!heap.store(cell, true, 14));
}
