// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Extra facts derived by the x64 verifier, saved with prelinked T1 helpers.
//! The prefix already contains the frame, map PCs and operations. Keep
//! only the information that would otherwise require reading instructions.
use super::*;
mod states;
pub(crate) use states::Tables;

fn put(out: &mut Vec<u8>, n: u32) {
    out.extend_from_slice(&n.to_le_bytes());
}

pub(crate) fn encode(obj: &Verified<'_>) -> Vec<u8> {
    let m = &obj.metadata;
    let mut out = Vec::new();
    put(&mut out, *m.arity.start());
    put(&mut out, *m.arity.end());
    put(&mut out, m.checkpoints.len() as u32);
    for c in &m.checkpoints {
        put(&mut out, c.operation);
        put(
            &mut out,
            match c.phase {
                Phase::Before => 0,
                Phase::AfterCall => 1,
                Phase::AfterPoll => 2,
            },
        );
        put(&mut out, c.return_pc);
        put(&mut out, c.landing);
    }
    put(&mut out, m.osr_sources.len() as u32);
    for s in &m.osr_sources {
        put(&mut out, s.operation);
        put(&mut out, s.pc);
        put(&mut out, s.depth);
    }
    let start = out.len();
    put(&mut out, 0);
    for r in m.resume_points().filter(|r| r.phase == Phase::AfterCall) {
        out.push(
            u8::from(r.packet)
                | (u8::from(r.direct_bind) << 1)
                | (u8::from(r.direct_call.is_some()) << 2),
        );
        if let Some((pc, count)) = r.direct_call {
            put(&mut out, pc);
            put(&mut out, count);
        }
    }
    let n = (out.len() - start - 4) as u32;
    out[start..start + 4].copy_from_slice(&n.to_le_bytes());
    for &(pos, ref patch) in &obj.patches {
        if let Destination::Profile { kind, operation } = *patch {
            put(&mut out, pos);
            put(&mut out, kind);
            put(&mut out, operation);
        }
    }
    out
}

// The verifier prefix places its fixups between the three counts
// following the header and the first stack map.
fn fix_header(r: &mut Reader<'_>) -> Result<(bool, usize, usize, usize), LoadError> {
    Header::read(r, Target::X64)?;
    let fix = r.word()?;
    let calls = r.word()?;
    let states = r.word()? & 0x7fff_ffff;
    let masks = (calls >> 31) + ((calls >> 30) & 1);
    let maps = (calls & 0x3fff_ffff) as usize * (1 + masks as usize) * 4;
    Ok((
        fix >> 31 != 0,
        (fix & 0x7fff_ffff) as usize,
        maps,
        states as usize,
    ))
}

pub(crate) fn extract_fixes(
    prefix: &[u8],
    out: &mut Vec<u8>,
    tables: &mut Tables,
    mut emit: impl FnMut(u32, u32, u32),
) -> Result<(), LoadError> {
    let mut r = Reader(prefix);
    let (compact, count, maps, n) = fix_header(&mut r)?;
    out.extend_from_slice(&prefix[..prefix.len() - r.0.len()]);
    for _ in 0..count {
        let (pos, kind, value) = r.record(compact)?;
        emit(pos, kind, value);
    }
    let (sites, rest) = r.0.split_at_checked(maps).ok_or(LoadError::Bounds)?;
    out.extend_from_slice(sites);
    let (rows, tail) = rest
        .split_at_checked(n * if compact { 5 } else { 12 })
        .ok_or(LoadError::Bounds)?;
    tables.save(out, rows, compact)?;
    out.extend_from_slice(tail);
    Ok(())
}

fn write_record(
    out: &mut Vec<u8>,
    compact: bool,
    (pos, kind, value): (u32, u32, u32),
) -> Result<(), LoadError> {
    if compact {
        let short = |v| u16::try_from(v).map_err(|_| LoadError::Bounds);
        out.extend_from_slice(&short(pos)?.to_le_bytes());
        out.push(u8::try_from(kind).map_err(|_| LoadError::Bounds)?);
        out.extend_from_slice(&short(value)?.to_le_bytes());
    } else {
        put(out, pos);
        put(out, kind);
        put(out, value);
    }
    Ok(())
}

pub(crate) fn restore_fixes(
    prefix: &[u8],
    text_len: usize,
    tables: &[u8],
    mut row: impl FnMut(usize) -> Result<(u32, u32, u32), LoadError>,
) -> Result<Vec<u8>, LoadError> {
    let mut r = Reader(prefix);
    let (compact, count, maps, n) = fix_header(&mut r)?;
    if count > text_len / 4 {
        return Err(LoadError::Bounds);
    }
    let mut out = prefix[..prefix.len() - r.0.len()].to_vec();
    for i in 0..count {
        write_record(&mut out, compact, row(i)?)?;
    }
    let (sites, rest) = r.0.split_at_checked(maps).ok_or(LoadError::Bounds)?;
    r.0 = rest;
    let (rows, widths) = states::read(&mut r, tables, n)?;
    out.extend_from_slice(sites);
    for bytes in rows.chunks_exact(widths.stride()) {
        write_record(&mut out, compact, widths.row(bytes))?;
    }
    out.extend_from_slice(r.0);
    Ok(out)
}

