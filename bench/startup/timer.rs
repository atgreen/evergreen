// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Exclusive wall time on the single REPL thread. Emit only after teardown.
use std::{
    cell::RefCell,
    collections::BTreeMap,
    time::{Duration, Instant},
};

struct Timer {
    since: Instant,
    stage: &'static str,
    phase: &'static str,
    totals: BTreeMap<(&'static str, &'static str), (Duration, usize)>,
}
thread_local! {
    static CLOCK: RefCell<Timer> = RefCell::new(Timer {
        since: Instant::now(), stage:"startup", phase: "other", totals: BTreeMap::new()
    });
}
fn switch(name: &'static str) -> &'static str {
    CLOCK.with_borrow_mut(|t| {
        let now = Instant::now();
        let key = (t.stage, t.phase);
        let entry = t.totals.entry(key).or_default();
        entry.0 += now - t.since;
        t.since = now;
        std::mem::replace(&mut t.phase, name)
    })
}
pub struct Scope(&'static str);
pub fn enter(name: &'static str) -> Scope {
    let parent = switch(name);
    CLOCK.with_borrow_mut(|t| {
        let key = (t.stage, name);
        t.totals.entry(key).or_default().1 += 1
    });
    Scope(parent)
}
impl Drop for Scope {
    fn drop(&mut self) {
        switch(self.0);
    }
}
pub fn start() {
    switch("other");
}
pub fn stage(name: &'static str) {
    switch("other");
    CLOCK.with_borrow_mut(|t| t.stage = name);
}
pub fn report() {
    switch("done");
    CLOCK.with_borrow(|t| {
        for ((stage, name), (duration, count)) in &t.totals {
            eprintln!("{stage}.{name} {} {count}", duration.as_nanos());
        }
    })
}
