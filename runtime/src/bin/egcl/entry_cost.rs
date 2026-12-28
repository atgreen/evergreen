// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Online ranking and optional workload estimates for saved live entries.
//! Only hints cross processes. Requests always come from live checkpoints.
#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
use super::LiveRequest;
use std::{
    collections::BTreeMap,
    time::{Duration, Instant},
};

const INTERVAL: u32 = 16_384;
const STALE: Duration = Duration::from_millis(50);

struct Cost {
    revision: u32,
    name: String,
    calls: u32,
    samples: u64,
}

struct Observation {
    request: LiveRequest,
    heat: u32,
    time: Instant,
    interval: Option<Duration>,
    waiting: bool,
}

pub(super) struct Entries {
    costs: BTreeMap<u32, Cost>,
    recent: BTreeMap<u32, Observation>,
}

impl Entries {
    pub(super) fn read(text: &str) -> Result<Self, String> {
        let mut rows = text.lines();
        if rows.next() != Some("EGCL-ENTRY-2") {
            return Err("expected EGCL-ENTRY-2 profile, retrain with train_entries.py".into());
        }
        let mut costs = BTreeMap::new();
        for (i, row) in rows.enumerate() {
            let invalid = || format!("invalid entry profile line {}", i + 2);
            let mut fields = row.split('\t');
            let mut number = || {
                fields
                    .next()
                    .and_then(|s| s.parse::<u32>().ok())
                    .ok_or_else(invalid)
            };
            let id = number()?;
            let revision = number()?;
            let calls = number()?;
            let samples = u64::from(number()?);
            let inclusive = u64::from(number()?);
            let name = fields.next().ok_or_else(invalid)?.to_owned();
            if fields.next().is_some()
                || id == 0
                || calls == 0
                || samples == 0
                || samples > inclusive
                || name.is_empty()
                || costs
                    .insert(
                        id,
                        Cost {
                            revision,
                            calls,
                            samples,
                            name,
                        },
                    )
                    .is_some()
            {
                return Err(invalid());
            }
        }
        if costs.is_empty() {
            return Err("empty entry profile".into());
        }
        Ok(Self {
            costs,
            recent: BTreeMap::new(),
        })
    }

    pub(super) fn clear(&mut self) {
        self.recent.clear();
    }

    pub(super) fn observe(&mut self, request: LiveRequest, name: &str, heat: u32, now: Instant) {
        let id = request.definition;
        let previous = self.recent.remove(&id);
        let Some(cost) = self.costs.get(&id) else {
            return;
        };
        if cost.name != name || cost.revision != request.revision || heat >= cost.calls {
            return;
        }
        let interval = previous
            .filter(|p| p.request == request && heat.checked_sub(p.heat) == Some(INTERVAL))
            .map(|p| now.duration_since(p.time).max(Duration::from_micros(1)));
        self.recent.insert(
            id,
            Observation {
                request,
                heat,
                time: now,
                interval,
                waiting: true,
            },
        );
    }

    pub(super) fn choose(&mut self, now: Instant, service: Duration) -> Option<LiveRequest> {
        let mut best = None;
        for (&id, p) in &self.recent {
            let age = now.duration_since(p.time);
            if !p.waiting || age >= STALE {
                continue;
            }
            // Even an instant compilation needs another sampled entry to link.
            // Include calls spent queued and compiling, rounding to checkpoints.
            let steps = p.interval.map_or(1, |gap| {
                ((age + service).as_nanos() / gap.as_nanos() + 1).min(u32::MAX as u128) as u32
            });
            let cost = &self.costs[&id];
            let left = cost
                .calls
                .saturating_sub(p.heat)
                .saturating_sub(steps.saturating_mul(INTERVAL));
            if left != 0 {
                let score = cost.samples as f64 * left as f64 / cost.calls as f64;
                if best.is_none_or(|(old, _)| score > old) {
                    best = Some((score, id));
                }
            }
        }
        let p = self.recent.get_mut(&best?.1)?;
        p.waiting = false;
        Some(p.request)
    }
}

#[test]
fn remaining_exclusive_cost_and_worker_delay() {
    let mut queue =
        Entries::read("EGCL-ENTRY-2\n1\t1\t200000\t5\t500\tA\n2\t1\t100000\t60\t70\tB").unwrap();
    let a = LiveRequest {
        definition: 1,
        revision: 1,
        operation: None,
        epoch: 2,
    };
    let b = LiveRequest { definition: 2, ..a };
    let now = Instant::now();
    let ms = Duration::from_millis(1);
    queue.observe(a, "A", 32768, now);
    queue.observe(b, "B", 32768, now);
    assert_eq!(queue.choose(now, ms), Some(b));
    queue.observe(b, "B", 49152, now + ms);
    assert_eq!(queue.choose(now + ms, ms * 4), Some(a));
    assert_eq!(queue.choose(now + STALE + ms, ms), None);
    queue.observe(a, "wrong", 32768, now);
    queue.observe(LiveRequest { revision: 2, ..b }, "B", 32768, now);
    assert_eq!(queue.choose(now, ms), None);
    assert!(Entries::read("EGCL-ENTRY-2\n1\t1\t50000\t5\t2\tA").is_err());
}

// Between entry checkpoints the worker may be restoring or compiling.
// Retain only the latest observation per internal definition. Calls times
// capped T1 text size estimates work without favoring huge cold branches.
#[derive(Default)]
pub(super) struct Internal(BTreeMap<u32, (LiveRequest, u64, Instant)>);

impl Internal {
    pub(super) fn observe(&mut self, request: LiveRequest, heat: u32, bytes: usize, now: Instant) {
        let work = u64::from(heat) * bytes.min(8192) as u64;
        self.0.insert(request.definition, (request, work, now));
    }

    pub(super) fn choose(&mut self, now: Instant) -> Option<LiveRequest> {
        self.0
            .retain(|_, (_, _, seen)| now.duration_since(*seen) < STALE);
        let &(request, _, _) = self.0.values().max_by_key(|(_, work, _)| *work)?;
        self.0.remove(&request.definition);
        Some(request)
    }

    pub(super) fn clear(&mut self) {
        self.0.clear();
    }
}

#[test]
fn internal_work_discounts_accessors_and_expires_old_observations() {
    let now = Instant::now();
    let lookup = LiveRequest {
        definition: 1,
        revision: 1,
        operation: None,
        epoch: 1,
    };
    let accessor = LiveRequest {
        definition: 2,
        ..lookup
    };
    let huge = LiveRequest {
        definition: 3,
        ..lookup
    };
    let mut jobs = Internal::default();
    jobs.observe(accessor, 16 * INTERVAL, 256, now);
    jobs.observe(lookup, 8 * INTERVAL, 4096, now);
    jobs.observe(huge, 2 * INTERVAL, 100_000, now);
    assert_eq!(jobs.choose(now), Some(lookup));
    assert_eq!(jobs.choose(now), Some(huge));
    assert_eq!(jobs.choose(now + STALE), None);

    let revised = LiveRequest { epoch: 2, ..lookup };
    jobs.observe(lookup, 8 * INTERVAL, 4096, now);
    jobs.observe(revised, 2 * INTERVAL, 1024, now);
    assert_eq!(jobs.choose(now), Some(revised));
    assert_eq!(jobs.choose(now), None);
    jobs.observe(accessor, 3 * INTERVAL, 512, now);
    jobs.clear();
    assert_eq!(jobs.choose(now), None);
}