pub(crate) fn decode<'a>(
    prefix: &[u8],
    text: &'a [u8],
    extra: &[u8],
    tables: &[u8],
    archive: Option<&Archive>,
) -> Result<Verified<'a>, LoadError> {
    let mut r = Reader(prefix);
    r.word()?; // First archive row, needed only for replay or another save.
    let h = Header::read(&mut r, Target::X64)?;
    let mut facts = Reader(extra);
    let fix = r.word()?;
    let calls = r.word()?;
    let states = r.word()?;
    let count = states & 0x7fff_ffff;
    if text.len() != h.len as usize || !h.consistent(count, 0) {
        return Err(LoadError::Format);
    }
    let min = facts.word()?;
    let max = facts.word()?;
    let arity = if h.ranged {
        h.ranged_arity(min, max)?
    } else if min == max {
        h.fixed_arity(min)?
    } else {
        return Err(LoadError::Format);
    };
    let mut checkpoints = Vec::new();
    for _ in 0..facts.word()? {
        let operation = facts.word()?;
        let phase = match facts.word()? {
            0 => Phase::Before,
            1 => Phase::AfterCall,
            2 => Phase::AfterPoll,
            _ => return Err(LoadError::Format),
        };
        let return_pc = facts.word()?;
        let landing = facts.word()?;
        if return_pc >= h.len || landing >= h.len {
            return Err(LoadError::Bounds);
        }
        checkpoints.push(Checkpoint {
            operation,
            phase,
            return_pc,
            landing,
        });
    }
    if (fix & 0x7fff_ffff) as usize > text.len() / 4 {
        return Err(LoadError::Bounds);
    }
    let mut returns = Vec::new();
    let mut polls = Vec::new();
    let mut return_masks = Vec::new();
    let mut poll_masks = Vec::new();
    let n = (calls & 0x3fff_ffff) as usize;
    let mut sites = Reader(r.0);
    r.0 = r.0.get(n * 4..).ok_or(LoadError::Bounds)?;
    let sparse = calls >> 31 != 0;
    let wide = calls & 0x4000_0000 != 0;
    if wide && !sparse {
        return Err(LoadError::Format);
    }
    for _ in 0..n {
        let site = sites.word()?;
        let pc = site & 0x7fff_ffff;
        if pc >= h.len {
            return Err(LoadError::Bounds);
        }
        let (pcs, masks) = if site == pc {
            (&mut returns, &mut return_masks)
        } else {
            (&mut polls, &mut poll_masks)
        };
        pcs.push(pc);
        if sparse {
            let mut mask = u64::from(r.word()?);
            if wide {
                mask |= u64::from(r.word()?) << 32;
            }
            if h.homes < 64 && mask >> h.homes != 0 {
                return Err(LoadError::Format);
            }
            masks.push(mask);
        }
    }
    let mut osr_sources = Vec::new();
    for _ in 0..facts.word()? {
        let operation = facts.word()?;
        let pc = facts.word()?;
        let depth = facts.word()?;
        if pc >= h.len {
            return Err(LoadError::Bounds);
        }
        osr_sources.push(crate::osr::Entry {
            operation,
            pc,
            depth,
            homes: h.homes,
            imports: 0,
        });
    }
    let len = facts.word()? as usize;
    let (flags, tail) = facts.0.split_at_checked(len).ok_or(LoadError::Bounds)?;
    facts.0 = tail;
    let (states, widths) = states::read(&mut r, tables, count as usize)?;
    let (resumes, saved_resumes) = if let Some(archive) = archive {
        let span = |slice: &[u8]| {
            let i = slice
                .as_ptr()
                .addr()
                .checked_sub(archive.as_ptr().addr())
                .ok_or(LoadError::Bounds)?;
            if i > archive.len() || slice.len() > archive.len() - i {
                return Err(LoadError::Bounds);
            }
            Ok(i..i + slice.len())
        };
        (
            Vec::new(),
            Some(Box::new(Records {
                archive: archive.clone(),
                states: span(states)?,
                flags: span(flags)?,
                widths,
                len: h.len,
            })),
        )
    } else {
        (
            stream(states, flags, widths, h.len).collect::<Result<Vec<_>, _>>()?,
            None,
        )
    };
    if !r.0.len().is_multiple_of(12) {
        return Err(LoadError::Format);
    }
    let rows = r.0.len() / 12;
    let inline_polls = read_inline_polls(&mut r, rows, &polls)?;
    let mut patches = Vec::with_capacity(facts.0.len() / 12);
    while !facts.0.is_empty() {
        let pos = facts.word()?;
        if pos.checked_add(4).is_none_or(|end| end > h.len) {
            return Err(LoadError::Bounds);
        }
        patches.push((
            pos,
            Destination::Profile {
                kind: facts.word()?,
                operation: facts.word()?,
            },
        ));
    }
    let storage = if h.ranged { h.size } else { h.storage };
    let frame = Frame {
        tagged_end: h.homes * WORD,
        scalar_end: storage,
        control_end: storage,
        size: h.size,
        outgoing_bytes: 0,
        incoming_words: h.incoming_words,
    };
    Ok(Verified {
        target: Target::X64,
        text,
        patches,
        metadata: Metadata {
            inline_polls,
            osr_sources,
            osr_entries: Vec::new(),
            checkpoints,
            definition: h.definition,
            revision: h.revision,
            arity,
            rest_start: h.rest_start,
            frame,
            returns,
            polls,
            return_masks,
            poll_masks,
            resumes,
            saved_resumes,
        },
    })
}

