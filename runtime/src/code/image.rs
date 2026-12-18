// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Snapshot only at the idle boundary after the initial REPL compilation.
use super::*;
use std::{collections::HashMap, fs::File};
impl Window {
    fn core_pins(&self) -> Vec<usize> {
        let mut values = vec![self.conses.nil()];
        values.extend((0..self.symbols.len()).map(|i| self.symbol(i).unwrap()));
        values.extend(self.strings.iter().map(PackedString::tagged));
        values.extend((0..self.bodies.len()).map(|i| self.callable(i).unwrap()));
        values
    }

    /// Persist the entry ordinal, never a process-local callable address.
    pub fn image_entry(&self, callable: usize) -> Option<usize> {
        (0..self.bodies.len()).find(|&i| self.callable(i) == Ok(callable))
    }

    pub fn record_helpers(&mut self) {
        self.helpers.as_mut().expect("compiler enabled").recording = Some(Vec::new());
    }

    pub fn stop_recording_helpers(&mut self) {
        self.helpers.as_mut().expect("compiler enabled").recording = None;
    }

    pub fn dump_window(&self, file: &mut File, unit: &[u8]) -> Result<(), String> {
        if !self.inputs.empty() {
            return Err("cannot dump a window with open files".into());
        }
        let mut pins = self.core_pins();
        let mut payload = Vec::new();
        if let Some(helpers) = self.helpers.as_ref() {
            if !helpers.functions.is_empty() {
                return Err("cannot dump dynamic function linkage".into());
            }
            let recorded = helpers.recording.as_deref().unwrap_or_default();
            if recorded.len() != helpers.code.bodies.len() {
                return Err("incomplete helper recording".into());
            }
            payload.extend(recorded.len().to_le_bytes());
            for (i, bytes) in recorded.iter().enumerate() {
                pins.push(helpers.code.callable(i).unwrap());
                payload.extend(bytes.len().to_le_bytes());
                payload.extend(bytes);
            }
        } else {
            payload.extend(0usize.to_le_bytes())
        }
        payload.extend(unit);
        let mut roots: Vec<_> = self
            .globals
            .iter()
            .map(|v| v.load(Ordering::Relaxed))
            .collect();
        roots.extend_from_slice(&self.plists);
        roots.extend_from_slice(unsafe { &*self.literal_roots });
        let build = Self::build_fingerprint(self.compiler_id).ok_or("missing build id")?;
        if let Some(helpers) = self.helpers.as_ref() {
            roots.extend(helpers.roots().map(|v| v.load(Ordering::Relaxed)));
        }
        // The linker publishes the first definition at epoch one. Append
        // only later publications as tagged slot, current body, displaced
        // body. The heap encoder relocates both pinned bodies and closures.
        for (i, epoch) in self.epochs.iter().enumerate() {
            if epoch.get() <= 1 {
                continue;
            }
            let current = self
                .slot(i as u32)
                .map_err(|_| "bad linkage slot")?
                .load(Ordering::Acquire);
            let original = self
                .closure_bindings
                .get(&(i as u32))
                .filter(|r| r.epoch == epoch.get())
                .map_or(self.conses.nil(), |r| r.original);
            roots.extend([i << 1, current, original]);
        }
        self.conses.dump(file, &build, &payload, &pins, &roots)
    }

