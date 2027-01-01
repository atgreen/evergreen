// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Packed, position-independent compiler text for standalone applications.
use super::*;
use crate::object::saved;

impl Window {
    /// Save one dense run of uninstrumented compiler functions. Keep the
    /// normal unit for layouts with counters or gaps between bodies.
    pub fn pack_compiler(
        &self,
        unit: &[u8],
        blobs: &[&[u8]],
        offset: usize,
    ) -> Result<Option<Vec<u8>>, String> {
        let mut out = Vec::new();
        let mut text = Vec::new();
        let mut fixes = relocations::Writer::default();
        let mut prev = 0;
        let first = self.bodies.first().ok_or("empty compiler")?.start;
        for (i, &blob) in blobs.iter().enumerate() {
            let obj = crate::object::verify(blob).map_err(|_| "invalid compiler object")?;
            let body = self.bodies.get(i).ok_or("missing body")?;
            if body.start != first + text.len()
                || obj.metadata.definition as usize != i + 1
                || obj
                    .patches
                    .iter()
                    .any(|(_, d)| matches!(d, Destination::Profile { .. }))
                || !obj.metadata.osr_entries.is_empty()
            {
                return Ok(None);
            }
            let prefix = &blob[..blob.len() - obj.text.len()];
            let code = self.text(i).ok_or("missing compiler text")?;
            let facts = saved::encode(&obj);
            let short = fixes.extract(prefix, code.len())?;
            let Ok(copy) = saved::decode(&short, code, &facts, &fixes.tables.bytes, None) else {
                return Ok(None);
            };
            if obj.metadata != copy.metadata
                || !copy.patches.is_empty()
                || saved::original_compiler(prefix, code).map_err(|_| "invalid compiler fields")?
                    != blob
            {
                return Err("inconsistent compiler metadata".into());
            }
            let at = blob
                .as_ptr()
                .addr()
                .checked_sub(unit.as_ptr().addr())
                .ok_or("invalid compiler offset")?;
            out.extend_from_slice(
                unit.get(prev..at.checked_sub(4).ok_or("short compiler")?)
                    .ok_or("bad compiler order")?,
            );
            prev = at + blob.len();
            for n in [8 + short.len() + facts.len(), short.len(), code.len()] {
                out.extend_from_slice(
                    &u32::try_from(n)
                        .map_err(|_| "large compiler record")?
                        .to_le_bytes(),
                );
            }
            out.extend_from_slice(&short);
            out.extend_from_slice(&facts);
            text.extend_from_slice(code);
            text.resize(text.len().next_multiple_of(16), 0);
        }
        if prev != unit.len() {
            return Err("trailing compiler bytes".into());
        }
        out.extend_from_slice(&first.to_le_bytes());
        let aligned = offset
            .checked_add(out.len())
            .and_then(|n| n.checked_next_multiple_of(PAGE))
            .ok_or("compiler offset overflow")?;
        out.resize(aligned - offset, 0);
        text.resize(text.len().next_multiple_of(PAGE), 0);
        out.extend_from_slice(&text);
        fixes.append(&mut out)?;
        Ok(Some(out))
    }
}

/// The record stream retains the ordinary unit header, names and flags.
/// Each length-prefixed object contains prefix size, text size, verifier
/// prefix and saved facts. The window offset follows the final record.
/// Instructions are contiguous on separate pages followed by the relocation archive.
pub struct PackedCompiler<'a> {
    archive: Option<saved::Archive>,
    unit: &'a [u8],
    blobs: &'a [&'a [u8]],
    start: usize,
    first: usize,
    text: &'a [u8],
    fixes: relocations::Packed<'a>,
    offset: usize,
}

pub struct Original {
    pub unit: Vec<u8>,
    ranges: Vec<std::ops::Range<usize>>,
}

impl Original {
    pub fn blobs(&self) -> Vec<&[u8]> {
        self.ranges.iter().map(|r| &self.unit[r.clone()]).collect()
    }
}

