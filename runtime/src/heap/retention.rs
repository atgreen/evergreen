// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A bounded, non-moving inspection of a quiescent heap. No diagnostic
//! handle is registered. All temporary words die before Lisp can resume.
use super::{
    ConsSpace,
    objects::{Objects, View},
};
use crate::time::Instant;
use crate::abi::{CALLABLE_LAYOUT, FIRST_INSTANCE_LAYOUT, SIMPLE_VECTOR_LAYOUT, SYMBOL_LAYOUT};
use std::{
    collections::HashSet,
    fmt::Write,
    time::Duration,
};

struct Node {
    value: usize,
    parent: Option<usize>,
    label: &'static str,
    index: usize,
}

impl ConsSpace {
    pub(crate) fn retaining_path(
        &self,
        target: usize,
        roots: impl Iterator<Item = (&'static str, usize, usize)>,
        limit: usize,
    ) -> String {
        let start = Instant::now();
        let mut nodes = Vec::new();
        let mut seen = HashSet::new();
        let mut work = 0;
        let mut weak = false;
        let mut limited = false;
        let mut found = None;
        // Count scanned edges including immediates and duplicates. In
        // particular, a single huge vector cannot defeat the budget.
        let mut visit = |nodes: &mut Vec<Node>, node: Node| {
            if work >= limit || (work % 128 == 0 && start.elapsed() >= Duration::from_millis(50)) {
                limited = true;
                return false;
            }
            work += 1;
            let value = node.value;
            if value == self.nil()
                || !(Objects::object_tag(value) || self.fields(value).is_some())
                || !seen.insert(value)
            {
                return true;
            }
            nodes.push(node);
            if value == target {
                found = Some(nodes.len() - 1);
                return false;
            }
            true
        };
        'search: {
            for (label, index, value) in roots {
                if !visit(
                    &mut nodes,
                    Node {
                        label,
                        index,
                        value,
                        parent: None,
                    },
                ) {
                    break 'search;
                }
            }
            let mut cursor = 0;
            while cursor < nodes.len() {
                let value = nodes[cursor].value;
                let parent = Some(cursor);
                cursor += 1;
                if let Some((car, cdr)) = self.fields(value) {
                    // Weak hash handles are conses whose referents reside
                    // outside the traced fields. Never enqueue a referent.
                    weak |= self.weak_value(value) == Some(target);
                    for (label, value) in [("car", car), ("cdr", cdr)] {
                        if !visit(
                            &mut nodes,
                            Node {
                                value,
                                parent,
                                label,
                                index: 0,
                            },
                        ) {
                            break 'search;
                        }
                    }
                } else if let Some(view @ View::Slots(words)) = self.objects.view(value) {
                    let label = match words[0].0[0] as u32 {
                        CALLABLE_LAYOUT => "closure-environment",
                        SIMPLE_VECTOR_LAYOUT => "vector",
                        SYMBOL_LAYOUT => "symbol",
                        id if id >= FIRST_INSTANCE_LAYOUT => "instance",
                        _ => "slot",
                    };
                    for (index, value) in view.fields().enumerate() {
                        if !visit(
                            &mut nodes,
                            Node {
                                value,
                                parent,
                                label,
                                index,
                            },
                        ) {
                            break 'search;
                        }
                    }
                }
            }
        }
        let mut out = String::new();
        if let Some(mut i) = found {
            let mut path = Vec::new();
            // Keep both the root and the last edges of a long path.
            loop {
                let node = &nodes[i];
                if path.len() < 63 || node.parent.is_none() {
                    path.push(node);
                }
                let Some(p) = node.parent else { break };
                i = p;
            }
            out.push_str("Strong path");
            for (i, node) in path.iter().rev().enumerate() {
                if i == 1 && path.len() == 64 {
                    out.push_str(" -> ...");
                }
                let _ = write!(out, " -> {}[{}]", node.label, node.index);
            }
        } else if limited {
            out.push_str("Search limit reached");
        } else {
            out.push_str("No strong path from inspected roots");
        }
        if weak {
            out.push_str(" (weak edge ignored)");
        }
        let _ = write!(
            out,
            " edges={work} objects={} pause-us={}",
            nodes.len(),
            start.elapsed().as_micros()
        );
        out
    }
}

#[test]
fn weak_handle_is_not_a_retaining_edge() {
    let mut heap = ConsSpace::new(32);
    let nil = heap.nil();
    let token = heap.cons(nil, nil).unwrap();
    let target = heap.cons(nil, nil).unwrap();
    assert!(heap.register_weak(token, target));
    let roots = [("cache", 0, token)];
    let path = heap.retaining_path(target, roots.into_iter(), 100);
    assert!(path.contains("No strong path") && path.contains("weak edge ignored"));
    let mut roots = [token];
    heap.collect(&mut roots, true).unwrap();
    assert!(heap.weak_value(roots[0]).is_none());
}
