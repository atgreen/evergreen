// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Optional feedback policy. Estimates only schedule work. They never
//! authorize tracing an incomplete snapshot or moving an unindexed region.

use super::REGION;

#[derive(Default)]
pub(super) struct Policy {
    pub(super) adaptive: bool,
    pub(super) pause_us: Option<u128>,
    pub(super) lead: usize,
    // Microseconds per copied byte, incoming card and reindexed owner.
    costs: Option<[f64; 3]>,
}

#[derive(Clone, Copy, Debug)]
pub(in crate::heap) struct Candidate {
    pub(super) base: usize,
    pub(super) bytes: usize,
    pub(super) cards: usize,
    pub(super) suffix: usize,
}

impl Candidate {
    fn units(self) -> [f64; 3] {
        [
            self.bytes.max(1) as f64,
            self.cards.max(1) as f64,
            self.suffix.max(1) as f64,
        ]
    }
}

impl Policy {
    pub(super) fn configured() -> Self {
        #[cfg(target_family = "wasm")]
        use crate::host as std;
        Self {
            adaptive: std::env::var("EGCL_GROVE_POLICY").as_deref() == Ok("adaptive"),
            pause_us: std::env::var("EGCL_GROVE_PAUSE_US")
                .ok()
                .and_then(|s| s.parse().ok()),
            ..Self::default()
        }
    }

    pub(super) fn observe_trace(
        &mut self,
        bytes: usize,
        duration_us: u128,
        interval_us: u128,
        budget: usize,
    ) {
        let predicted = ((bytes as u128).saturating_mul(duration_us) / interval_us.max(1))
            .min((budget / 2) as u128) as usize;
        self.lead = if self.adaptive && self.lead > 0 {
            (3 * self.lead + predicted) / 4
        } else {
            predicted
        };
    }

    pub(super) fn threshold(&self, budget: usize, headroom: usize, reserve: usize) -> usize {
        let normal = budget - self.lead.min(budget / 2);
        if !self.adaptive {
            return normal;
        }
        // Start earlier near the logical heap limit. Avoid a zero trigger
        // that would start an epoch after every minor with no promotion.
        normal.min(headroom.saturating_sub(reserve).max(1))
    }

    pub(super) fn observe_move(&mut self, c: Candidate, times: [u128; 3]) {
        let units = c.units();
        let sample = std::array::from_fn(|i| times[i].max(1) as f64 / units[i]);
        self.costs = Some(match self.costs {
            None => sample,
            Some(old) => std::array::from_fn(|i| 0.75 * old[i] + 0.25 * sample[i]),
        });
    }

    pub(super) fn predict_us(&self, c: Candidate) -> Option<u128> {
        let costs = self.costs?;
        Some(
            c.units()
                .iter()
                .zip(costs)
                .map(|(u, rate)| u * rate)
                .sum::<f64>()
                .ceil() as u128,
        )
    }

    fn efficiency(&self, c: Candidate) -> f64 {
        // On cold start, a card represents 512 scanned bytes. Approximate
        // a reindexed descriptor as one cache line until measured.
        let cost = self
            .predict_us(c)
            .unwrap_or_else(|| c.bytes as u128 + 512 * c.cards as u128 + 64 * c.suffix as u128);
        (REGION - c.bytes) as f64 / cost.max(1) as f64
    }

    pub(super) fn select(&self, candidates: impl Iterator<Item = Candidate>) -> Option<Candidate> {
        candidates
            .filter(|c| c.bytes < REGION / 2)
            .max_by(|&a, &b| {
                if self.adaptive {
                    self.efficiency(a)
                        .total_cmp(&self.efficiency(b))
                        .then_with(|| b.base.cmp(&a.base))
                } else {
                    (b.bytes, b.base).cmp(&(a.bytes, a.base))
                }
            })
    }

    pub(super) fn veto(
        &self,
        c: Candidate,
        headroom: usize,
        elapsed_us: u128,
    ) -> Option<&'static str> {
        if self.adaptive {
            if headroom < c.bytes {
                return Some("move_headroom");
            }
            if let Some(limit) = self.pause_us
                && elapsed_us.saturating_add(self.predict_us(c).unwrap_or(0)) >= limit
            {
                return Some("pause_budget");
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn promotion_rate_and_reserve_advance_capture() {
        let mut p = Policy {
            adaptive: true,
            ..Default::default()
        };
        p.observe_trace(100, 30, 100, 100);
        assert_eq!(p.threshold(100, 200, 25), 70);
        assert_eq!(p.threshold(100, 60, 25), 35);
        assert_eq!(p.threshold(100, 10, 25), 1);
        p.observe_trace(10000, 100, 1, 100);
        assert_eq!(p.lead, 35);
    }

    #[test]
    fn observed_repair_cost_can_outweigh_live_bytes() {
        let thin = Candidate {
            base: 1,
            bytes: 100,
            cards: 500,
            suffix: 4,
        };
        let dense = Candidate {
            base: 2,
            bytes: 200,
            cards: 5,
            suffix: 4,
        };
        let choices = [thin, dense];
        let mut p = Policy::default();
        assert_eq!(p.select(choices.into_iter()).unwrap().base, 1);
        p.adaptive = true;
        p.observe_move(dense, [20, 50, 4]);
        assert_eq!(p.select(choices.into_iter()).unwrap().base, 2);
        p.pause_us = Some(100);
        assert_eq!(p.veto(dense, 500, 0), None);
        assert_eq!(p.veto(dense, 500, 30), Some("pause_budget"));
        assert_eq!(p.veto(dense, 100, 0), Some("move_headroom"));
    }
}
