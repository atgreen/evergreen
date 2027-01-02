// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Snapshot only at the idle boundary after the initial REPL compilation.
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::*;
use std::{collections::HashMap, fs::File};
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
use std::{io::Seek, os::fd::AsRawFd};
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
mod linked;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
mod relocations;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
pub(super) mod compiler;

/// Take the record of a helper body's Core, as `save` wrote it after the
/// body's slot extent: a kind, then for a kind other than zero the Core
/// and, for kind three, the two words of its dispatch.
fn core_span<'a>(input: &mut &'a [u8]) -> Result<&'a [u8], String> {
    let whole = *input;
    let kind = next(input)?;
    if kind > 3 {
        return Err("bad helper Core kind".into());
    }
    if kind != 0 {
        let size = next(input)?;
        let extra = if kind == 3 { 16 } else { 0 };
        let rest = size
            .checked_add(extra)
            .and_then(|n| input.get(n..))
            .ok_or("short helper Core")?;
        *input = rest;
    }
    if kind >= 2 {
        let rest = next(input)?
            .checked_mul(24)
            .and_then(|n| input.get(n..))
            .ok_or("short helper slots")?;
        *input = rest;
    }
    Ok(&whole[..whole.len() - input.len()])
}

fn saved_core(mut span: &[u8]) -> Result<Option<super::helpers::SavedLive>, String> {
    use super::helpers::SavedLive;
    let kind = next(&mut span)?;
    if kind == 0 {
        return Ok(None);
    }
    let size = next(&mut span)?;
    let (core, mut rest) = span.split_at_checked(size).ok_or("short helper Core")?;
    if kind == 1 {
        return Ok(Some(SavedLive::Leaf(core.to_vec())));
    }
    let dispatch = if kind == 3 {
        Some((next(&mut rest)? as u32, next(&mut rest)? as u32))
    } else {
        None
    };
    let slots = (0..next(&mut rest)?)
        .map(|_| Ok((next(&mut rest)? as u32, next(&mut rest)? as u32, next(&mut rest)? as u32)))
        .collect::<Result<Vec<_>, String>>()?;
    Ok(Some(SavedLive::Input { bytes: core.to_vec(), dispatch, slots }))
}

fn next(input: &mut &[u8]) -> Result<usize, String> {
    let (head, tail) =
        input.split_at_checked(8).ok_or("short helper header")?;
    *input = tail;
    Ok(usize::from_le_bytes(head.try_into().unwrap()))
}

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
fn unit_offset(file: &mut File) -> Result<usize, String> {
    Ok(file.stream_position().map_err(|e| e.to_string())? as usize
        + crate::heap::image::HEADER * 8)
}
impl Window {
    fn core_pins(&self) -> Vec<usize> {
        let mut values = vec![self.conses.nil()];
        values.extend((0..self.symbols.len()).map(|i| self.symbol(i).unwrap()));
        values.extend(self.strings.iter().map(PackedString::tagged));
        // Live T2 entries redirect an existing callable. The saved unit
        // links only the original bodies, so transient code must not
        // move the first helper ordinal in the snapshot.
        values.extend(self.bodies.iter().enumerate()
            .filter(|(_, body)| body.version.baseline.is_none())
            .map(|(i, _)| self.callable(i).unwrap()));
        values
    }

    /// Persist the entry ordinal, never a process-local callable address.
    pub fn image_entry(&self, callable: usize) -> Option<usize> {
        (0..self.bodies.len()).find(|&i| self.callable(i) == Ok(callable))
    }

    pub fn record_helpers(&mut self) {
        let helpers = self.helpers.as_mut().expect("compiler enabled");
        if helpers.recording.is_none() {
            helpers.recording = Some(Vec::new());
        }
    }

    pub fn stop_recording_helpers(&mut self) {
        self.helpers.as_mut().expect("compiler enabled").recording = None;
    }

