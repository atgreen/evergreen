// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Per-execution-thread flight recorder. Only static labels and scalar
//! values enter the ring. Neither addresses nor Lisp objects escape.
use crate::time::Instant;
use std::{
    cell::RefCell,
    collections::{BTreeMap, VecDeque},
    fmt::Write,
};
const LIMIT: usize = 4096;

struct Event {
    ns: u128,
    duration_ns: u128,
    kind: &'static str,
    value: usize,
}
#[derive(Default)]
struct Recorder {
    active: bool,
    origin: Option<Instant>,
    events: VecDeque<Event>,
    dropped: usize,
    deopts_at_return: u128,
}
thread_local! {static LOG: RefCell<Recorder> = RefCell::default();}

pub(super) fn begin() -> Option<Instant> {
    LOG.with_borrow(|r| (r.active || super::flight::active()).then(Instant::now))
}

pub(super) fn record(kind: &'static str, value: usize) {
    finish(kind, value, None);
}

pub(super) fn finish(kind: &'static str, value: usize, start: Option<Instant>) {
    super::flight::emit(kind, value, start);
    LOG.with_borrow_mut(|r| {
        if !r.active {
            return;
        }
        if kind == "deopts-at-return" {
            r.deopts_at_return += value as u128;
        }
        let now = Instant::now();
        let ns = now.duration_since(*r.origin.get_or_insert(now)).as_nanos();
        let duration_ns = now.duration_since(start.unwrap_or(now)).as_nanos();
        if r.events.len() == LIMIT {
            r.events.pop_front();
            r.dropped += 1;
        }
        r.events.push_back(Event {
            ns,
            duration_ns,
            kind,
            value,
        });
    });
}

pub(super) fn control(command: &str) -> String {
    LOG.with_borrow_mut(|r| {
        let mut out = String::new();
        match command {
            "flight" => return super::flight::snapshot(false),
            "triggered" => return super::flight::snapshot(true),
            "kick" => super::flight::kick(),
            "start" => {
                r.origin.get_or_insert_with(Instant::now);
                r.events.reserve(LIMIT - r.events.len());
                r.active = true;
            }
            "stop" => r.active = false,
            "reset" => {
                r.events.clear();
                r.dropped = 0;
                r.deopts_at_return = 0;
                r.origin = Some(Instant::now());
            }
            "count" => return r.events.len().to_string(),
            "json" => {
                write!(
                    out,
                    "{{\"dropped\":{},\"deopts_at_return\":{},\"events\":[",
                    r.dropped, r.deopts_at_return
                )
                .unwrap();
                for (i, e) in r.events.iter().enumerate() {
                    if i > 0 {
                        out.push(',')
                    }
                    write!(
                        out,
                        "{{\"ns\":{},\"duration_ns\":{},\"kind\":\"{}\",\"value\":{}}}",
                        e.ns, e.duration_ns, e.kind, e.value
                    )
                    .unwrap();
                }
                out.push_str("]}");
            }
            "summary" => {
                let mut counts = BTreeMap::new();
                for e in &r.events {
                    let entry = counts.entry(e.kind).or_insert((0usize, 0u128));
                    entry.0 += 1;
                    entry.1 += e.duration_ns;
                }
                writeln!(out, "{} events, {} dropped", r.events.len(), r.dropped).unwrap();
                for (kind, (n, ns)) in counts {
                    writeln!(out, "{kind} {n} ({ns} ns)").unwrap()
                }
            }
            "report" => {
                for e in &r.events {
                    writeln!(
                        out,
                        "{} ns +{} ns {} {}",
                        e.ns, e.duration_ns, e.kind, e.value
                    )
                    .unwrap()
                }
            }
            _ => {}
        }
        out
    })
}

#[test]
fn bounded_chronological_recording() {
    control("reset");
    control("start");
    for n in 0..LIMIT + 2 {
        record("install", n)
    }
    control("stop");
    record("gc", 7);
    assert_eq!(control("count"), LIMIT.to_string());
    assert!(
        control("report")
            .lines()
            .next()
            .unwrap()
            .ends_with("install 2")
    );
    assert!(control("json").starts_with("{\"dropped\":2,"));
    assert!(control("summary").contains("install 4096"));
    control("reset");
    assert_eq!(control("count"), "0");
}

#[test]
fn exit_total_survives_eviction_until_reset() {
    control("reset");
    control("start");
    record("deopts-at-return", 8);
    for n in 0..LIMIT {
        record("install", n);
    }
    record("deopts-at-return", 3);
    control("stop");
    record("deopts-at-return", 4);
    let log = control("json");
    assert!(log.contains("\"deopts_at_return\":11,"));
    assert_eq!(log.matches("\"kind\":\"deopts-at-return\"").count(), 1);
    control("reset");
    assert!(control("json").contains("\"deopts_at_return\":0,"));
}
