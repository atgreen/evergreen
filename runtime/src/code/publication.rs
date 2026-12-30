// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Worker jobs carry window-local indices and generations. Only the
//! window owner touches executable memory or publishes a callable entry.
use super::{Destination, LoadError, Ordering, Verified, Window};
use std::{cell::Cell, collections::BTreeMap, sync::Arc};

#[derive(Default)]
pub(super) struct Version {
    pub(super) baseline: Option<usize>,
    // Exact identity for a guard, any captured identity for a barrier.
    required: Vec<(u32, Option<usize>)>,
    generation: Cell<u64>,
    pub(super) misses: Option<Box<super::helpers::MissLog>>,
    pub(super) retry: super::HelperRetry,
}

impl Version {
    pub(super) fn new(baseline: Option<usize>, required: Vec<(u32, Option<usize>)>) -> Self {
        Self {
            baseline,
            required,
            ..Self::default()
        }
    }

    pub(super) fn available(&self) -> bool {
        self.generation.get() != u64::MAX
    }

    pub(super) fn advance(&self) {
        bump(&self.generation);
    }
}

// Saturation permanently disables promotion for the affected identity.
pub(super) fn bump(counter: &Cell<u64>) {
    counter.set(counter.get().saturating_add(1));
}

#[derive(Debug)]
pub struct Compilation {
    window: Arc<()>,
    pub(super) owner: usize,
    pub(super) generation: u64,
    bindings: BTreeMap<u32, (usize, u64)>,
    // A pinned reader can belong to the caller's imports or a wrapper's
    // private arena slot. Neither identity crosses to the worker.
    pub(super) readers: BTreeMap<u32, (usize, Option<u32>)>,
}

impl Window {
    /// Freeze the source binding and the exact named observations used by
    /// this job. IDs refer to pinned callable identities, independent of tier.
    pub fn begin_compilation(
        &self,
        slot: u32,
        baseline: usize,
        dependencies: &[(u32, usize)],
    ) -> Result<Compilation, LoadError> {
        let mut job = self.body_ticket(baseline)?;
        for &(index, id) in dependencies.iter().chain([&(slot, baseline)]) {
            if self.slot(index)?.load(Ordering::Acquire) != self.callable(id)? {
                return Err(LoadError::Stale);
            }
            let epoch = self.epochs[index as usize].get();
            if epoch == u64::MAX {
                return Err(LoadError::Stale);
            }
            job.bindings.insert(index, (id, epoch));
        }
        Ok(job)
    }

    /// Resolve guards against the original linked unit only. The worker
    /// read immutable revision-one Core, never the current mutable slot.
    /// Preserve the caller ticket and recheck every epoch at publication.
    pub fn capture_linked_guards(
        &self,
        job: &mut Compilation,
        obj: &Verified<'_>,
    ) -> Result<(), LoadError> {
        self.validate_compilation(job)?;
        for (_, patch) in &obj.patches {
            if let Destination::Expected(def, slot) = *patch {
                let id = slot as usize;
                let body = self.bodies.get(id).ok_or(LoadError::Stale)?;
                if slot.checked_add(1) != Some(def)
                    || body.specialized
                    || body.metadata.definition != def
                    || body.metadata.revision != 1
                    || self.slot(slot)?.load(Ordering::Acquire) != self.callable(id)?
                {
                    return Err(LoadError::Stale);
                }
                let epoch = self.epochs[id].get();
                if epoch == u64::MAX {
                    return Err(LoadError::Stale);
                }
                job.bindings.entry(slot).or_insert((id, epoch));
            }
        }
        Ok(())
    }

    pub(super) fn body_ticket(&self, baseline: usize) -> Result<Compilation, LoadError> {
        let body = self.bodies.get(baseline).ok_or(LoadError::Bounds)?;
        if body.len == 0 {
            return Err(LoadError::Stale);
        }
        if body.specialized {
            return Err(LoadError::Resume);
        }
        Ok(Compilation {
            window: self.identity.clone(),
            owner: baseline,
            generation: body.version.generation.get(),
            bindings: BTreeMap::new(),
            readers: BTreeMap::new(),
        })
    }

