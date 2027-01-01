// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Trace pinned code and movable literals as one graph. A helper's private
//! literal slots are edges from that helper, not independent roots.
use super::*;
#[cfg(target_family = "wasm")]
use crate::host as std;
use std::collections::HashMap;

impl Arena {
    /// The pinned callable of the body containing PC. A heap object that
    /// holds it keeps that body through a full collection.
    pub(in crate::code) fn callable_at(&self, pc: usize) -> Option<usize> {
        let bodies = &self.code.bodies;
        let off = pc.checked_sub(self.code.base.as_ptr().addr())?;
        let id = bodies.partition_point(|b| b.start <= off).checked_sub(1)?;
        (off - bodies[id].start <= bodies[id].len).then(|| self.code.callable(id).ok()).flatten()
    }

    pub(in crate::code) fn trace_code(
        &self,
        heap: &ConsSpace,
        mut roots: Vec<usize>,
        pcs: &[usize],
    ) -> Vec<bool> {
        let bodies = &self.code.bodies;
        let mut live = vec![false; bodies.len()];
        let mut pins = HashMap::with_capacity(bodies.len());
        let mut edges = vec![Vec::new(); bodies.len()];
        let mut owned = vec![false; self.used as usize];
        let mut records = vec![None; bodies.len()];
        for r in self.recording.iter().flatten() {
            records[r.id] = Some(r);
            for &slot in &r.slots {
                owned[slot as usize] = true;
            }
        }
        for slots in self.optimized_slots.values() {
            for &slot in slots {
                owned[slot as usize] = true;
            }
        }
        for &slot in self.named_slots.values() {
            owned[slot as usize] = false;
            owned[slot as usize + 1] = false;
        }
        roots.extend(
            self.roots()
                .zip(owned)
                .filter(|(_, private)| !private)
                .map(|(slot, _)| slot.load(Ordering::Relaxed)),
        );
        roots.extend(
            self.functions
                .values()
                .flat_map(|p| p.iter())
                .map(|v| v.load(Ordering::Relaxed)),
        );
        for (id, body) in bodies.iter().enumerate() {
            if body.len == 0 {
                continue;
            }
            let pin = self.code.callable(id).unwrap();
            if let Some(allocation) = self.code.pages.allocations.get(&id) {
                edges[id].extend_from_slice(&allocation.children);
            } else {
                roots.push(pin);
            }
            pins.insert(pin, id);
            if let Some(owner) = body.version.baseline {
                edges[id].push(owner);
                // The owner enters only the currently published version.
                // An older version is kept by its own suspended PCs.
                if bodies[owner].callable.entry.load(Ordering::Acquire)
                    == self.code.base.as_ptr().addr() + body.start
                {
                    edges[owner].push(id);
                }
            } else if records[id].is_none() {
                // Host-installed bodies may have external owners.
                roots.push(pin);
            }
        }
        for &pc in pcs {
            if let Some(off) = pc.checked_sub(self.code.base.as_ptr().addr())
                && let Some(id) = bodies.partition_point(|b| b.start <= off).checked_sub(1)
                && off - bodies[id].start <= bodies[id].len
            {
                roots.push(self.code.callable(id).unwrap());
            }
        }
        heap.trace_callables(roots, |pin, work| {
            let Some(&id) = pins.get(&pin) else { return };
            if std::mem::replace(&mut live[id], true) {
                return;
            }
            if let Some(slots) = records[id]
                .map(|r| &r.slots)
                .or_else(|| self.optimized_slots.get(&id))
            {
                work.extend(
                    slots
                        .iter()
                        .map(|&s| self.code.slot(s).unwrap().load(Ordering::Relaxed)),
                );
            }
            work.extend(
                edges[id]
                    .iter()
                    .map(|&other| self.code.callable(other).unwrap()),
            );
        });
        live
    }
}

// Only independent text mappings may be reopened. A page shared by
// several FASL bodies stays sealed. The counter range can be part of a
// shared RW page, so it is reused in place and never protected as text.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(in crate::code) struct Shape {
    pub text: usize,
    pub guards: usize,
    pub counters: usize,
}

pub(in crate::code) struct Allocation {
    pub shape: Shape,
    pub page: usize,
    pub data: usize,
    pub children: Vec<usize>,
}

