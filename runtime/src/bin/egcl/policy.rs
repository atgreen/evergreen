// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Owner-only adaptive scheduling at managed invocation boundaries.
#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
use egcl_runtime::{abi::PROFILE_ENTRY, code::profile::Site};
use std::{
    collections::BTreeMap,
    time::{Duration, Instant},
};

const HOT_LOOP: u32 = 16384;
const STALE: Duration = Duration::from_millis(250);

#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd)]
pub(super) enum Origin {
    Saved,
    Helper,
    SelectiveHelper,
    GenericHelper,
}

#[derive(Default, Clone, Copy)]
struct Counts {
    calls: u32,
    edges: u32,
}

impl Counts {
    fn trigger(self, scale: u32) -> Option<(&'static str, u32)> {
        if self.calls >= 1024 * scale {
            return Some(("entry", self.calls));
        }
        if self.edges >= HOT_LOOP * scale {
            return Some(("backedge", self.edges));
        }
        let total = self.calls.saturating_add(self.edges);
        (self.calls >= 128 * scale && total >= 16384 * scale).then_some(("combined", total))
    }

    fn work(self) -> u64 {
        // The thresholds decide eligibility. Rank competing functions by
        // recent calls and loop iterations without discounting hot loops.
        u64::from(self.calls) + u64::from(self.edges)
    }
}

struct History {
    hot_loop: bool,
    work: u64,
    last: Instant,
    rate: f64,
}

pub(super) struct Choice<'a> {
    pub origin: Origin,
    pub site: Site,
    pub name: &'a str,
    pub heat: u32,
    pub trigger: &'static str,
}

pub(super) struct Policy {
    previous: Instant,
    history: BTreeMap<(Origin, u32, u32), History>,
    scale: u32,
}

impl Policy {
    pub fn new(now: Instant) -> Self {
        Self {
            previous: now,
            history: BTreeMap::new(),
            scale: 1,
        }
    }

    // A hot loop seen at an earlier input boundary is eligible for
    // entry compilation with operand and call-target profiles.
    pub(super) fn recurring_loop(&self, definition: u32, revision: u32, now: Instant) -> bool {
        self.history
            .get(&(Origin::Helper, definition, revision))
            .is_some_and(|h| h.hot_loop && now.duration_since(h.last) < STALE)
    }

    // An environment change discards an accepted job and joins its worker.
    // Give that revision a fresh scheduling window even if the join took
    // longer than STALE. Preserve the measured work and rate.
    pub fn retry_cancelled(
        &mut self,
        (definition, origin): (u32, Origin),
        revision: u32,
        now: Instant,
    ) {
        if let Some(h) = self.history.get_mut(&(origin, definition, revision)) {
            h.last = now;
        }
    }

    // Iterate sorted site records from each arena. The worker can be busy
    // across multiple snapshots. Track activity even while it is occupied.
    pub fn choose<'a>(
        &mut self,
        now: Instant,
        busy: bool,
        rows: impl Iterator<Item = (Origin, Site, u32, &'a str)>,
        ready: impl Fn(&Choice<'_>) -> bool,
    ) -> Option<Choice<'a>> {
        let elapsed = now.duration_since(self.previous).as_secs_f64().max(0.001);
        self.previous = now;
        let mut rows = rows.peekable();
        let mut best = None;
        let mut high = 0.0;
        let mut waiting = 0;
        while let Some((origin, site, count, name)) = rows.next() {
            let key = (origin, site.definition, site.revision);
            let mut counts = Counts::default();
            let mut add = |s: Site, value: u32| {
                if s.kind == PROFILE_ENTRY {
                    counts.calls = value;
                } else {
                    counts.edges = counts.edges.saturating_add(value);
                }
            };
            add(site, count);
            while let Some((_, s, value, _)) =
                rows.next_if(|(o, s, _, _)| (*o, s.definition, s.revision) == key)
            {
                add(s, value);
            }
            let work = counts.work();
            let h = self.history.entry(key).or_insert(History {
                hot_loop: false,
                work: 0,
                last: now,
                rate: 0.0,
            });
            h.hot_loop = counts.edges >= HOT_LOOP;
            if work != h.work {
                let delta = work.checked_sub(h.work).unwrap_or(work);
                h.rate = delta as f64 / elapsed;
                h.last = now;
                h.work = work;
            }
            let age = now.duration_since(h.last);
            if age >= STALE {
                continue;
            }
            let Some((trigger, heat)) = counts.trigger(1) else {
                continue;
            };
            let choice = Choice {
                origin,
                site,
                name,
                heat,
                trigger,
            };
            if !ready(&choice) {
                continue;
            }
            waiting += 1;
            if busy {
                continue;
            }
            let Some((trigger, heat)) = counts.trigger(self.scale) else {
                continue;
            };
            let score = h.rate / (1.0 + age.as_secs_f64() * 20.0);
            if score > high {
                best = Some(Choice {
                    trigger,
                    heat,
                    ..choice
                });
                high = score;
            }
        }
        // No job queue. Use the number of other eligible bodies while
        // compiling as pressure, and relax on each available boundary.
        self.scale = if busy {
            (1 + waiting).min(4)
        } else {
            (self.scale / 2).max(1)
        };
        best
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Origin::{Helper, Saved};
    use egcl_runtime::abi::PROFILE_BACKEDGE;

    fn row(origin: Origin, operation: u32, count: u32) -> (Origin, Site, u32, &'static str) {
        (
            origin,
            Site {
                definition: 1,
                revision: 1,
                operation,
                kind: if operation == 0 {
                    PROFILE_ENTRY
                } else {
                    PROFILE_BACKEDGE
                },
            },
            count,
            "same",
        )
    }

    #[test]
    fn only_recent_hot_helper_loops_prefer_entry_compilation() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        for (origin, heat) in [(Saved, HOT_LOOP), (Helper, HOT_LOOP - 1), (Helper, HOT_LOOP)] {
            let rows = [row(origin, 1, heat)];
            p.choose(t, true, rows.into_iter(), |_| true);
            assert_eq!(p.recurring_loop(1, 1, t), origin == Helper && heat == HOT_LOOP);
        }
        assert!(!p.recurring_loop(1, 2, t));
        assert!(!p.recurring_loop(1, 1, t + STALE));
    }