// Only the original nursery size and root count matter during restore.
// Count directly from the unaligned little-endian unit, keeping the shape
// and bit padding checks without allocating a separate graph.
fn literal_counts(mut data: &[u8]) -> Result<InitialHeap, LoadError> {
    let (mut nodes, mut pairs) = (0, 0);
    while !data.is_empty() {
        let (head, rest) = data.split_first_chunk().ok_or(LoadError::Format)?;
        let descriptor = u64::from_le_bytes(*head);
        let size = literal_size(descriptor)? * 8;
        let (body, tail) = rest.split_at_checked(size).ok_or(LoadError::Format)?;
        let bits = descriptor % 64;
        if descriptor >> 32 == 1 && bits != 0
            && u64::from_le_bytes(*body.last_chunk().unwrap()) >> bits != 0
        {
            return Err(LoadError::Format);
        }
        pairs += usize::from(descriptor == 0);
        nodes += 1;
        data = tail;
    }
    Ok(InitialHeap::RestoringCompiler { nodes, pairs })
}

impl<'a> PackedCompiler<'a> {
    pub fn read(
        unit: &'a [u8],
        blobs: &'a [&'a [u8]],
        start: usize,
        tail: usize,
        executable: Option<&Executable>,
    ) -> Result<Self, String> {
        let end = unit
            .len()
            .checked_sub(tail)
            .ok_or("invalid compiler records")?;
        let (extent, _) = unit[end..]
            .split_first_chunk()
            .ok_or("short compiler extent")?;
        let first = usize::from_le_bytes(*extent);
        let offset = start
            .checked_add(end + 8)
            .and_then(|n| n.checked_next_multiple_of(PAGE))
            .ok_or("compiler offset overflow")?;
        let mut text = unit.get(offset - start..).ok_or("short compiler text")?;
        let fixes = relocations::split(&mut text)?;
        Ok(Self {
            archive: executable.cloned().map(saved::Archive::Compiler),
            unit,
            blobs,
            start,
            first,
            text,
            fixes,
            offset,
        })
    }

    /// Recover an ordinary unit for a second save or for full diagnostics.
    pub fn original(&self) -> Result<Original, String> {
        let Self {
            unit, blobs, text, ..
        } = *self;
        let mut out = Vec::new();
        let mut ranges = Vec::new();
        let fixes = relocations::Rows::read(self.fixes, text.len())?;
        let mut prev = 0;
        let mut code = text;
        for &blob in blobs {
            let at = blob
                .as_ptr()
                .addr()
                .checked_sub(unit.as_ptr().addr())
                .ok_or("invalid compiler offset")?;
            out.extend_from_slice(
                unit.get(prev..at.checked_sub(4).ok_or("short compiler")?)
                    .ok_or("bad compiler order")?,
            );
            prev = at + blob.len();
            let (prefix, body, _) = record(blob, &mut code).map_err(|_| "bad compiler record")?;
            let prefix = fixes.restore(prefix, body.len()).map_err(|_| "bad compiler relocations")?;
            let bytes =
                saved::original_compiler(&prefix, body).map_err(|_| "invalid compiler fields")?;
            out.extend_from_slice(
                &u32::try_from(bytes.len())
                    .map_err(|_| "large compiler body")?
                    .to_le_bytes(),
            );
            let start = out.len();
            out.extend_from_slice(&bytes);
            ranges.push(start..out.len());
        }
        if code.len() >= PAGE {
            return Err("long compiler text".into());
        }
        Ok(Original { unit: out, ranges })
    }

    /// # Safety
    /// The unit must come from the immutable running executable, at
    /// exactly the specified file offset, verified by its own writer.
    /// Restore its saved roots before invoking any code in this window.
    pub unsafe fn link(
        &self,
        file: &File,
        strict: bool,
        symbols: usize,
        strings: &[&str],
        roots: usize,
        graph: &[u64],
    ) -> Result<Window, String> {
        // SAFETY: x86-64 uses little-endian words. All bytes are initialized
        // and the borrowed view is consumed during this call.
        unsafe {
            self.link_bytes(file, strict, symbols, strings, roots,
                std::slice::from_raw_parts(graph.as_ptr().cast(), size_of_val(graph)))
        }
    }

    /// # Safety
    /// Same requirements as link. The graph contains little-endian words.
    pub unsafe fn link_bytes(
        &self,
        file: &File,
        strict: bool,
        symbols: usize,
        strings: &[&str],
        roots: usize,
        graph: &[u8],
    ) -> Result<Window, String> {
        let Self {
            unit,
            blobs,
            start,
            first,
            text,
            offset,
            ..
        } = *self;
        let err = |e| format!("invalid compiler image: {e:?}");
        if strict {
            let original = self.original()?;
            let raw = original.blobs();
            let objects = raw
                .iter()
                .map(|b| crate::object::verify(b))
                .collect::<Result<Vec<_>, _>>()
                .map_err(err)?;
            if !graph.len().is_multiple_of(8) {
                return Err("unaligned literal graph".into());
            }
            let words = graph.chunks_exact(8)
                .map(|word| u64::from_le_bytes(word.try_into().unwrap())).collect::<Vec<_>>();
            let w = Window::link_compiler(objects, symbols, strings, roots, &words).map_err(err)?;
            if w.pack_compiler(&original.unit, &raw, start)?.as_deref() != Some(unit) {
                return Err("inconsistent compiler image".into());
            }
            return Ok(w);
        }
        let mut w = Window::with_literals(
            blobs.len(),
            symbols,
            strings,
            roots,
            &[],
            0,
            literal_counts(graph).map_err(err)?,
        )
        .map_err(err)?;
        let len = text.len();
        let table = w.next;
        let guards = (blobs.len() * size_of::<usize>()).next_multiple_of(PAGE);
        if (first != table && first != table + guards)
            || len == 0
            || !len.is_multiple_of(PAGE)
            || first > WINDOW
            || len > WINDOW - first
            || !offset.is_multiple_of(PAGE)
        {
            return Err("invalid compiler extent".into());
        }
        w.next = first;
        let end = first + len;
        let mode = LinkMode::Packed {
            end,
            originals: None,
            mapped: true,
        };
        let mut code = text;
        for (slot, &blob) in blobs.iter().enumerate() {
            if w.next != end - code.len() {
                return Err("compiler body offset".into());
            }
            let (prefix, body, facts) = record(blob, &mut code).map_err(err)?;
            let obj = saved::decode(prefix, body, facts, self.fixes.tables, self.archive.as_ref()).map_err(err)?;
            if obj.metadata.definition as usize != slot + 1 || !obj.patches.is_empty() {
                return Err("invalid compiler layout".into());
            }
            let id = w.install_body(obj, None, &[], mode, 0).map_err(err)?;
            w.bind(slot as u32, id).map_err(err)?;
        }
        if w.next.next_multiple_of(PAGE) != end {
            return Err("compiler extent mismatch".into());
        }
        if first != table {
            w.protect(table, guards, RW).map_err(err)?;
            w.seal_originals(table, blobs.len()).map_err(err)?;
        }
        linked::place(&w, first, text, file.as_raw_fd(), offset)?;
        w.protect(first, len, RX).map_err(err)?;
        w.next = end;
        Ok(w)
    }
}