    pub fn dump_window(&self, file: &mut File, unit: &[u8]) -> Result<(), String> {
        self.dump_window_inner(file, unit, false, None)
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub fn dump_embedded_application(&self, file: &mut File) -> Result<(), String> {
        self.dump_window_inner(file, &[], true, None)
    }

    /// Dump with no unit, as an embedded application where the target
    /// has that format and `embedded` asks for it, and add every part
    /// written to `report`.
    pub fn dump_reporting(
        &self,
        file: &mut File,
        embedded: bool,
        report: &mut crate::size::Report,
    ) -> Result<(), String> {
        self.dump_window_inner(file, &[], embedded, Some(report))
    }

    fn dump_window_inner(
        &self,
        file: &mut File,
        unit: &[u8],
        _embedded: bool,
        mut report: Option<&mut crate::size::Report>,
    ) -> Result<(), String> {
        if !self.inputs.empty() {
            return Err("cannot dump a window with open files".into());
        }
        let mut pins = self.core_pins();
        let mut payload = Vec::new();
        let word = |payload: &mut Vec<u8>, n: usize| payload.extend(n.to_le_bytes());
        // Function cells and named slots of names first defined at run
        // time, keyed by symbol, which the relocated roots carry.
        let mut cells = Vec::new();
        let mut named = Vec::new();
        if let Some(helpers) = self.helpers.as_ref() {
            let recorded = helpers.recording.as_deref().ok_or("helper recording disabled")?;
            // T2 bodies are left out: promotion only redirected the entry
            // of their T1 owner, which the restored owner starts with.
            let promoted = helpers.code.bodies.iter().filter(|b| {
                // On WebAssembly the owner can also be in the image's own code.
                b.version.baseline.is_some() || cfg!(target_family = "wasm") && b.specialized
            }).count();
            if recorded.len() + promoted != helpers.code.bodies.iter().filter(|b| b.len != 0).count() {
                return Err("incomplete helper recording".into());
            }
            // Bodies restored from an image are still in its helper section.
            let saved = match &helpers.saved_code {
                Some(code) if code.table.is_empty() => Vec::new(),
                Some(code) => {
                    // The mapped section includes its chunk count and two
                    // lengths per chunk. Both were checked when restoring.
                    let packed = &code.framed[8 + 16 * code.table.len()..];
                    inflate_chunks(packed, &code.table)
                        .map_err(|e| format!("saved helper section: {e}"))?
                }
                None => Vec::new(),
            };
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            let fixes = match &helpers.saved_code {
                Some(code) if code.table.is_empty() => linked::saved_fixes(&code.framed)?,
                _ => None,
            };
            if let Some(report) = report.as_deref_mut() {
                let names = recorded.iter().map(|r| helpers.code.bodies[r.id].name.clone());
                report.name_functions(names.collect());
            }
            word(&mut payload, recorded.len());
            for record in recorded {
                pins.push(helpers.code.callable(record.id).map_err(|_| "bad recorded helper")?);
                #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                let original;
                let bytes = match &record.bytes {
                    super::helpers::RecordedCode::Owned(bytes) => bytes.as_slice(),
                    super::helpers::RecordedCode::Saved(range) => {
                        match helpers.saved_code.as_ref() {
                            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                            Some(archive) if archive.table.is_empty() => {
                                let prefix = archive.framed.get(range.clone()).ok_or("bad linked range")?;
                                let text = helpers.code.text(record.id).ok_or("missing linked text")?;
                                let restored;
                                let prefix = if let Some(rows) = &fixes {
                                    restored = rows.restore(prefix, text.len())
                                        .map_err(|_| "bad saved helper relocations")?;
                                    &restored[..]
                                } else {
                                    prefix
                                };
                                original = linked::original(prefix, text)?;
                                &original
                            }
                            _ => saved.get(range.clone()).ok_or("bad saved helper range")?,
                        }
                    }
                };
                word(&mut payload, bytes.len());
                payload.extend(bytes);
                word(&mut payload, record.slots.len());
                for &slot in &record.slots {
                    word(&mut payload, slot as usize);
                }
                word(&mut payload, record.used as usize);
                // The Core the T2 compiler promotes or inlines this body
                // from. Without it the restored body stays in T1.
                match helpers.saved_live(record.id) {
                    None => word(&mut payload, 0),
                    Some(super::helpers::SavedLive::Leaf(core)) => {
                        word(&mut payload, 1);
                        word(&mut payload, core.len());
                        payload.extend(core);
                    }
                    Some(super::helpers::SavedLive::Input { bytes: core, dispatch, slots }) => {
                        word(&mut payload, if dispatch.is_some() { 3 } else { 2 });
                        word(&mut payload, core.len());
                        payload.extend(core);
                        if let Some((profile, state)) = dispatch {
                            word(&mut payload, profile as usize);
                            word(&mut payload, state as usize);
                        }
                        word(&mut payload, slots.len());
                        for (pool, index, slot) in slots {
                            word(&mut payload, pool as usize);
                            word(&mut payload, index as usize);
                            word(&mut payload, slot as usize);
                        }
                    }
                }
            }
            word(&mut payload, helpers.used as usize);
            for pair in helpers.functions.values() {
                cells.extend(pair.iter().map(|v| v.load(Ordering::Relaxed)));
            }
            for (&(key, writer), &slot) in &helpers.named_slots {
                let symbol = helpers
                    .functions
                    .get(&key)
                    .map(|pair| pair[2].load(Ordering::Relaxed))
                    .ok_or("named slot without a function cell")?;
                named.push((writer, slot, symbol));
            }
            word(&mut payload, cells.len() / 3);
            word(&mut payload, named.len());
            for &(writer, slot, _) in &named {
                word(&mut payload, usize::from(writer));
                word(&mut payload, slot as usize);
            }
        } else {
            word(&mut payload, 0)
        }
        let framed = match self.helpers.as_ref() {
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            Some(h) if h.recording.as_ref().is_some_and(|v| !v.is_empty()) => {
                linked::save(&payload, unit_offset(file)?, _embedded, report.as_deref_mut())?
            }
            // Preserve the compressed format on all other targets and
            // when there is no executable text to map.
            _ => {
                let chunks: Vec<&[u8]> = payload.chunks(HELPER_CHUNK).collect();
                let packed = parallel_map(&chunks, |chunk| super::deflate::deflate(chunk));
                let mut framed = Vec::new();
                word(&mut framed, chunks.len());
                for (packed, plain) in packed.iter().zip(&chunks) {
                    word(&mut framed, packed.len());
                    word(&mut framed, plain.len());
                }
                for packed in &packed {
                    framed.extend(packed);
                }
                if let Some(report) = report.as_deref_mut() {
                    report.section("code", "compiled code and records, compressed", framed.len(), None);
                }
                framed
            }
        };
        drop(payload);
        let mut payload = framed;
        payload.extend(unit);
        if let Some(report) = report.as_deref_mut() {
            report.section("code", "appended unit", unit.len(), None);
        }
        let mut roots: Vec<_> = self
            .globals
            .iter()
            .map(|v| v.load(Ordering::Relaxed))
            .collect();
        roots.extend(self.plists.iter().map(|v| v.load(Ordering::Relaxed)));
        roots.extend_from_slice(unsafe { &*self.literal_roots });
        let build = Self::build_fingerprint(self.compiler_id).ok_or("missing build id")?;
        if let Some(helpers) = self.helpers.as_ref() {
            roots.extend(helpers.roots().map(|v| v.load(Ordering::Relaxed)));
            // Each cell as symbol, function, SETF function; then the symbol
            // of each named slot.
            for cell in cells.chunks_exact(3) {
                roots.extend([cell[2], cell[0], cell[1]]);
            }
            roots.extend(named.iter().map(|&(_, _, symbol)| symbol));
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
        self.conses.dump_image(file, &build, &payload, &pins, &roots, _embedded, report)
    }

    /// # Safety
    /// Use a fresh, identically linked window and a trusted core produced
    /// by dump_window. Never overwrite or truncate a mapped file in place.
    /// No heap references from the previous window may survive the call.
    pub unsafe fn restore_window(&mut self, file: &mut File) -> Result<Vec<u8>, String> {
        unsafe { self.restore_window_inner(file, false) }
    }

    /// # Safety
    /// As for restore_window, and the file must be the running application's
    /// own immutable executable, verified by this runtime when saved.
    pub unsafe fn restore_embedded_application(&mut self, file: &mut File) -> Result<Vec<u8>, String> {
        unsafe { self.restore_window_inner(file, true) }
    }

    unsafe fn restore_window_inner(&mut self, file: &mut File, embedded_app: bool) -> Result<Vec<u8>, String> {
        let pins = self.core_pins();
        // Body pins are the contiguous suffix of core_pins. Appending
        // helpers keeps both tables in the same order.
        let versions: Vec<_> = self.bodies.iter()
            .filter(|body| body.version.baseline.is_none())
            .map(|body| body.callable.version as usize)
            .collect();
        let build = Self::build_fingerprint(self.compiler_id).ok_or("missing build id")?;
        let mut arena = self.helpers.as_mut();
        if arena.as_ref().is_some_and(|h| !h.code.bodies.is_empty()) {
            return Err("compiler already active".into());
        }
        let mut records = Vec::new();
        let mut extent = 0u32;
        let mut cell_count = 0usize;
        let mut named_meta: Vec<(bool, u32)> = Vec::new();
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let (fd, offset) = (file.as_raw_fd(), unit_offset(file)?);
        let mut saved_table = None;
        let (image, roots, unit) = unsafe {
            self.conses.restore(
                file,
                if embedded_app {
                    crate::heap::image::Source::Embedded(&build)
                } else {
                    crate::heap::image::Source::Checked(&build)
                },
                pins,
                egcl_closure_entry as *const () as usize,
                versions,
                |_archive, framed, pins, versions| {
                    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                    let base = framed.as_ptr() as usize;
                    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                    let mut counters = None;
                    let chunks = next(framed)?;
                    let owned;
                    let (table, mut payload, base, mapped): (_, _, _, Option<&[u8]>) = match chunks {
                        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                        linked::MAGIC | linked::PREPARED => {
                            let helpers = arena.as_mut().ok_or("missing helper arena")?;
                            let (text, records, data) = linked::prepare(
                                &mut helpers.code, framed, offset, chunks == linked::PREPARED)?;
                            counters = data;
                            (Vec::new(), records, base, Some(text))
                        }
                        _ => {
                            if chunks == 0 || chunks > framed.len() / 16 {
                                return Err("bad helper chunk count".into());
                            }
                            let table = (0..chunks)
                                .map(|_| Ok((next(framed)?, next(framed)?)))
                                .collect::<Result<Vec<_>, String>>()?;
                            let packed_len = table.iter().try_fold(0usize, |n, c| n.checked_add(c.0));
                            let (packed, rest) = packed_len
                                .and_then(|n| framed.split_at_checked(n))
                                .ok_or("short helper section")?;
                            *framed = rest;
                            owned = inflate_chunks(packed, &table)
                                .map_err(|e| format!("helper section: {e}"))?;
                            (table, owned.as_slice(), owned.as_ptr() as usize, None)
                        }
                    };
                    let payload = &mut payload;
                    let bound = payload.len();
                    let count = next(payload)?;
                    if mapped.is_none() && let Some(helpers) = arena.as_mut() {
                        // Bodies' text is at most the section, plus the
                        // padding that packs each to 16 bytes.
                        helpers.code
                            .begin_protection_batch(bound.saturating_add(count.saturating_mul(16)))
                            .map_err(|_| "helper code space")?;
                    }
                    if count == 0 && arena.is_none() {
                        return Ok(());
                    }
                    let helpers = arena.as_mut().ok_or("unexpected helper")?;
                    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                    let ready = embedded_app && chunks == linked::PREPARED;
                    #[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
                    let ready = false;
                    let mut publish = |bytes: &[u8], obj: crate::object::Verified<'_>, slots: Vec<u32>, used, core: &[u8]| -> Result<(), String> {
                        // A prelinked helper has no static displacements left
                        // to replay. The shared installer allocates the counters
                        // and publishes the callable in the usual way.
                        let pin = if ready {
                            let id = helpers.code.install_body(obj, None, &[], LinkMode::PreparedHelper, 0)
                                .map_err(|e| format!("invalid helper code: {e:?}"))?;
                            helpers.code.callable(id).map_err(|_| "invalid callable")?
                        } else {
                            helpers.replay = Some(slots.clone());
                            helpers.replay_live = saved_core(core)?;
                            helpers.link_verified(obj, None)
                                .map_err(|e| format!("invalid helper code: {e:?}"))?
                        };
                        helpers.used = used;
                        let id = helpers.code.bodies.len() - 1;
                        pins.push(pin);
                        versions.push(helpers.code.bodies[id].callable.version as usize);
                        let at = bytes.as_ptr() as usize - base;
                        records.push(super::helpers::Recorded {
                            id,
                            bytes: super::helpers::RecordedCode::Saved(at..at + bytes.len()),
                            slots,
                            used,
                        });
                        Ok(())
                    };
                    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                    if let Some(text) = mapped {
                        let workers = if ready { 1 } else {
                            std::thread::available_parallelism()
                                .map_or(1, |n| n.get().saturating_sub(1).min(2))
                        };
                        let archive = ready.then(|| crate::object::saved::Archive::Helpers(_archive.clone()));
                        linked::visit(count, text, payload, workers,
                            chunks == linked::PREPARED, archive.as_ref(), &mut publish)?;
                    }
                    if mapped.is_none() {
                        for _ in 0..count {
                            let size = next(payload)?;
                            let (bytes, rest) = payload.split_at_checked(size).ok_or("short helper body")?;
                            *payload = rest;
                            let slots = (0..next(payload)?)
                                .map(|_| next(payload).map(|s| s as u32))
                                .collect::<Result<Vec<_>, _>>()?;
                            let used = next(payload)? as u32;
                            let core = core_span(payload)?;
                            let obj = crate::object::verify(bytes).map_err(|_| "invalid helper code")?;
                            publish(bytes, obj, slots, used, core)?;
                        }
                    }
                    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                    if let Some(text) = mapped {
                        linked::publish(&helpers.code, text, fd, offset, counters, ready)?;
                    }
                    if let Some(helpers) = arena.as_mut() {
                        helpers.code.end_protection_batch().map_err(|_| "helper code protection")?;
                        #[cfg(target_os = "linux")]
                        helpers.code.register_code();
                    }
                    if arena.is_some() {
                        saved_table = Some(table);
                        extent = next(payload)? as u32;
                        cell_count = next(payload)?;
                        for _ in 0..next(payload)? {
                            let writer = next(payload)? != 0;
                            named_meta.push((writer, next(payload)? as u32));
                        }
                    }
                    Ok(())
                },
            )?
        };
        let heap = image.heap();
        if let Some(helpers) = arena.as_mut() {
            helpers.used = helpers.used.max(extent);
            while helpers.used as usize + 1 >= helpers.code.slots {
                helpers.grow_pool().map_err(|_| "helper pool")?;
            }
            helpers.recording = Some(records);
        }
        let saved_links = 3 * cell_count + named_meta.len();
        let fixed = self.globals.len()
            + self.plists.len()
            + self.literal_roots.len()
            + arena.as_ref().map_or(0, |h| h.roots().count())
            + saved_links;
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
        let (pool, links) = pool.split_at(pool.len() - saved_links);
        let (cell_roots, named_symbols) = links.split_at(3 * cell_count);
        if let Some(helpers) = arena.as_mut() {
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
                if entry[2] != heap.nil() {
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
        let framed = image.install(&mut self.conses);
        // Rebuild the function cells of names defined at run time. A pinned
        // symbol links through its table entry, a heap symbol through the
        // word in its header, which the image still holds as an old address.
        if let Some(helpers) = self.helpers.as_mut() {
            helpers.saved_code = saved_table.map(|table| super::helpers::SavedCode { framed, table });
            let mut keys = HashMap::new();
            for cell in cell_roots.chunks_exact(3) {
                let (symbol, function, writer) = (cell[0], cell[1], cell[2]);
                let pair = Box::new([
                    AtomicUsize::new(function),
                    AtomicUsize::new(writer),
                    AtomicUsize::new(symbol),
                ]);
                let first = pair.as_ptr().expose_provenance();
                let key = if let Some(index) = super::control::pinned_index(&self.symbols, symbol) {
                    let _ = self.symbols[index].linkage.compare_exchange(
                        0,
                        first,
                        Ordering::Release,
                        Ordering::Relaxed,
                    );
                    symbol
                } else {
                    let link = self
                        .conses
                        .objects
                        .symbol_link(symbol)
                        .ok_or("saved function cell without a symbol")?;
                    *link = first;
                    first
                };
                keys.insert(symbol, key);
                helpers.functions.insert(key, pair);
            }
            for (&(writer, slot), &symbol) in named_meta.iter().zip(named_symbols) {
                let key = *keys.get(&symbol).ok_or("named slot without a function cell")?;
                helpers.named_slots.insert((key, writer), slot);
            }
        }
        for (slot, &v) in self.globals.iter_mut().zip(globals) {
            *slot.get_mut() = v;
        }
        for (slot, &v) in self.plists.iter_mut().zip(plists) {
            *slot.get_mut() = v;
        }
        unsafe { &mut *self.literal_roots }.copy_from_slice(literals);
        Ok(unit)
    }
}

/// Saved helper code is deflated in chunks of this size.
const HELPER_CHUNK: usize = 4 << 20;

/// F over each item on up to one thread per core, in order.
fn parallel_map<T: Sync, R: Send>(items: &[T], f: impl Fn(&T) -> R + Sync) -> Vec<R> {
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get()).min(items.len()).max(1);
    if threads == 1 {
        return items.iter().map(f).collect();
    }
    let per = items.len().div_ceil(threads).max(1);
    std::thread::scope(|scope| {
        let f = &f;
        let workers: Vec<_> = items
            .chunks(per)
            .map(|group| scope.spawn(move || group.iter().map(f).collect::<Vec<_>>()))
            .collect();
        workers.into_iter().flat_map(|w| w.join().expect("helper chunk worker")).collect()
    })
}

/// Inflate chunks of PACKED, each (packed length, plain length) in TABLE,
/// into one buffer, in parallel.
fn inflate_chunks(packed: &[u8], table: &[(usize, usize)]) -> Result<Vec<u8>, String> {
    let total = table.iter().try_fold(0usize, |n, c| n.checked_add(c.1)).ok_or("helper size")?;
    let mut plain = vec![0u8; total];
    let mut jobs = Vec::with_capacity(table.len());
    let (mut input, mut output) = (packed, plain.as_mut_slice());
    for &(packed_len, plain_len) in table {
        let (i, rest) = input.split_at_checked(packed_len).ok_or("short helper chunk")?;
        let (o, out_rest) = output.split_at_mut(plain_len);
        jobs.push(std::sync::Mutex::new((i, o)));
        input = rest;
        output = out_rest;
    }
    if !input.is_empty() {
        return Err("trailing helper chunk data".into());
    }
    for result in parallel_map(&jobs, |job| {
        let mut job = job.lock().unwrap();
        let (input, output) = &mut *job;
        let used = super::inflate::inflate_raw_into(input, output)?;
        if used != input.len() { Err("helper chunk length mismatch".to_string()) } else { Ok(()) }
    }) {
        result?;
    }
    drop(jobs);
    Ok(plain)
}
