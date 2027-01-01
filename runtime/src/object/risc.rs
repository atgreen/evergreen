// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The AArch64, ppc64le and s390x verifiers share one envelope, one
//! record order and the checks that follow the fixups. Each ISA decodes
//! its own prologue and fixups, then reports the facts this module needs
//! through [`Isa`]. All offsets are bytes from the start of the text.
use super::{
    Checkpoint, Destination, Header, LoadError, Metadata, Phase, Reader, Resume, Verified, fixup,
    state,
};
use crate::{
    abi::*,
    osr::Entry,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::HashSet;
use std::ops::RangeInclusive;

pub(super) trait Isa {
    const TARGET: Target;
    /// The alignment of every instruction.
    const ALIGN: u32;
    /// Bytes a frame reserves beyond its homes and raw count.
    const FRAME_EXTRA: u32 = 0;
    /// The smallest frame size the prologue cannot encode.
    const FRAME_LIMIT: u32;
    /// From a mapped poll return to its status branch field.
    const POLL_STATUS: u32;
    /// From a mapped poll return to its AfterPoll landing.
    const POLL_LANDING: u32;
    /// From a frame exit's field to the end of the exit.
    const EXIT_TAIL: u32;
    /// From a checkpoint block's start to its mapped return.
    const CHECKPOINT_RETURN: u32;
    /// From a checkpoint block's start to its disabled skip.
    const CHECKPOINT_SKIP: u32;
    /// From a checkpoint's mapped return to its transfer branch and to
    /// the branch to its landing.
    const CHECKPOINT_TRANSFER: u32;
    const CHECKPOINT_CONTINUE: u32;

    /// Bytes from the start of a frame exit to its field.
    fn exit_span(ranged: bool) -> u32;
    /// Where the result code after the status test of the call that
    /// returns to RET begins.
    fn result_start(&self, ret: u32) -> Option<u32>;
    /// Whether the code at START is the normal epilogue.
    fn forwards(&self, start: u32) -> bool;
    /// The local branches of the poll that returns to RET.
    fn poll_branches(&self, ret: u32) -> [u32; 2];
    /// Follow the symbol fallback from START that rejoins CALL.
    fn symbol_dispatch(&self, patches: &[(u32, Destination)], start: u32, call: u32) -> Option<()>;
    /// Check the code from START to the AfterCall landing PC of the call
    /// that returns to CALL: a primary-result home store or a packet
    /// capture. Returns whether it is a packet, and any direct call.
    fn result(
        &self,
        call: u32,
        start: u32,
        pc: u32,
        homes: u32,
    ) -> Option<(bool, Option<(u32, u32)>)>;
    /// The T1 loop header whose Before state is at PC.
    fn osr_source(&self, operation: u32, pc: u32, homes: u32) -> Result<Entry, LoadError>;
    /// The assigned import stub at PC.
    fn osr_target(
        &self,
        operation: u32,
        pc: u32,
        total: u32,
        ranged: bool,
        patches: &[(u32, Destination)],
        states: &[Resume],
    ) -> Option<Entry>;
    /// Frame exits that lie beyond every resume state, each proven to
    /// belong to its guard.
    fn cold_exits(
        &self,
        _patches: &[(u32, Destination)],
        _resumes: &[Resume],
        _ranged: bool,
    ) -> Result<HashSet<u32>, LoadError> {
        Ok(HashSet::new())
    }
}

pub(super) struct Envelope<'a> {
    pub r: Reader<'a>,
    pub header: Header,
    pub fixes: u32,
    pub calls: u32,
    pub states: u32,
    pub text: &'a [u8],
}

/// Read the header and check that the records and text fill BYTES.
pub(super) fn envelope<I: Isa>(bytes: &[u8]) -> Result<Envelope<'_>, LoadError> {
    let mut r = Reader(bytes);
    let header = Header::read(&mut r, I::TARGET)?;
    let (fixes, calls, states) = (r.word()?, r.word()?, r.word()?);
    // Compact records and dense return masks are x86-64 only.
    if !header.consistent(states, I::FRAME_EXTRA)
        || header.size >= I::FRAME_LIMIT
        || !header.len.is_multiple_of(I::ALIGN)
        || fixes >> 31 != 0
        || calls >> 31 != 0
    {
        return Err(LoadError::Format);
    }
    let required = 12 * u64::from(fixes)
        + 4 * u64::from(calls)
        + 12 * u64::from(states)
        + u64::from(header.len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - header.len as usize..];
    Ok(Envelope {
        r,
        header,
        fixes,
        calls,
        states,
        text,
    })
}