    /// # Safety
    /// Use a fresh, identically linked window and a trusted core produced
    /// by dump_window. Never overwrite or truncate a mapped file in place.
    /// No heap references from the previous window may survive the call.
    pub unsafe fn restore_window(&mut self, file: &mut File) -> Result<Vec<u8>, String> {
        let pins = self.core_pins();
        let versions: HashMap<_, _> = self
            .bodies
            .iter()
            .enumerate()
            .map(|(i, b)| (self.callable(i).unwrap(), b.callable.version as usize))
            .collect();
        let build = Self::build_fingerprint(self.compiler_id).ok_or("missing build id")?;
        let mut arena = self.helpers.as_mut();
        if arena.as_ref().is_some_and(|h| !h.code.bodies.is_empty()) {
            return Err("compiler already active".into());
        }
        let (image, roots, unit) = unsafe {
            self.conses.restore(
                file,
                &build,
                pins,
                egcl_closure_entry as *const () as usize,
                versions,
                |payload, pins, versions| {
                    fn next(input: &mut &[u8]) -> Result<usize, String> {
                        let (head, tail) =
                            input.split_at_checked(8).ok_or("short helper header")?;
                        *input = tail;
                        Ok(usize::from_le_bytes(head.try_into().unwrap()))
                    }
                    for i in 0..next(payload)? {
                        let helpers = arena.as_mut().ok_or("unexpected helper")?;
                        let size = next(payload)?;
                        let (bytes, rest) =
                            payload.split_at_checked(size).ok_or("short helper body")?;
                        *payload = rest;
                        let pin = helpers
                            .link(bytes, None)
                            .map_err(|_| "invalid helper code")?;
                        pins.push(pin);
                        versions.insert(pin, helpers.code.bodies[i].callable.version as usize);
                    }
                    Ok(())
                },
            )?
        };
        let heap = image.heap();
        let fixed = self.globals.len()
            + self.plists.len()
            + self.literal_roots.len()
            + arena.as_ref().map_or(0, |h| h.roots().count());
        let (roots, changes) = roots
            .split_at_checked(fixed)
            .ok_or("core root count mismatch")?;
        if !changes.len().is_multiple_of(3) {
            return Err("incomplete saved binding".into());
        }
        let mut previous = None;
        for entry in changes.chunks_exact(3) {
            let slot = entry[0] >> 1;
            if entry[0] & 1 != 0 || slot >= self.slots || previous.is_some_and(|p| slot <= p) {
                return Err("invalid saved linkage slot".into());
            }
            previous = Some(slot);
            let removed = entry[2] != heap.nil();
            let candidate = if removed { entry[2] } else { entry[1] };
            let helpers = arena.iter().flat_map(|a| a.code.bodies.iter());
            if (heap.objects.layout(candidate) != Some(CALLABLE_LAYOUT)
                && !self.bodies.iter().chain(helpers).any(|b| {
                    (std::ptr::from_ref(&*b.callable).addr() | CALLABLE_TAG as usize) == candidate
                }))
                || (removed && heap.objects.layout(entry[1]) != Some(CALLABLE_LAYOUT))
            {
                return Err("invalid saved function".into());
            }
        }
        let (globals, rest) = roots.split_at(self.globals.len());
        let (plists, literals) = rest.split_at(self.plists.len());
        let (literals, pool) = literals.split_at(self.literal_roots.len());
        if let Some(helpers) = arena {
            for (slot, &v) in helpers.roots().zip(pool) {
                slot.store(v, Ordering::Relaxed)
            }
        }
        for entry in changes.chunks_exact(3) {
            let slot = (entry[0] >> 1) as u32;
            let epoch = &self.epochs[slot as usize];
            publish(
                self.slot(slot).map_err(|_| "bad linkage slot")?,
                epoch,
                entry[1],
                &self.bodies,
                self.dependents.get(&slot),
            );
            if heap.objects.layout(entry[1]) == Some(CALLABLE_LAYOUT) {
                if entry[2] != self.conses.nil() {
                    super::DISPLACED.fetch_add(1, Ordering::SeqCst);
                }
                self.closure_bindings.insert(
                    slot,
                    ClosureBinding {
                        original: entry[2],
                        epoch: epoch.get(),
                    },
                );
            }
        }
        self.team = team::Team::default();
        image.install(&mut self.conses);
        for (slot, &v) in self.globals.iter_mut().zip(globals) {
            *slot.get_mut() = v;
        }
        self.plists.copy_from_slice(plists);
        unsafe { &mut *self.literal_roots }.copy_from_slice(literals);
        Ok(unit)
    }
}
