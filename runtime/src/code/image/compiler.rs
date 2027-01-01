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
            let Ok(copy) = saved::decode(prefix, code, &facts, None) else {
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
            for n in [8 + prefix.len() + facts.len(), prefix.len(), code.len()] {
                out.extend_from_slice(
                    &u32::try_from(n)
                        .map_err(|_| "large compiler record")?
                        .to_le_bytes(),
                );
            }
            out.extend_from_slice(prefix);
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
        Ok(Some(out))
    }
}

/// The record stream retains the ordinary unit header, names and flags.
/// Each length-prefixed object contains prefix size, text size, verifier
/// prefix and saved facts. The window offset follows the final record.
/// Instructions are contiguous on separate file pages, with no second copy.
pub struct PackedCompiler<'a> {
    archive: Option<saved::Archive>,
    unit: &'a [u8],
    blobs: &'a [&'a [u8]],
    start: usize,
    first: usize,
    text: &'a [u8],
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
        let text = unit.get(offset - start..).ok_or("short compiler text")?;
        Ok(Self {
            archive: executable.cloned().map(saved::Archive::Compiler),
            unit,
            blobs,
            start,
            first,
            text,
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
            let bytes =
                saved::original_compiler(prefix, body).map_err(|_| "invalid compiler fields")?;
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
            let w = Window::link_compiler(objects, symbols, strings, roots, graph).map_err(err)?;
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
            graph,
            0,
            InitialHeap::RestoringCompiler,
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
            let obj = saved::decode(prefix, body, facts, self.archive.as_ref()).map_err(err)?;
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