/// What the fixup records establish, in record order.
#[derive(Default)]
pub(super) struct Fixups {
    pub patches: Vec<(u32, Destination)>,
    pub sites: Vec<(u32, Site)>,
    /// The fallback stub and the field after the guard of each
    /// computed call.
    pub symbol_calls: Vec<(u32, u32)>,
    pub checkpoints: Vec<Checkpoint>,
    profile_sites: Vec<(u32, u32, u32)>,
    profile_keys: HashSet<(u32, u32)>,
    /// The record the previous one requires next.
    pub required: Option<(u32, u32)>,
    end: u32,
}

impl Fixups {
    /// The next record: its field position, kind and value, and whether
    /// the previous record required it. Fields are ordered, disjoint,
    /// aligned to ALIGN and lie within LEN.
    pub fn next(
        &mut self,
        r: &mut Reader<'_>,
        len: u32,
        align: u32,
    ) -> Result<(u32, u32, u32, bool), LoadError> {
        let (pos, kind, value) = (r.word()?, r.word()?, r.word()?);
        if pos < self.end
            || !pos.is_multiple_of(align)
            || pos.checked_add(4).is_none_or(|p| p > len)
        {
            return Err(LoadError::Fixup);
        }
        self.end = pos + 4;
        // An inline guard's expected callable immediately follows its
        // slot load. A sampled call needs its whole relocation chain.
        let expected = self.required.take();
        if expected.is_some_and(|pair| pair != (pos, kind))
            || (matches!(
                kind,
                fixup::GUARD_EXPECTED | PROFILE_CALL | PROFILE_INVOKE | PROFILE_SAMPLE
            ) && expected.is_none())
        {
            return Err(LoadError::Fixup);
        }
        Ok((pos, kind, value, expected.is_some()))
    }

    /// The expected callable of the guard whose slot load precedes it.
    pub fn expected(&self, value: u32) -> Result<Destination, LoadError> {
        let Some((_, Destination::Slot(slot))) = self.patches.last() else {
            return Err(LoadError::Fixup);
        };
        Ok(Destination::Expected(value, *slot))
    }

    /// A profile site of KIND whose shape SHAPED checks given whether
    /// the kind is sampled. A sampled site's stub call is SAMPLE bytes
    /// after POS.
    pub fn profile(
        &mut self,
        pos: u32,
        kind: u32,
        value: u32,
        shaped: impl FnOnce(bool) -> bool,
        sample: u32,
    ) -> Result<Destination, LoadError> {
        let sampled = !matches!(kind, PROFILE_ENTRY | PROFILE_BACKEDGE);
        if !shaped(sampled) || !self.profile_keys.insert((kind, value)) {
            return Err(LoadError::Fixup);
        }
        if sampled {
            self.required = Some((pos + sample, PROFILE_SAMPLE));
        }
        self.profile_sites.push((pos, kind, value));
        Ok(Destination::Profile {
            kind,
            operation: value,
        })
    }

    /// A checkpoint probe of KIND that passes the exact mapped RET. Both
    /// local skips land LANDING bytes beyond it.
    pub fn checkpoint(&mut self, kind: u32, ret: u32, landing: u32) -> Destination {
        self.checkpoints.push(Checkpoint {
            operation: 0,
            phase: if kind == fixup::CHECKPOINT_BEFORE {
                Phase::Before
            } else {
                Phase::AfterCall
            },
            return_pc: ret,
            landing: ret + landing,
        });
        self.sites.push((ret, Site::Poll));
        Destination::Local(ret)
    }
}

/// The phase a frame exit of KIND resumes.
pub(super) fn exit_phase(kind: u32) -> Phase {
    match kind {
        EXIT_BEFORE => Phase::Before,
        EXIT_AFTER_CALL => Phase::AfterCall,
        _ => Phase::AfterPoll,
    }
}