type Record<'a> = (&'a [u8], &'a [u8], &'a [u8]);

fn record<'a>(blob: &'a [u8], code: &mut &'a [u8]) -> Result<Record<'a>, LoadError> {
    let (header, rest) = blob.split_at_checked(8).ok_or(LoadError::Bounds)?;
    let n = u32::from_le_bytes(header[..4].try_into().unwrap()) as usize;
    let len = u32::from_le_bytes(header[4..].try_into().unwrap()) as usize;
    let (prefix, facts) = rest.split_at_checked(n).ok_or(LoadError::Bounds)?;
    let (body, tail) = code
        .split_at_checked(len.next_multiple_of(16))
        .ok_or(LoadError::Bounds)?;
    *code = tail;
    Ok((prefix, &body[..len], facts))
}

#[test]
fn count_saved_literals_without_rebuilding_the_graph() {
    let bytes = |words: &[u64]| words.iter().flat_map(|n| n.to_le_bytes()).collect::<Vec<_>>();
    let bits = 1u64 << 32;
    let valid = bytes(&[0, 1, 2, 1, 3, 10, 20, bits, bits + 65, u64::MAX, 1]);
    assert!(matches!(literal_counts(&valid),
        Ok(InitialHeap::RestoringCompiler { nodes: 5, pairs: 1 })));
    assert!(literal_counts(&valid[..valid.len() - 1]).is_err());
    for invalid in [&[0, 1][..], &[3, 1], &[bits + 1, 2], &[bits * 2], &[u32::MAX as u64]] {
        assert!(literal_counts(&bytes(invalid)).is_err());
    }
}
