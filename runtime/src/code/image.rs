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

    pub fn dump_window(&self, file: &mut File, unit: &[u8]) -> Result<(), String> {
        if !self.inputs.empty() {
            return Err("cannot dump a window with open files".into());
        }
        let mut pins = self.core_pins();
        let mut payload = Vec::new();
        if let Some(helpers) = self.helpers.as_ref() {
            let recorded = helpers.recording.as_ref().ok_or("missing helper code")?;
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
        let (heap, roots, unit) = unsafe {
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
        if roots.len()
            != self.globals.len()
                + self.plists.len()
                + self.literal_roots.len()
                + arena.as_ref().map_or(0, |h| h.roots().count())
        {
            return Err("core root count mismatch".into());
        }
        let (globals, rest) = roots.split_at(self.globals.len());
        let (plists, literals) = rest.split_at(self.plists.len());
        let (literals, pool) = literals.split_at(self.literal_roots.len());
        if let Some(helpers) = arena {
            for (slot, &v) in helpers.roots().zip(pool) {
                slot.store(v, Ordering::Relaxed)
            }
        }
        self.conses = heap;
        for (slot, &v) in self.globals.iter_mut().zip(globals) {
            *slot.get_mut() = v;
        }
        self.plists.copy_from_slice(plists);
        unsafe { &mut *self.literal_roots }.copy_from_slice(literals);
        Ok(unit)
    }
}