/// Check everything after the fixups: local branches, safepoint maps,
/// resume states, profile sites, checkpoints, OSR entries and frame
/// exits. ARITY_FIELDS are the fields of the entry's count branches.
pub(super) fn finish<'a, I: Isa>(
    isa: &I,
    envelope: Envelope<'a>,
    arity: RangeInclusive<u32>,
    arity_fields: &[u32],
    fixups: Fixups,
) -> Result<Verified<'a>, LoadError> {
    let Envelope {
        mut r,
        header,
        calls,
        states,
        text,
        ..
    } = envelope;
    let Fixups {
        patches,
        mut sites,
        symbol_calls,
        mut checkpoints,
        profile_sites,
        required,
        ..
    } = fixups;
    let Header {
        definition,
        revision,
        size,
        homes,
        ranged,
        incoming_words,
        rest_start,
        storage,
        len,
    } = header;
    if required.is_some() {
        return Err(LoadError::Fixup);
    }
    // Fields are ordered and disjoint, so a field has at most one patch.
    let local = |pos: u32, to: Option<u32>| {
        matches!(
            patches.binary_search_by_key(&pos, |(p, _)| *p),
            Ok(i) if matches!(patches[i].1, Destination::Local(t) if to.is_none_or(|to| t == to))
        )
    };
    // Every arity branch is local.
    if !arity_fields.iter().all(|&pos| local(pos, None)) {
        return Err(LoadError::Fixup);
    }
    // Every poll and status branch is local. Checkpoints are checked
    // with their resume states below.
    for &(pc, site) in &sites {
        if checkpoints.iter().any(|c| c.return_pc == pc) {
            continue;
        }
        let needed = match site {
            Site::Poll => isa.poll_branches(pc),
            Site::Return => [isa.result_start(pc).ok_or(LoadError::Fixup)? - 4; 2],
        };
        if !needed.iter().all(|&pos| local(pos, None)) {
            return Err(LoadError::Fixup);
        }
    }
    for (start, call) in symbol_calls {
        isa.symbol_dispatch(&patches, start, call)
            .ok_or(LoadError::Fixup)?;
    }
    let frame = Frame {
        tagged_end: homes * WORD,
        scalar_end: if ranged { size } else { storage },
        control_end: if ranged { size } else { storage },
        size,
        outgoing_bytes: 0,
        incoming_words,
    };
    // Every home is tagged at every safepoint.
    let live: Vec<_> = (1..=homes)
        .map(|n| (Location::Stack(-((n * WORD) as i32)), MAP_TAGGED))
        .collect();
    let mut returns = Vec::new();
    let mut polls = Vec::new();
    let mut maps = Vec::new();
    for _ in 0..calls {
        let word = r.word()?;
        let pc = word & 0x7fff_ffff;
        let site = if word == pc {
            returns.push(pc);
            Site::Return
        } else {
            polls.push(pc);
            Site::Poll
        };
        maps.push(Map {
            pc,
            site,
            live: &live,
        });
    }
    sites.sort_by_key(|&(pc, _)| pc);
    verify::maps(I::TARGET, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
    // A forwarding call falls from its status test into the normal
    // epilogue with the callee's results. It has no after-call point.
    let mut pending = returns.iter().filter(|&&pc| {
        isa.result_start(pc)
            .is_none_or(|start| !isa.forwards(start))
    });
    let mut resumes = Vec::new();
    let mut keys = HashSet::new();
    let mut prev: Option<(u32, u32)> = None;
    let mut osr_sources: Vec<Entry> = Vec::new();
    let mut osr_entries: Vec<Entry> = Vec::new();
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        if kind == state::LOOP_HEADER {
            // A T1 loop header shares its Before state's PC.
            if prev != Some((operation, pc))
                || !osr_entries.is_empty()
                || osr_sources.iter().any(|e| e.operation == operation)
            {
                return Err(LoadError::Resume);
            }
            osr_sources.push(isa.osr_source(operation, pc, homes)?);
            continue;
        }
        if kind == state::OSR_ENTRY {
            // Assigned entry stubs follow every ordinary state.
            if !osr_sources.is_empty()
                || !pc.is_multiple_of(I::ALIGN)
                || prev.is_none_or(|(_, p)| p >= pc)
                || osr_entries
                    .iter()
                    .any(|e| e.operation == operation || e.pc >= pc)
            {
                return Err(LoadError::Resume);
            }
            osr_entries.push(
                isa.osr_target(operation, pc, homes, ranged, &patches, &resumes)
                    .ok_or(LoadError::Resume)?,
            );
            continue;
        }
        if !osr_entries.is_empty() {
            return Err(LoadError::Resume);
        }
        let phase = match kind {
            state::BEFORE => Phase::Before,
            state::AFTER_CALL => Phase::AfterCall,
            state::AFTER_POLL => Phase::AfterPoll,
            _ => return Err(LoadError::Resume),
        };
        if pc >= len
            || !pc.is_multiple_of(I::ALIGN)
            || prev.is_some_and(|(_, p)| pc < p)
            || !keys.insert((operation, phase))
        {
            return Err(LoadError::Resume);
        }
        if phase == Phase::AfterPoll {
            // The landing follows the status test of a mapped poll in
            // the same operation, and that test branches locally.
            let ret = pc.checked_sub(I::POLL_LANDING).ok_or(LoadError::Resume)?;
            if prev.is_none_or(|(op, start)| op != operation || start >= ret)
                || polls.binary_search(&ret).is_err()
                || !local(ret + I::POLL_STATUS, None)
            {
                return Err(LoadError::Resume);
            }
        }
        let mut packet = false;
        let mut direct_call = None;
        if phase == Phase::AfterCall {
            // After the status branch the primary result store or the
            // packet capture completes before the landing.
            let call = *pending.next().ok_or(LoadError::Resume)?;
            let start = isa.result_start(call).ok_or(LoadError::Resume)?;
            (packet, direct_call) = isa
                .result(call, start, pc, homes)
                .ok_or(LoadError::Resume)?;
            if prev.is_none_or(|(op, p)| op != operation || p >= call) {
                return Err(LoadError::Resume);
            }
        }
        resumes.push(Resume {
            operation,
            primary_register: None,
            phase,
            pc,
            packet,
            direct_bind: false,
            live_results: false,
            direct_call,
            #[cfg(target_arch = "aarch64")]
            slot: None,
        });
        prev = Some((operation, pc));
    }
    if pending.next().is_some() {
        return Err(LoadError::Resume);
    }
    for &(pos, kind, operation) in &profile_sites {
        // The entry site precedes every state. Others belong to their
        // operation's Before interval.
        let index = resumes.partition_point(|r| r.pc <= pos);
        if kind == PROFILE_ENTRY {
            if operation != 0 || index != 0 {
                return Err(LoadError::Resume);
            }
        } else if index == 0
            || resumes[index - 1].operation != operation
            || resumes[index - 1].phase != Phase::Before
        {
            return Err(LoadError::Resume);
        }
    }
    for point in &mut checkpoints {
        // The block starts at its resume state. Its local skips reach
        // the landing, and the transfer test branches locally.
        let start = point.return_pc - I::CHECKPOINT_RETURN;
        if !local(start + I::CHECKPOINT_SKIP, Some(point.landing))
            || !local(
                point.return_pc + I::CHECKPOINT_CONTINUE,
                Some(point.landing),
            )
            || !local(point.return_pc + I::CHECKPOINT_TRANSFER, None)
        {
            return Err(LoadError::Resume);
        }
        let r = resumes
            .iter()
            .rev()
            .find(|r| r.phase == point.phase && r.pc == start)
            .ok_or(LoadError::Resume)?;
        if point.phase == Phase::AfterCall && !r.packet {
            return Err(LoadError::Resume);
        }
        point.operation = r.operation;
    }
    for source in &osr_sources {
        if !checkpoints.iter().any(|c| {
            c.operation == source.operation
                && c.phase == Phase::Before
                && c.return_pc == source.pc + I::CHECKPOINT_RETURN
        }) {
            return Err(LoadError::Resume);
        }
    }
    // Any other frame exit belongs to the latest resume state before it,
    // which must precede the complete exit sequence.
    let cold = isa.cold_exits(&patches, &resumes, ranged)?;
    for (pos, dest) in &patches {
        if let Destination::Resume(op, phase, Some(_)) = dest
            && !cold.contains(pos)
        {
            let i = resumes.partition_point(|r| r.pc <= *pos);
            if i == 0
                || resumes[i - 1].operation != *op
                || resumes[i - 1].phase != *phase
                || resumes[i - 1].pc > pos - I::exit_span(ranged)
                || resumes.get(i).is_some_and(|r| r.pc < pos + I::EXIT_TAIL)
            {
                return Err(LoadError::Resume);
            }
        }
    }
    Ok(Verified {
        target: I::TARGET,
        metadata: Metadata {
            inline_polls: Vec::new(),
            osr_sources,
            osr_entries,
            checkpoints,
            definition,
            revision,
            arity,
            rest_start,
            frame,
            returns,
            return_masks: vec![],
            poll_masks: vec![],
            polls,
            resumes,
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            saved_resumes: None,
        },
        text,
        patches,
    })
}