// Both sources keep a read-only view alive for the duration of every
// resume point lookup, even if the executable pathname is replaced.
#[derive(Clone)]
pub(crate) enum Archive {
    Helpers(std::sync::Arc<crate::heap::storage::Storage<u8>>),
    Compiler(crate::heap::storage::Executable),
}

impl std::ops::Deref for Archive {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        match self {
            Self::Helpers(bytes) => bytes,
            Self::Compiler(bytes) => bytes.as_ref(),
        }
    }
}

pub(crate) struct Records {
    archive: Archive,
    states: std::ops::Range<usize>,
    flags: std::ops::Range<usize>,
    widths: states::Widths,
    len: u32,
}

impl PartialEq for Records {
    fn eq(&self, other: &Self) -> bool {
        self.iter().eq(other.iter())
    }
}

impl Records {
    pub(super) fn iter(&self) -> impl Iterator<Item = Resume> + '_ {
        stream(
            &self.archive[self.states.clone()],
            &self.archive[self.flags.clone()],
            self.widths,
            self.len,
        )
        .map(|record| record.expect("verified saved resume"))
    }
}

fn stream<'a>(
    states: &'a [u8],
    flags: &'a [u8],
    widths: states::Widths,
    len: u32,
) -> impl Iterator<Item = Result<Resume, LoadError>> + 'a {
    let mut data = Reader(flags);
    states
        .chunks_exact(widths.stride())
        .filter_map(move |bytes| {
            let (operation, kind, pc) = widths.row(bytes);
            if kind == state::LOOP_HEADER {
                return None;
            }
            Some((|| {
                if pc >= len {
                    return Err(LoadError::Bounds);
                }
                let phase = match kind {
                    state::BEFORE => Phase::Before,
                    state::AFTER_POLL => Phase::AfterPoll,
                    state::AFTER_CALL | state::AFTER_CALL_LIVE => Phase::AfterCall,
                    17..=31 if X64_ROOT_MASK & (1 << (kind - 16)) != 0 => Phase::AfterCall,
                    _ => return Err(LoadError::Format),
                };
                let f = if phase == Phase::AfterCall {
                    let (&f, rest) = data.0.split_first().ok_or(LoadError::Bounds)?;
                    data.0 = rest;
                    f
                } else {
                    0
                };
                if f & !7 != 0 {
                    return Err(LoadError::Format);
                }
                let direct_call = if f & 4 != 0 {
                    let at = data.word()?;
                    if at >= len {
                        return Err(LoadError::Bounds);
                    }
                    Some((at, data.word()?))
                } else {
                    None
                };
                Ok(Resume {
                    operation,
                    phase,
                    pc,
                    direct_call,
                    primary_register: (17..=31).contains(&kind).then(|| (kind - 16) as u8),
                    packet: f & 1 != 0,
                    direct_bind: f & 2 != 0,
                    live_results: kind == state::AFTER_CALL_LIVE,
                })
            })())
        })
}

// Recreate a regular compiler object before running the ordinary verifier.
// The on-disk relocation positions are untrusted here.
pub(crate) fn original_compiler(prefix: &[u8], text: &[u8]) -> Result<Vec<u8>, LoadError> {
    let mut r = Reader(prefix);
    let h = Header::read(&mut r, Target::X64)?;
    if h.len as usize != text.len() {
        return Err(LoadError::Format);
    }
    let fixes = r.word()?;
    r.word()?;
    r.word()?;
    let mut bytes = [prefix, text].concat();
    let out = &mut bytes[prefix.len()..];
    for _ in 0..(fixes & 0x7fff_ffff) {
        let (pos, _, _) = r.record(fixes >> 31 != 0)?;
        let at = pos as usize;
        out.get_mut(at..at + 4).ok_or(LoadError::Bounds)?.fill(0);
    }
    Ok(bytes)
}
