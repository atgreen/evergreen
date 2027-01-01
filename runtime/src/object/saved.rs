// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Extra facts derived by the x64 verifier, saved with prelinked T1 helpers.
//! The prefix already contains the frame, map PCs and operations. Keep
//! only the information that would otherwise require reading instructions.
use super::*;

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
        put(&mut out, s.depth);
    }
    for r in m.resumes.iter().filter(|r| r.phase == Phase::AfterCall) {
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
    for &(pos, ref patch) in &obj.patches {
        if let Destination::Profile { kind, operation } = *patch {
            put(&mut out, pos);
            put(&mut out, kind);
            put(&mut out, operation);
        }
    }
    out
}

pub(crate) fn decode<'a>(
    prefix: &[u8],
    text: &'a [u8],
    extra: &[u8],
) -> Result<Verified<'a>, LoadError> {
    let mut r = Reader(prefix);
    let h = Header::read(&mut r, Target::X64)?;
    let mut facts = Reader(extra);
    let fix = r.word()?;
    let compact = fix >> 31 != 0;
    let stride = if compact { 5 } else { 12 };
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
    // The fixed displacements were resolved when the text was saved.
    let skip = (fix & 0x7fff_ffff) as usize * stride;
    r.0 = r.0.get(skip..).ok_or(LoadError::Bounds)?;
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
    if count as usize > r.0.len() / stride {
        return Err(LoadError::Bounds);
    }
    let mut resumes = Vec::with_capacity(count as usize);
    let mut osr_sources = Vec::new();
    // A loop source and its Before label share a PC. The source depths
    // precede the variable-size call facts.
    let depth_count = facts.word()?;
    let (depths, rest) = facts
        .0
        .split_at_checked(depth_count as usize * 4)
        .ok_or(LoadError::Bounds)?;
    let mut depths = Reader(depths);
    facts.0 = rest;
    for _ in 0..count {
        let (operation, kind, pc) = r.record(compact)?;
        if pc >= h.len {
            return Err(LoadError::Bounds);
        }
        let phase = match kind {
            state::BEFORE => Phase::Before,
            state::AFTER_POLL => Phase::AfterPoll,
            state::AFTER_CALL | state::AFTER_CALL_LIVE => Phase::AfterCall,
            17..=31 if X64_ROOT_MASK & (1 << (kind - 16)) != 0 => Phase::AfterCall,
            state::LOOP_HEADER => {
                osr_sources.push(crate::osr::Entry {
                    operation,
                    pc,
                    depth: depths.word()?,
                    homes: h.homes,
                    imports: 0,
                });
                continue;
            }
            _ => return Err(LoadError::Format),
        };
        let flags = if phase == Phase::AfterCall {
            let (&f, tail) = facts.0.split_first().ok_or(LoadError::Bounds)?;
            facts.0 = tail;
            f
        } else {
            0
        };
        if flags & !7 != 0 {
            return Err(LoadError::Format);
        }
        let direct_call = if flags & 4 != 0 {
            let at = facts.word()?;
            if at >= h.len {
                return Err(LoadError::Bounds);
            }
            Some((at, facts.word()?))
        } else {
            None
        };
        resumes.push(Resume {
            operation,
            phase,
            pc,
            direct_call,
            primary_register: (17..=31).contains(&kind).then(|| (kind - 16) as u8),
            packet: flags & 1 != 0,
            direct_bind: flags & 2 != 0,
            live_results: kind == state::AFTER_CALL_LIVE,
        });
    }
    if osr_sources.len() != depth_count as usize || !r.0.len().is_multiple_of(12) {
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
        },
    })
}
