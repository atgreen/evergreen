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
}

impl Version {
    pub(super) fn new(baseline: Option<usize>, required: Vec<(u32, Option<usize>)>) -> Self {
        Self {
            baseline,
            required,
            ..Self::default()
        }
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
    owner: usize,
    generation: u64,
    bindings: BTreeMap<u32, (usize, u64)>,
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
        let body = self.bodies.get(baseline).ok_or(LoadError::Bounds)?;
        if body.specialized {
            return Err(LoadError::Resume);
        }
        let mut job = Compilation {
            window: self.identity.clone(),
            owner: baseline,
            generation: body.version.generation.get(),
            bindings: BTreeMap::new(),
        };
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

    fn validate_compilation(&self, job: &Compilation) -> Result<(), LoadError> {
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
        self.validate_compilation(job)?;
        let mut observed = Vec::new();
        let mut independent = obj.metadata.osr_entries.is_empty();
        for (_, patch) in &obj.patches {
            match patch {
                Destination::Expected(_, slot) => {
                    observed.push(job.bindings.get(slot).ok_or(LoadError::Stale)?.0);
                }
                Destination::Resume(..)
                | Destination::Inline(_)
                | Destination::ReturnBarrier(_) => independent = false,
                _ => {}
            }
        }
        if independent && observed.is_empty() {
            let a = &self.bodies[job.owner].metadata;
            let b = &obj.metadata;
            if a.definition != b.definition
                || a.revision != b.revision
                || a.arity != b.arity
                || a.rest_start != b.rest_start
            {
                return Err(LoadError::Resume);
            }
            return self.install_body(obj, Some(job.owner), &[], false, 0);
        }
        self.install_specialized(obj, job.owner, &observed)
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
        Ok(())
    }
}