    #[test]
    fn rank_hot_loops_and_calls_by_recent_executions() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        let rows = [row(Saved, 0, 10_000), row(Helper, 1, 100_000)];
        let first = p.choose(t, false, rows.into_iter(), |_| true).unwrap();
        assert_eq!((first.origin, first.trigger), (Helper, "backedge"));

        // The next interval favors calls even though the loop still
        // has a larger cumulative count.
        let next = [row(Saved, 0, 20_000), row(Helper, 1, 101_000)];
        let second = p
            .choose(
                t + Duration::from_millis(10),
                false,
                next.into_iter(),
                |_| true,
            )
            .unwrap();
        assert_eq!((second.origin, second.trigger), (Saved, "entry"));
    }

    #[test]
    fn combine_multiple_loops_only_inside_one_body() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        let mut rows = [
            row(Saved, 0, 800),
            row(Saved, 1, 8000),
            row(Helper, 2, 8000),
        ];
        assert!(p.choose(t, false, rows.into_iter(), |_| true).is_none());
        rows[2].0 = Saved;
        let c = p.choose(t, false, rows.into_iter(), |_| true).unwrap();
        assert_eq!((c.trigger, c.heat), ("combined", 16800));
        assert!(p.choose(t, false, rows.into_iter(), |_| false).is_none());
    }

    #[test]
    fn discard_inactive_bursts_and_rank_recent_deltas() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        let burst = row(Saved, 0, 100_000);
        assert!(p.choose(t, true, [burst].into_iter(), |_| true).is_none());
        assert!(
            p.choose(t + STALE, false, [burst].into_iter(), |_| true)
                .is_none()
        );
        let rows = [row(Saved, 0, 100_001), row(Helper, 0, 1200)];
        let c = p
            .choose(t + STALE, false, rows.into_iter(), |_| true)
            .unwrap();
        assert_eq!(c.origin, Helper);
    }

    #[test]
    fn cancellation_refreshes_only_the_accepted_revision() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        let mut old = row(Helper, 1, 20_000);
        old.1.revision = 2;
        let rows = [row(Saved, 0, 1024), row(Helper, 1, 16_384), old];
        let c = p.choose(t, false, rows.into_iter(), |_| true).unwrap();
        assert_eq!(c.site.revision, 2);
        let retry = t + STALE * 2;
        p.retry_cancelled((c.site.definition, c.origin), c.site.revision, retry);
        assert!(
            p.choose(retry, false, rows[..2].iter().copied(), |_| true)
                .is_none()
        );
        let c = p.choose(retry, false, rows.into_iter(), |_| true).unwrap();
        assert_eq!((c.origin, c.site.revision, c.heat), (Helper, 2, 20_000));
        assert!(
            p.choose(retry + STALE, false, rows.into_iter(), |_| true)
                .is_none()
        );
    }

    #[test]
    fn pressure_relaxes_and_saturated_counters_do_not_wrap() {
        let t = Instant::now();
        let mut p = Policy::new(t);
        let rows = [row(Saved, 0, 1024)];
        assert!(p.choose(t, true, rows.into_iter(), |_| true).is_none());
        assert!(p.choose(t, false, rows.into_iter(), |_| true).is_none());
        assert_eq!(
            p.choose(t, false, rows.into_iter(), |_| true)
                .unwrap()
                .trigger,
            "entry"
        );
        let loops = [row(Saved, 1, u32::MAX), row(Saved, 2, 42)];
        let c = p.choose(t, false, loops.into_iter(), |_| true).unwrap();
        assert_eq!((c.trigger, c.heat), ("backedge", u32::MAX));
    }
}