    pub(super) fn validate_compilation(&self, job: &Compilation) -> Result<(), LoadError> {
        if !Arc::ptr_eq(&self.identity, &job.window) {
            return Err(LoadError::Stale);
        }
        let owner = &self.bodies[job.owner];
        if job.generation == u64::MAX || owner.version.generation.get() != job.generation {
            return Err(LoadError::Stale);
        }
        for (&slot, &(id, epoch)) in &job.bindings {
            if self.epochs[slot as usize].get() != epoch
                || self.slot(slot)?.load(Ordering::Acquire) != self.callable(id)?
            {
                return Err(LoadError::Stale);
            }
        }
        Ok(())
    }

    /// Reject a late compiler result before committing any executable pages.
    /// A body without transfers to T1 can have an independent spill extent.
    pub fn install_compilation(
        &mut self,
        job: &Compilation,
        obj: Verified<'_>,
    ) -> Result<usize, LoadError> {
        // At a managed boundary the guard words live on a separate
        // page. Only the text counts against the available padding.
        let offset = super::entry_padding(obj.text.len(), job.owner);
        self.install_compilation_at_offset(job, obj, offset)
    }

    /// Preserve stale-job and dependency checks in placement experiments.
    pub fn install_compilation_at_offset(
        &mut self,
        job: &Compilation,
        obj: Verified<'_>,
        offset: usize,
    ) -> Result<usize, LoadError> {
        self.validate_compilation(job)?;
        let mut observed = Vec::new();
        for (_, patch) in &obj.patches {
            if let Destination::Expected(_, slot) = patch {
                observed.push(job.bindings.get(slot).ok_or(LoadError::Stale)?.0);
            }
        }
        self.install_at_offset(obj, Some(job.owner), &observed, offset)
    }

    /// Back off a published specialization at a managed boundary. Only
    /// redirect the original callable if it still selects this exact body.
    /// Keep its executable memory and metadata alive like any older version.
    pub fn demote(&mut self, candidate: usize) -> Result<(), LoadError> {
        let target = self.bodies.get(candidate).ok_or(LoadError::Bounds)?;
        let baseline = target.version.baseline.ok_or(LoadError::Resume)?;
        let owner = &self.bodies[baseline];
        let base = self.base.as_ptr().addr();
        owner
            .callable
            .entry
            .compare_exchange(
                base + target.start,
                base + owner.start,
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .map_err(|_| LoadError::Stale)?;
        owner.version.advance();
        super::events::record("demotion", candidate);
        Ok(())
    }

    /// Commit a sealed, registered body. Exclusive window access serializes
    /// the final check with redefinition, including rebinds at managed polls.
    pub fn promote(&mut self, job: Compilation, candidate: usize) -> Result<(), LoadError> {
        self.validate_compilation(&job)?;
        let owner = &self.bodies[job.owner];
        let target = self.bodies.get(candidate).ok_or(LoadError::Bounds)?;
        if target.version.baseline != Some(job.owner) {
            return Err(LoadError::Resume);
        }
        if target.revocation.is_some_and(|(word, _)| {
            // The window owns the pinned guard suffix until teardown.
            unsafe { word.as_ref() }.load(Ordering::Acquire) != 0
        }) {
            return Err(LoadError::Stale);
        }
        for &(slot, expected) in &target.version.required {
            let &(captured, _) = job.bindings.get(&slot).ok_or(LoadError::Stale)?;
            if expected.is_some_and(|id| id != captured) {
                return Err(LoadError::Stale);
            }
        }
        owner.version.advance();
        owner
            .callable
            .entry
            .store(self.base.as_ptr().addr() + target.start, Ordering::Release);
        super::events::record("promotion", candidate);
        Ok(())
    }
}
