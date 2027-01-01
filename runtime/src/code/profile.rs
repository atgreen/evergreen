// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! T1 writes approximate counts directly into non-executable site records.
//! Only the window owner takes snapshots, between managed invocations.
use super::helpers::Assumption;
use super::{Callable, Compilation, LoadError, Window};
use crate::abi::*;
use std::mem::{offset_of, size_of};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Site {
    pub definition: u32,
    pub revision: u32,
    pub operation: u32,
    pub kind: u32,
}

// No Rust references to these records may survive entry into managed code.
// x86-64 claims dynamic keys with CMPXCHG and AArch64 with LDXR/STXR.
// Counts are approximate aligned 32-bit words. The window has one mutator.
#[repr(C, align(64))]
#[derive(Default, Debug, Clone, PartialEq, Eq)]
pub struct Counts {
    pub heat: u32,
    // Entry/backedge templates touch only heat. Their unused sampling
    // cursor holds retired heat so diagnostics still span all epochs.
    next_or_prior: u32,
    pub keys: [u64; 4],
    pub hits: [u32; 4],
    pub other: u32,
    seed: u32,
}

const _: () = {
    assert!(offset_of!(Callable, version) == CALLABLE_VERSION_OFFSET as usize);
    assert!(size_of::<Counts>() == PROFILE_STRIDE as usize);
    assert!(offset_of!(Counts, next_or_prior) == 4);
    assert!(offset_of!(Counts, keys) == PROFILE_KEYS as usize);
    assert!(offset_of!(Counts, hits) == PROFILE_COUNTS as usize);
    assert!(offset_of!(Counts, other) == PROFILE_OTHER as usize);
    assert!(offset_of!(Counts, seed) == PROFILE_SEED as usize);
};

impl Site {
    pub(super) fn initial(self) -> Counts {
        Counts {
            next_or_prior: u32::from(hot_threshold(self.kind).is_none()),
            seed: self.definition.rotate_left(5) ^ self.operation ^ self.revision.rotate_left(17),
            ..Counts::default()
        }
    }
}

fn hot_threshold(kind: u32) -> Option<u32> {
    match kind {
        PROFILE_ENTRY => Some(1024),
        PROFILE_BACKEDGE => Some(16384),
        _ => None,
    }
}

pub(super) struct InvokeSample {
    pub hits: usize,
    pub total: usize,
    pub site: usize,
    pub definition: usize,
    pub callee: usize,
}

impl Counts {
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub(super) fn bytes(&self) -> [u8; 64] {
        // The repr(C) integer fields occupy exactly 64 bytes, with no padding.
        const _: () = assert!(offset_of!(Counts, seed) == 60 && size_of::<Counts>() == 64);
        unsafe { std::ptr::from_ref(self).cast::<[u8; 64]>().read() }
    }

    // Only for unsampled entry and backedge sites.
    pub(super) fn cumulative_heat(&self) -> u32 {
        self.next_or_prior.saturating_add(self.heat)
    }

    fn retire_heat(&mut self) {
        self.next_or_prior = self.cumulative_heat();
        self.heat = 0;
    }
}

impl Window {
    /// Quiescent input boundary. Restart both promotion thresholds and
    /// the generated low-bit checkpoint cadence. Preserve tag feedback.
    pub fn begin_workload(&mut self) {
        for (site, &offset) in &self.profiles {
            if hot_threshold(site.kind).is_some() {
                // SAFETY: exclusive owner access to a pinned, aligned RW
                // counter. No references cross a managed invocation.
                let counts = unsafe { &mut *self.base.as_ptr().add(offset).cast::<Counts>() };
                if counts.heat != 0 {
                    counts.retire_heat();
                }
            }
        }
        if let Some(arena) = &mut self.helpers {
            arena.code.begin_workload();
        }
    }