#[derive(Default)]
pub(in crate::code) struct Pages {
    pub allocations: std::collections::BTreeMap<usize, Allocation>,
    pub vacant: std::collections::BTreeMap<Shape, Vec<usize>>,
}

impl Pages {
    pub(in crate::code) fn find(&self, shape: Shape) -> Option<(usize, usize, usize)> {
        let id = *self.vacant.get(&shape)?.last()?;
        let allocation = &self.allocations[&id];
        Some((id, allocation.page, allocation.data))
    }
}

impl Arena {
    pub(in crate::code) fn retire(&mut self, heap: &mut ConsSpace, live: &[bool]) -> bool {
        let mut dead = std::collections::HashSet::new();
        let code = &mut self.code;
        for (&id, alloc) in &code.pages.allocations {
            let body = &code.bodies[id];
            if live[id] || body.len == 0 {
                continue;
            }
            dead.insert(code.callable(id).unwrap());
            code.dump_symbols
                .retire(code.base.as_ptr().addr() + body.start);
            #[cfg(target_os = "linux")]
            code.jit.retire(id);
            // After the last reference and return address have gone,
            // revoke execution before making the address reusable.
            code.protect(alloc.page, alloc.shape.text, NONE)
                .expect("retire helper text");
            #[cfg(target_os = "linux")]
            unsafe {
                libc::madvise(
                    code.base.as_ptr().add(alloc.page).cast(),
                    alloc.shape.text,
                    libc::MADV_DONTNEED,
                );
            }
            code.pages.vacant.entry(alloc.shape).or_default().push(id);
            code.perf_labels.remove(&id);
            self.live_leaves.remove(&id);
            let body = &mut code.bodies[id];
            body.len = 0;
            body.name = None;
            body.counter = None;
            body.revocation = None;
            body.osr_baseline = None;
            body.specialized = false;
            body.version = Default::default();
            body.callable.entry.store(0, Ordering::Relaxed);
            body.callable.version = 0;
            let m = &mut body.metadata;
            m.inline_polls = Vec::new();
            m.osr_sources = Vec::new();
            m.osr_entries = Vec::new();
            m.checkpoints = Vec::new();
            m.returns = Vec::new();
            m.return_masks = Vec::new();
            m.poll_masks = Vec::new();
            m.polls = Vec::new();
            m.resumes = Vec::new();
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            { m.saved_resumes = None; }
        }
        if dead.is_empty() {
            return false;
        }
        heap.forget_callables(&dead);
        code.dependents.retain(|_, ids| {
            ids.retain(|&id| live[id]);
            !ids.is_empty()
        });
        code.profiles
            .retain(|site, _| live[site.definition as usize - 1]);
        // A sampled version is a hint, never a root. Clear stale call
        // identities before the same numeric body index can be assigned.
        for (&site, &offset) in &code.profiles {
            if matches!(site.kind, PROFILE_CALL | PROFILE_INVOKE) {
                // SAFETY: the sole mutator is stopped and all compiler
                // tickets have returned. No generated code reads the row.
                let row = unsafe { &mut *code.base.as_ptr().add(offset).cast::<profile::Counts>() };
                if row.keys.iter().any(|key| {
                    let def = (key >> 32) as u32;
                    def.checked_sub(HELPER_DEFINITION_BIT + 1)
                        .and_then(|i| live.get(i as usize))
                        == Some(&false)
                }) {
                    *row = site.initial();
                }
            }
        }
        self.live_inputs.retain(|_, (id, input)| {
            if input
                .path
                .get()
                .into_iter()
                .flatten()
                .any(|(child, _)| !live[child])
            {
                input.path.set([None; 2]);
            }
            live[*id]
        });
        let mut released = vec![false; self.used as usize];
        if let Some(records) = &mut self.recording {
            records.retain(|r| {
                if live[r.id] {
                    return true;
                }
                for &slot in &r.slots {
                    released[slot as usize] = true;
                }
                false
            });
        }
        self.optimized_slots.retain(|&id, slots| {
            if live[id] {
                return true;
            }
            for &slot in slots.iter() {
                released[slot as usize] = true;
            }
            false
        });
        for &slot in self.named_slots.values() {
            released[slot as usize] = false;
            released[slot as usize + 1] = false;
        }
        for (i, available) in released.into_iter().enumerate() {
            if available {
                code.slot(i as u32).unwrap().store(0, Ordering::Relaxed);
                self.free_slots.push(i as u32);
            }
        }
        true
    }
}