    /// Called only while the single mutator is suspended in a cold
    /// helper exit. Keep diagnostic totals and other helpers' heat.
    pub(super) fn retire_helper_heat(&mut self, definition: u32) {
        let start = Site {
            definition,
            revision: 0,
            operation: 0,
            kind: 0,
        };
        for (site, &offset) in self.profiles.range(start..) {
            if site.definition != definition {
                break;
            }
            if hot_threshold(site.kind).is_some() {
                // SAFETY: initialized, pinned RW counter under exclusive ownership.
                unsafe { (*self.base.as_ptr().add(offset).cast::<Counts>()).retire_heat() };
            } else if matches!(site.kind, PROFILE_TAGS | PROFILE_LAYOUT | PROFILE_CALL) {
                // A named target can trigger an integer inline. Start its
                // window with the operand window so stale target hits cannot
                // qualify a call before its first fresh tag sample.
                // SAFETY: same exclusive access as the heat counters above.
                unsafe {
                    self.base
                        .as_ptr()
                        .add(offset)
                        .cast::<Counts>()
                        .write(site.initial())
                };
            }
        }
    }

    /// Iterate active counters in definition/revision order. Multiple
    /// loops in one function contribute to the same backedge total.
    pub fn tiering_counts(&self) -> impl Iterator<Item = (Site, u32)> + '_ {
        self.profiles.iter().filter_map(|(&site, &offset)| {
            hot_threshold(site.kind)?;
            // SAFETY: only the window owner examines initialized counters
            // between managed invocations. Never return a reference to one.
            let heat = unsafe { (*self.base.as_ptr().add(offset).cast::<Counts>()).heat };
            (heat != 0).then_some((site, heat))
        })
    }

    /// Non-consuming snapshot at a managed invocation boundary. Keep
    /// observations live for diagnostics and subsequent compilation.
    pub fn hot_sites(&self) -> Vec<(Site, u32)> {
        self.tiering_counts()
            .filter(|(site, heat)| *heat >= hot_threshold(site.kind).unwrap())
            .collect()
    }

    /// Full instrumentation covers the saved entry itself. A sparse
    /// archive instruments library helpers only.
    pub fn has_entry_profile(&self, slot: usize) -> bool {
        self.metadata(slot).is_some_and(|meta| {
            self.profiles.contains_key(&Site {
                definition: meta.definition,
                revision: meta.revision,
                operation: 0,
                kind: PROFILE_ENTRY,
            })
        })
    }

    // Each loader checks site uniqueness within the object. Reinstalling
    // a revision reuses its records. Publish new offsets only after RX.
    pub(super) fn profile_offset(
        &self,
        site: Site,
        start: usize,
        fresh: &mut Vec<(Site, usize)>,
    ) -> Result<usize, super::LoadError> {
        if let Some(&offset) = self.profiles.get(&site) {
            return Ok(offset);
        }
        Self::fresh_profile_offset(site, start, fresh)
    }

    pub(super) fn fresh_profile_offset(
        site: Site,
        start: usize,
        fresh: &mut Vec<(Site, usize)>,
    ) -> Result<usize, super::LoadError> {
        let offset = start + fresh.len() * size_of::<Counts>();
        if offset > super::WINDOW - size_of::<Counts>() {
            return Err(super::LoadError::Memory);
        }
        fresh.push((site, offset));
        Ok(offset)
    }

    // The loader has made the aligned suffix containing these offsets RW.
    pub(super) unsafe fn initialize_profiles(&mut self, fresh: &[(Site, usize)]) {
        for &(site, offset) in fresh {
            unsafe {
                self.base
                    .as_ptr()
                    .add(offset)
                    .cast::<Counts>()
                    .write(site.initial())
            };
        }
    }

    // Select at most one named or indirect target per job. Keep overflow and
    // stale keys in the denominator, just as for other type guards.
    pub(super) fn helper_invoke(&self, owner: usize) -> Option<InvokeSample> {
        let revision = self.bodies.get(owner)?.metadata.revision;
        self.revision_sites(u32::try_from(owner + 1).ok()?, revision)
            .filter(|(site, _)| matches!(site.kind, PROFILE_INVOKE | PROFILE_CALL))
            .filter_map(|(site, &offset)| {
                // SAFETY: the owner is between managed invocations. Only
                // pinned code and copied integers survive the snapshot.
                let row = unsafe { &*self.base.as_ptr().add(offset).cast::<Counts>() };
                let total =
                    row.hits.iter().map(|&x| u64::from(x)).sum::<u64>() + u64::from(row.other);
                let (&token, hits) = row
                    .keys
                    .iter()
                    .zip(row.hits)
                    .max_by_key(|(_, hits)| *hits)?;
                let definition = (token >> 32) as u32;
                let index = definition
                    .checked_sub(HELPER_DEFINITION_BIT)?
                    .checked_sub(1)? as usize;
                let body = self.bodies.get(index)?;
                if index == owner || body.specialized || body.callable.version != token {
                    return None;
                }
                Some(InvokeSample {
                    hits: hits as usize,
                    total: total as usize,
                    site: site.operation as usize,
                    definition: definition as usize,
                    callee: self.callable(index).ok()?,
                })
            })
            .max_by_key(|row| row.hits)
    }

    fn revision_sites(
        &self,
        definition: u32,
        revision: u32,
    ) -> impl Iterator<Item = (&Site, &usize)> {
        let start = Site {
            definition,
            revision,
            operation: 0,
            kind: 0,
        };
        let end = Site {
            operation: u32::MAX,
            kind: u32::MAX,
            ..start
        };
        self.profiles.range(start..=end)
    }

    fn arithmetic_profile(
        &self,
        definition: u32,
        revision: u32,
    ) -> impl Iterator<Item = (Site, &Counts)> {
        self.operand_profile(definition, revision, false)
    }

    fn operand_profile(
        &self,
        definition: u32,
        revision: u32,
        layouts: bool,
    ) -> impl Iterator<Item = (Site, &Counts)> {
        self.revision_sites(definition, revision)
            .filter(move |(site, _)| {
                site.kind == PROFILE_TAGS || (layouts && site.kind == PROFILE_LAYOUT)
            })
            .filter_map(|(&site, &offset)| {
                // SAFETY: the sole owner is stopped at a sampled entry or
                // between invocations. The loader aligned and initialized
                // each record before publishing it.
                let counts = unsafe { &*self.base.as_ptr().add(offset).cast::<Counts>() };
                (counts.heat != 0).then_some((site, counts))
            })
    }

    /// Copy observations without consuming heat or retaining heap pointers.
    pub fn arithmetic_profile_batch(&self, definition: u32, revision: u32) -> String {
        Self::encode_batch(
            self.arithmetic_profile(definition, revision)
                .map(|(site, counts)| (site, counts.clone()))
                .collect(),
        )
    }

    pub fn arithmetic_heat(&self, definition: u32, revision: u32) -> u64 {
        self.arithmetic_profile(definition, revision)
            .map(|(_, counts)| u64::from(counts.heat))
            .sum()
    }

    /// Freeze operation, fixnum-pair hits and total samples as triples
    /// for the Lisp selector. Token one is the normalized (0, 0) pair.
    pub fn arithmetic_samples(&self, definition: u32, revision: u32) -> Vec<usize> {
        self.operand_rows(definition, revision, None)
    }

    // Helper requests include mixed fixnum/single and heap-pair counts.
    // Filter failed sites independently of fresh sample counts.
    pub(super) fn operand_rows(
        &self,
        definition: u32,
        revision: u32,
        helper: Option<&super::publication::Version>,
    ) -> Vec<usize> {
        let mut rows = Vec::new();
        for (site, counts) in self.operand_profile(definition, revision, helper.is_some()) {
            // A failed fixnum guess need not rule out a fresh window
            // of double operands at the same operation (or vice versa).
            let suppress = |assumption| {
                helper.is_some_and(|v| {
                    v.retry == super::HelperRetry::Generic
                        || v.misses
                            .as_ref()
                            .is_some_and(|log| log.contains(site.operation, assumption))
                })
            };
            let suppress_double = suppress(Assumption::Double);
            let suppress_words = suppress(Assumption::U16Vector);
            let suppress_string = suppress(Assumption::String);
            let suppress_vector = suppress(Assumption::SimpleVector);
            let suppress = suppress(Assumption::FixnumOrOctets);
            let mut total = counts.other as usize;
            let mut eligible = 0;
            let mut secondary = 0;
            let mut tertiary = 0;
            let mut strings = 0;
            for (&key, hits) in counts.keys.iter().zip(counts.hits) {
                let hits = hits as usize;
                // Each operation has one opcode. The same row carries
                // octet, simple-vector, u16 and string hits for arrays or
                // fixnum, mixed and heap pairs for arithmetic.
                if site.kind == PROFILE_LAYOUT {
                    if key == 1 + u64::from(OCTET_VECTOR_LAYOUT) && !suppress {
                        eligible += hits;
                    } else if key == 1 + u64::from(SIMPLE_VECTOR_LAYOUT) && !suppress_vector {
                        secondary += hits;
                    } else if key == 1 + u64::from(U16_VECTOR_LAYOUT) && !suppress_words {
                        tertiary += hits;
                    } else if key == 1 + u64::from(STRING_LAYOUT) && !suppress_string {
                        strings += hits;
                    }
                } else if key == 1 && !suppress {
                    eligible += hits;
                } else if key == 1 + u64::from(SINGLE_TAG)
                    || key == 1 + (u64::from(SINGLE_TAG) << 4)
                {
                    secondary += hits;
                } else if !suppress_double && key == 1 + 17 * u64::from(HEAP_TAG) {
                    // Both nibbles name heap objects. Only the emitted
                    // layout checks can prove these are doubles.
                    tertiary += hits;
                }
                total += hits;
            }
            rows.extend([site.operation as usize, eligible, total]);
            if helper.is_some() {
                rows.extend([secondary, tertiary, strings]);
            }
        }
        // Only a first attempt guesses fixnum at unsampled operations. A
        // retry follows a logged miss, possibly at a sampled operation
        // whose non-fixnum result feeds an unsampled one. Operation 0
        // tells the compiler to use only sampled evidence.
        if helper.is_some_and(|v| v.retry != super::HelperRetry::Initial) {
            rows.extend([0, 0, 0, 0, 0, 0]);
        }
        rows
    }

    pub fn awaiting_arithmetic_samples(&self, site: Site, heat: u32, min_samples: u32) -> bool {
        if min_samples == 0 || heat >= 16384 {
            return false;
        }
        let mut rows = self
            .arithmetic_profile(site.definition, site.revision)
            .peekable();
        rows.peek().is_some()
            && rows.all(|(_, counts)| {
                counts
                    .hits
                    .iter()
                    .fold(counts.other, |a, &b| a.saturating_add(b))
                    < min_samples
            })
    }

    /// Between native invocations, admit a hot T1 entry using accumulated
    /// counters. A cold probe consumes no observations. Only the owner and
    /// its captured dependencies contribute to this compilation epoch.
    pub fn hot_compilation(
        &mut self,
        slot: u32,
        id: usize,
        dependencies: &[(u32, usize)],
    ) -> Result<Option<(Compilation, Site, u32, String)>, LoadError> {
        self.sampled_compilation(slot, id, dependencies, 0)
    }

    /// Let active arithmetic sites accumulate usable evidence before
    /// consuming their epoch. A rarely taken arithmetic branch must not
    /// keep the entire function in T1 indefinitely.
    pub fn sampled_compilation(
        &mut self,
        slot: u32,
        id: usize,
        dependencies: &[(u32, usize)],
        min_samples: u32,
    ) -> Result<Option<(Compilation, Site, u32, String)>, LoadError> {
        let body = self.bodies.get(id).ok_or(LoadError::Bounds)?;
        if body.specialized || self.entry(id) != Some(self.base.as_ptr().addr() + body.start) {
            return Ok(None);
        }
        let owner = &body.metadata;
        let trigger = self
            .revision_sites(owner.definition, owner.revision)
            .find_map(|(&site, &offset)| {
                let threshold = hot_threshold(site.kind)?;
                // The window owner is outside native execution. Each record
                // was initialized at this aligned offset during installation.
                let heat = unsafe { (*self.base.as_ptr().add(offset).cast::<Counts>()).heat };
                (heat >= threshold).then_some((site, heat))
            });
        let Some((site, heat)) = trigger else {
            return Ok(None);
        };
        if self.awaiting_arithmetic_samples(site, heat, min_samples) {
            return Ok(None);
        }
        let job = self.begin_compilation(slot, id, dependencies)?;
        let mut revisions = vec![(owner.definition, owner.revision)];
        for &(_, dep) in dependencies {
            let m = &self.bodies[dep].metadata;
            revisions.push((m.definition, m.revision));
        }
        let rows = self.take_profiles(|s| revisions.contains(&(s.definition, s.revision)));
        Ok(Some((job, site, heat, Self::encode_batch(rows))))
    }

    /// Serialize one owner-drained epoch for the Lisp optimizer.
    pub fn drain_profile_batch(&mut self) -> String {
        Self::encode_batch(self.drain_profiles())
    }

    fn encode_batch(rows: Vec<(Site, Counts)>) -> String {
        let mut batch = String::from("(:egcl-profile 1");
        for (site, counts) in rows {
            batch.push_str(&format!(
                " ({} {} {} {} {} {}",
                site.definition,
                site.revision,
                site.operation,
                site.kind,
                counts.heat,
                counts.other
            ));
            for (key, hits) in counts.keys.into_iter().zip(counts.hits) {
                if hits != 0 {
                    batch.push_str(&format!(" ({key} {hits})"));
                }
            }
            batch.push(')');
        }
        batch.push(')');
        batch
    }

    /// Freeze one batch in stable site order. Reopen the four buckets for
    /// new targets each epoch. Never retain a pointer into the code window.
    pub fn drain_profiles(&mut self) -> Vec<(Site, Counts)> {
        self.take_profiles(|_| true)
    }

    fn take_profiles(&mut self, include: impl Fn(&Site) -> bool) -> Vec<(Site, Counts)> {
        self.profiles
            .iter()
            .filter(|(site, _)| include(site))
            .map(|(&site, &offset)| {
                // Exclusive window access. Every offset was allocated, initialized
                // and aligned in the RW suffix by the loader.
                let live = unsafe { &mut *self.base.as_ptr().add(offset).cast::<Counts>() };
                let mut empty = site.initial();
                empty.seed = live.seed;
                let mut counts = std::mem::replace(live, empty);
                if hot_threshold(site.kind).is_some() {
                    counts.heat = counts.cumulative_heat();
                    counts.next_or_prior = 0;
                }
                (site, counts)
            })
            .collect()
    }
}

#[test]
fn retiring_workload_heat_preserves_diagnostics_and_sampling_cursor() {
    let mut site = Site {
        definition: 1,
        revision: 1,
        operation: 0,
        kind: PROFILE_ENTRY,
    };
    for kind in [PROFILE_ENTRY, PROFILE_BACKEDGE] {
        site.kind = kind;
        let mut counts = site.initial();
        counts.heat = u32::MAX - 1;
        counts.retire_heat();
        assert_eq!(counts.heat, 0);
        assert_eq!(counts.cumulative_heat(), u32::MAX - 1);
        counts.heat = 10;
        counts.retire_heat();
        assert_eq!(counts.cumulative_heat(), u32::MAX);
    }
    site.kind = PROFILE_TAGS;
    assert_eq!(site.initial().next_or_prior, 1);
}
