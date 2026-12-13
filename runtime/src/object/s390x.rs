//! Linux s390x template subset. The EGC1 envelope stays little-endian.
//! The text holds big-endian z/Architecture instructions. A fixup names
//! the 32-bit immediate of a RIL instruction, two bytes after its start.
//! Anything outside the accepted subset is rejected, never guessed.
use super::{Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::HashSet;

/// AGHI R15,-16; STG R11,0(R15); STG R14,8(R15); LGR R11,R15.
const LINK: [u8; 20] = [
    0xa7, 0xfb, 0xff, 0xf0, 0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24, 0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x24,
    0xb9, 0x04, 0x00, 0xbf,
];

/// BRCL with any condition mask. Its immediate starts at byte 2.
fn relative_branch(text: &[u8], pos: usize) -> bool {
    matches!(text.get(pos.wrapping_sub(2)..pos), Some([0xc0, m]) if m & 0x0f == 4 && m >> 4 != 0)
}

/// LGRL from a pinned root. Templates materialize a home through R2.
/// Register-selected code targets an allocatable tagged register.
fn root_load(text: &[u8], pos: usize) -> bool {
    let Some(&[0xc4, b]) = text.get(pos.wrapping_sub(2)..pos) else {
        return false;
    };
    let reg = b >> 4;
    if b & 0x0f != 8 {
        return false;
    }
    if reg == 2 {
        matches!(text.get(pos + 4..pos + 10), Some([0xe3, 0x20, b, _, _, 0x24]) if b >> 4 == 0xb)
    } else {
        S390X_ROOT_MASK & (1 << reg) != 0
    }
}

/// AGSI EXEC_DEOPTS(R13),1; LA R8,EXEC_DEOPTS(R13); BRCL 15 to the
/// pinned baseline. The fixup is the BRCL immediate.
fn deopt_exit(text: &[u8], pos: usize) -> bool {
    let d = EXEC_DEOPTS;
    let (hi, lo) = (0xd0 | (d >> 8 & 0xf) as u8, d as u8);
    pos >= 12
        && text[pos - 12..pos]
            == [
                0xeb, 0x01, hi, lo, 0x00, 0x7a, 0x41, 0x80, hi, lo, 0xc0, 0xf4,
            ]
}

/// After LARL R4,return: AGHI R15,-160; BASR R14,R1. The mapped return
/// is the next instruction, AGHI R15,160, followed by the status test
/// LTGR R2,R2 and BRCL 7 to the transfer exit.
const POLL_CALL: [u8; 6] = [0xa7, 0xfb, 0xff, 0x60, 0x0d, 0xe1];
const POLL_STATUS: [u8; 10] = [0xa7, 0xfb, 0x00, 0xa0, 0xb9, 0x02, 0x00, 0x22, 0xc0, 0x74];
/// From the mapped return to the AfterPoll landing.
const POLL_LANDING: u32 = 14;

/// After LGRL R1,slot: LG R8,5(R1); BASR R14,R8. The mapped return is
/// the next instruction.
const CALL: [u8; 8] = [
    0xe3,
    0x80,
    0x10,
    (ENTRY_OFFSET - CALLABLE_TAG) as u8,
    0x00,
    0x04,
    0x0d,
    0xe8,
];
/// LTGR R9,R9 and BRCL 7 to the transfer exit.
const CALL_STATUS: [u8; 6] = [0xb9, 0x02, 0x00, 0x99, 0xc0, 0x74];
/// The normal epilogue, which a forwarding call reaches with the
/// callee's results and count untouched.
const RETURN: [u8; 26] = [
    0xa7, 0x99, 0x00, 0x00, 0xb9, 0x04, 0x00, 0xfb, 0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x04, 0xe3, 0xb0,
    0xf0, 0x00, 0x00, 0x04, 0xa7, 0xfb, 0x00, 0x10, 0x07, 0xfe,
];

/// STG R2 to a home below FP.
fn home_store(code: &[u8]) -> bool {
    matches!(code, [0xe3, 0x20, b, _, _, 0x24] if b >> 4 == 0xb)
}

/// capture(exec, a, b, n, c) publishing R2, R3, R4 and the count in R0:
/// LGR R6,R4; LGR R4,R3; LGR R3,R2; LGR R5,R0; LGR R2,R13; then the
/// helper call through R1 with a register save area.
fn packet_capture(code: &[u8]) -> bool {
    let d = EXEC_CAPTURE;
    code == [
        0xb9,
        0x04,
        0x00,
        0x64,
        0xb9,
        0x04,
        0x00,
        0x43,
        0xb9,
        0x04,
        0x00,
        0x32,
        0xb9,
        0x04,
        0x00,
        0x50,
        0xb9,
        0x04,
        0x00,
        0x2d,
        0xe3,
        0x10,
        0xd0 | (d >> 8) as u8,
        d as u8,
        0x00,
        0x04,
        0xa7,
        0xfb,
        0xff,
        0x60,
        0x0d,
        0xe1,
        0xa7,
        0xfb,
        0x00,
        0xa0,
    ]
}

/// A frame exit from assigned T2 restores the T1 frame, counts the
/// deoptimization and names the restored home count before branching
/// to the pinned T1 resume: [LG R0,0(R15)] LAY R15,-SIZE(R11)
/// [STG R0,0(R15)] AGSI; LA R8; LGFI R2,HOMES; BRCL 15. A ranged entry
/// moves its raw count with the bracketed instructions. Returns the
/// tagged extent in bytes.
fn exit_extent(text: &[u8], pos: usize, ranged: bool, homes: u32) -> Result<u32, LoadError> {
    let span = exit_span(ranged) as usize;
    let start = pos.checked_sub(span).ok_or(LoadError::Resume)?;
    let mut code = &text[start..pos];
    if ranged {
        if code[..6] != [0xe3, 0x00, 0xf0, 0x00, 0x00, 0x04]
            || code[12..18] != [0xe3, 0x00, 0xf0, 0x00, 0x00, 0x24]
        {
            return Err(LoadError::Resume);
        }
        code = &code[6..];
    }
    let lay = &code[..6];
    let rest = if ranged { &code[12..] } else { &code[6..] };
    let d = EXEC_DEOPTS;
    let (hi, lo) = (0xd0 | (d >> 8 & 0xf) as u8, d as u8);
    if rest[..10] != [0xeb, 0x01, hi, lo, 0x00, 0x7a, 0x41, 0x80, hi, lo]
        || rest[10..12] != [0xc0, 0x21]
        || rest[16..18] != [0xc0, 0xf4]
    {
        return Err(LoadError::Resume);
    }
    let count = u32::from_be_bytes(rest[12..16].try_into().unwrap());
    let size = ((count + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT);
    let disp = (size as i32).wrapping_neg() as u32 & 0xf_ffff;
    let expected = [
        0xe3,
        0xf0,
        0xb0 | (disp >> 8 & 0xf) as u8,
        disp as u8,
        (disp >> 12) as u8,
        0x71,
    ];
    if count > homes || lay != expected {
        return Err(LoadError::Resume);
    }
    Ok(count * WORD)
}

/// Bytes from the start of a frame exit to its BRCL immediate.
fn exit_span(ranged: bool) -> u32 {
    if ranged { 36 } else { 24 }
}

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut r = Reader(bytes);
    if r.word()? != OBJECT_MAGIC {
        return Err(LoadError::Format);
    }
    let target = r.word()?;
    let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
    Target::LinuxS390x
        .check_versions(target, versions)
        .map_err(LoadError::Abi)?;
    let definition = r.word()?;
    let revision = r.word()?;
    let size = r.word()?;
    let layout = r.word()?;
    let homes = layout & 0xffff;
    let ranged = layout & 0x8000_0000 != 0;
    let width = (layout >> 16) & 0x7fff;
    let incoming_words = if ranged { 0 } else { width };
    let rest_start = if ranged { width.checked_sub(1) } else { None };
    let storage = (homes + u32::from(ranged)) * WORD;
    let len = r.word()?;
    let fixes = r.word()?;
    let calls = r.word()?;
    let states = r.word()?;
    if definition == 0
        || revision == 0
        || homes > HOME_LIMIT
        || incoming_words > STACK_ARGUMENT_LIMIT - 6
        || (incoming_words != 0 && incoming_words + 6 > homes)
        || states == 0
        || size != storage.next_multiple_of(ALIGNMENT)
        || !len.is_multiple_of(2)
    {
        return Err(LoadError::Format);
    }
    let required =
        12 * u64::from(fixes) + 4 * u64::from(calls) + 12 * u64::from(states) + u64::from(len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - len as usize..];
    // The walker relies on the exact link sequence and frame size. Both
    // precede the full count check and any access to incoming words.
    if !text.starts_with(&LINK)
        || text.get(20..22) != Some(&[0xc2, 0xf8])
        || text.get(22..26) != Some((-(size as i32)).to_be_bytes().as_slice())
    {
        return Err(LoadError::Format);
    }
    let arity = if ranged {
        // CLGFI R0,MIN and BRCL low; CLGFI R0,MAX and BRCL high; then
        // STG R0,0(R15) spills the raw count at the frame bottom.
        let code = text.get(26..56).ok_or(LoadError::Format)?;
        if code[..2] != [0xc2, 0x0e]
            || code[6..8] != [0xc0, 0x44]
            || code[12..14] != [0xc2, 0x0e]
            || code[18..20] != [0xc0, 0x24]
            || code[24..30] != [0xe3, 0x00, 0xf0, 0x00, 0x00, 0x24]
        {
            return Err(LoadError::Format);
        }
        let min = u32::from_be_bytes(code[2..6].try_into().unwrap());
        let max = u32::from_be_bytes(code[14..18].try_into().unwrap());
        if let Some(start) = rest_start {
            if start < min || start >= homes || max != COUNT_LIMIT - 1 {
                return Err(LoadError::Format);
            }
        } else if min >= max || max >= homes {
            return Err(LoadError::Format);
        }
        min..=max
    } else {
        let arity = match text.get(26..) {
            Some([0xa7, 0x0f, a, b, 0xc0, 0x74, ..]) => {
                u32::try_from(i16::from_be_bytes([*a, *b])).map_err(|_| LoadError::Format)?
            }
            Some([0xc2, 0x0c, a, b, c, d, 0xc0, 0x74, ..]) => u32::from_be_bytes([*a, *b, *c, *d]),
            _ => return Err(LoadError::Format),
        };
        if arity > homes
            || arity > STACK_ARGUMENT_LIMIT
            || arity.saturating_sub(6) != incoming_words
        {
            return Err(LoadError::Format);
        }
        arity..=arity
    };
    // A call that passed stack words restores SP with LAY from FP before
    // testing the status. Require exactly the fixed frame displacement.
    let lay = {
        let d = (-(size as i32)) as u32 & 0xf_ffff;
        [
            0xe3,
            0xf0,
            0xb0 | (d >> 8 & 0xf) as u8,
            d as u8,
            (d >> 12) as u8,
            0x71,
        ]
    };
    let result_start = |pc: usize| -> Option<usize> {
        let tail = text.get(pc..)?;
        let cleanup = if tail.starts_with(&lay) { lay.len() } else { 0 };
        tail.get(cleanup..)?
            .starts_with(&CALL_STATUS)
            .then_some(pc + cleanup + CALL_STATUS.len() + 4)
    };
    let mut patches = Vec::new();
    let mut sites = Vec::new();
    let mut required_patch = None;
    let mut end = 0;
    for _ in 0..fixes {
        let pos = r.word()?;
        let kind = r.word()?;
        let value = r.word()?;
        if pos < end || pos.checked_add(4).is_none_or(|p| p > len) {
            return Err(LoadError::Fixup);
        }
        end = pos + 4;
        if text[pos as usize..end as usize] != [0; 4] {
            return Err(LoadError::Fixup);
        }
        // An inline guard is a slot load immediately followed by the
        // comparison with the pinned expected callable.
        let expected = required_patch.take();
        if expected.is_some_and(|pair| pair != (pos, kind)) {
            return Err(LoadError::Fixup);
        }
        let destination = match kind {
            0 if value < len && value.is_multiple_of(2) && relative_branch(text, pos as usize) => {
                Destination::Local(value)
            }
            2 if root_load(text, pos as usize) => Destination::Symbol(value),
            9 if root_load(text, pos as usize) => Destination::String(value),
            10 if root_load(text, pos as usize) => Destination::Literal(value),
            // A named call loads the callable from its slot into R1 and
            // calls the entry it holds.
            1 if text.get(pos as usize - 2..pos as usize) == Some(&[0xc4, 0x18])
                && text[end as usize..].starts_with(&CALL)
                && result_start(end as usize + CALL.len()).is_some() =>
            {
                sites.push((end + CALL.len() as u32, Site::Return));
                Destination::Slot(value)
            }
            // poll(exec, fp, pc) receives the exact mapped return address.
            3 if text.get(pos as usize - 2..pos as usize) == Some(&[0xc0, 0x40])
                && value == end + POLL_CALL.len() as u32
                && text[end as usize..].starts_with(&POLL_CALL)
                && text[value as usize..].starts_with(&POLL_STATUS) =>
            {
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // Specialized exits restore canonical homes, count the
            // deoptimization and resume the pinned T1 body.
            4 if deopt_exit(text, pos as usize) => Destination::Resume(value, Phase::Before, None),
            EXIT_BEFORE | EXIT_AFTER_CALL | EXIT_AFTER_POLL => {
                let phase = match kind {
                    EXIT_BEFORE => Phase::Before,
                    EXIT_AFTER_CALL => Phase::AfterCall,
                    _ => Phase::AfterPoll,
                };
                let extent = exit_extent(text, pos as usize, ranged, homes)?;
                Destination::Resume(value, phase, Some(extent))
            }
            5 if text.get(pos as usize - 2..pos as usize) == Some(&[0xc4, 0x88])
                && text[end as usize..].starts_with(&[0xc6, 0x88]) =>
            {
                required_patch = Some((end + 2, 6));
                Destination::Slot(value)
            }
            6 if expected.is_some()
                && text.get(pos as usize - 2..pos as usize) == Some(&[0xc6, 0x88])
                && text[end as usize..].starts_with(&[0xc0, 0x74]) =>
            {
                let Some((_, Destination::Slot(slot))) = patches.last() else {
                    return Err(LoadError::Fixup);
                };
                Destination::Expected(value, *slot)
            }
            _ => return Err(LoadError::Fixup),
        };
        patches.push((pos, destination));
    }
    let frame = Frame {
        tagged_end: homes * WORD,
        scalar_end: if ranged { size } else { storage },
        control_end: if ranged { size } else { storage },
        size,
        outgoing_bytes: 0,
        incoming_words,
    };
    if required_patch.is_some() {
        return Err(LoadError::Fixup);
    }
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
    // A forwarding call falls from its status test into the normal
    // epilogue with the callee's results. It has no after-call point.
    let mut pending = returns.iter().filter(|&&pc| {
        result_start(pc as usize)
            .is_none_or(|start| text.get(start..start + RETURN.len()) != Some(&RETURN))
    });
    verify::maps(Target::LinuxS390x, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
    let mut resumes = Vec::new();
    let mut keys = HashSet::new();
    let mut prev: Option<(u32, u32)> = None;
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        let phase = match kind {
            0 => Phase::Before,
            1 => Phase::AfterCall,
            2 => Phase::AfterPoll,
            _ => return Err(LoadError::Resume),
        };
        if pc >= len
            || !pc.is_multiple_of(2)
            || prev.is_some_and(|(_, p)| pc < p)
            || !keys.insert((operation, phase))
        {
            return Err(LoadError::Resume);
        }
        if phase == Phase::AfterPoll {
            // The landing follows the status test of a mapped poll in
            // the same operation, and that test branches locally.
            let ret = pc.checked_sub(POLL_LANDING).ok_or(LoadError::Resume)?;
            let status = ret + POLL_STATUS.len() as u32;
            if prev.is_none_or(|(op, start)| op != operation || start >= ret)
                || polls.binary_search(&ret).is_err()
                || !matches!(
                    patches
                        .binary_search_by_key(&status, |(p, _)| *p)
                        .map(|i| &patches[i].1),
                    Ok(Destination::Local(_))
                )
            {
                return Err(LoadError::Resume);
            }
        }
        let mut direct_call = None;
        let mut packet = false;
        if phase == Phase::AfterCall {
            // After the status branch the primary result store completes
            // before the landing. A direct site set R0 just before LGRL.
            let call = *pending.next().ok_or(LoadError::Resume)?;
            let start = result_start(call as usize).ok_or(LoadError::Resume)?;
            let result = text.get(start..pc as usize).ok_or(LoadError::Resume)?;
            packet = packet_capture(result);
            if prev.is_none_or(|(op, p)| op != operation || p >= call)
                || !(home_store(result) || packet)
            {
                return Err(LoadError::Resume);
            }
            let load = call as usize - CALL.len() - 6;
            if let Some([0xa7, 0x09, a, b]) = text.get(load.wrapping_sub(4)..load) {
                let count = u16::from_be_bytes([*a, *b]);
                direct_call = Some((call - CALL.len() as u32, u32::from(count)));
            }
        }
        resumes.push(Resume {
            operation,
            phase,
            pc,
            packet,
            direct_call,
            #[cfg(target_arch = "aarch64")]
            slot: None,
        });
        prev = Some((operation, pc));
    }
    if pending.next().is_some() {
        return Err(LoadError::Resume);
    }
    // A frame exit belongs to the latest resume state before it, which
    // must precede the complete exit sequence.
    for (pos, dest) in &patches {
        if let Destination::Resume(op, phase, Some(_)) = dest {
            let i = resumes.partition_point(|r| r.pc <= *pos);
            if i == 0
                || resumes[i - 1].operation != *op
                || resumes[i - 1].phase != *phase
                || resumes[i - 1].pc > pos - exit_span(ranged)
                || resumes.get(i).is_some_and(|r| r.pc < pos + 4)
            {
                return Err(LoadError::Resume);
            }
        }
    }
    Ok(Verified {
        target: Target::LinuxS390x,
        metadata: Metadata {
            osr_sources: Vec::new(),
            osr_entries: Vec::new(),
            checkpoints: Vec::new(),
            definition,
            revision,
            arity,
            rest_start,
            frame,
            returns,
            polls,
            resumes,
        },
        text,
        patches,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Fixup or state records, three words each.
    type Records = Vec<[u32; 3]>;

    /// The (+ 40 2) body from the s390x T1 emitter: definition 1, one
    /// fixed argument count of zero and three homes.
    fn object(text: &[u8], fixups: &[[u32; 3]], states: &[[u32; 3]]) -> Vec<u8> {
        let mut out = Vec::new();
        let header = [
            OBJECT_MAGIC,
            LINUX_S390X,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            1,
            1,
            32,
            3,
            text.len() as u32,
            fixups.len() as u32,
            0,
            states.len() as u32,
        ];
        for w in header
            .iter()
            .chain(fixups.iter().flatten())
            .chain(states.iter().flatten())
        {
            out.extend_from_slice(&w.to_le_bytes());
        }
        out.extend_from_slice(text);
        out
    }

    fn body() -> Vec<u8> {
        let mut t = LINK.to_vec();
        t.extend_from_slice(&[0xc2, 0xf8, 0xff, 0xff, 0xff, 0xe0]); // AGFI R15,-32
        t.extend_from_slice(&[0xa7, 0x0f, 0, 0]); // CGHI R0,0
        t.extend_from_slice(&[0xc0, 0x74, 0, 0, 0, 0]); // BRCL 7 -> arity tail
        t.extend_from_slice(&[0xa7, 0x09, 0, 1]); // LGHI R0,1
        t.extend_from_slice(&[0x07, 0xfe]); // BR R14
        t
    }

    #[test]
    fn accepts_the_skeleton_subset() {
        let text = body();
        let bytes = object(&text, &[[32, 0, 36]], &[[1, 0, 36]]);
        let v = verify(&bytes).unwrap();
        assert_eq!(v.target, Target::LinuxS390x);
        assert_eq!(v.metadata.arity, 0..=0);
        assert!(matches!(v.patches[..], [(32, Destination::Local(36))]));
    }

    #[test]
    fn root_loads_feed_a_home() {
        let mut text = body();
        text.truncate(32); // keep the prologue and arity check, drop the field
        text.extend_from_slice(&[0, 0, 0, 0]); // BRCL field at 32
        let load = text.len() as u32 + 2;
        text.extend_from_slice(&[0xc4, 0x28, 0, 0, 0, 0]); // LGRL R2
        text.extend_from_slice(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x24]); // STG R2,-8(R11)
        text.extend_from_slice(&[0x07, 0xfe]);
        let ok = object(&text, &[[32, 0, 36], [load, 2, 7]], &[[1, 0, 36]]);
        let v = verify(&ok).unwrap();
        assert!(matches!(v.patches[1], (p, Destination::Symbol(7)) if p == load));
        for (at, byte) in [(load as usize - 1, 0x88), (load as usize + 5, 0x34)] {
            let mut bad = text.clone();
            bad[at] = byte; // LGRL into the scratch, or LG instead of STG
            assert!(verify(&object(&bad, &[[32, 0, 36], [load, 2, 7]], &[[1, 0, 36]])).is_err());
        }
        // Register-selected code may load into an allocatable root.
        let mut selected = text.clone();
        selected[load as usize - 1] = 0x38;
        assert!(
            verify(&object(
                &selected,
                &[[32, 0, 36], [load, 2, 7]],
                &[[1, 0, 36]]
            ))
            .is_ok()
        );
        assert!(verify(&object(&text, &[[32, 0, 36], [load, 0, 36]], &[[1, 0, 36]])).is_err());
    }

    /// Prologue, arity check, one poll and a return. Returns the text,
    /// fixups and states the T1 emitter would produce.
    fn polled() -> (Vec<u8>, Records, Records) {
        let mut t = body();
        t.truncate(36); // prologue, CGHI and the arity BRCL field at 32
        let poll = t.len() as u32; // CGHSI 80(R13),0
        t.extend_from_slice(&[0xe5, 0x58, 0xd0, 0x50, 0, 0, 0xc0, 0x84, 0, 0, 0, 0]);
        t.extend_from_slice(&[0xe3, 0x10, 0xd0, 0x50, 0x00, 0x04]); // LG R1,80(R13)
        t.extend_from_slice(&[0xb9, 0x04, 0x00, 0x2d, 0xb9, 0x04, 0x00, 0x3b]);
        let larl = t.len() as u32 + 2;
        t.extend_from_slice(&[0xc0, 0x40, 0, 0, 0, 0]);
        t.extend_from_slice(&POLL_CALL);
        let ret = t.len() as u32;
        t.extend_from_slice(&POLL_STATUS);
        t.extend_from_slice(&[0, 0, 0, 0]);
        let landing = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 0, 0x07, 0xfe]); // LGHI R0,0; BR R14
        let fixups = vec![
            [32, 0, landing],
            [poll + 8, 0, landing],
            [larl, 3, ret],
            [ret + 10, 0, landing],
        ];
        (t, fixups, vec![[1, 0, poll], [1, 2, landing]])
    }

    fn polled_object(text: &[u8], fixups: &[[u32; 3]], states: &[[u32; 3]], ret: u32) -> Vec<u8> {
        let mut out = object(text, fixups, states);
        // Insert the poll map word between fixups and states.
        let at = 60 + 12 * fixups.len();
        out.splice(at..at, (ret | 0x8000_0000).to_le_bytes());
        out[52..56].copy_from_slice(&1u32.to_le_bytes());
        out
    }

    #[test]
    fn polls_map_their_exact_return() {
        let (text, fixups, states) = polled();
        let ret = fixups[2][2];
        let ok = polled_object(&text, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.polls, [ret]);
        assert_eq!(v.metadata.resumes[1].phase, Phase::AfterPoll);
        let mut wrong_return = fixups.clone();
        wrong_return[2][2] = ret + 2;
        assert!(verify(&polled_object(&text, &wrong_return, &states, ret)).is_err());
        let mut wrong_landing = states.clone();
        wrong_landing[1][2] -= 2;
        assert!(verify(&polled_object(&text, &fixups, &wrong_landing, ret)).is_err());
        assert!(verify(&polled_object(&text, &fixups, &states, ret + 2)).is_err());
    }

    /// Prologue, arity check, a direct two-argument call storing its
    /// result to home 0, and a return. Text, fixups, states and the
    /// mapped return.
    fn called() -> (Vec<u8>, Records, Records, u32) {
        let mut t = body();
        t.truncate(36);
        let before = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 2]); // LGHI R0,2
        let slot = t.len() as u32 + 2;
        t.extend_from_slice(&[0xc4, 0x18, 0, 0, 0, 0]); // LGRL R1,slot
        t.extend_from_slice(&CALL);
        let ret = t.len() as u32;
        t.extend_from_slice(&CALL_STATUS);
        t.extend_from_slice(&[0, 0, 0, 0]);
        t.extend_from_slice(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x24]); // STG R2,-8(R11)
        let landing = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 1, 0x07, 0xfe]);
        let fixups = vec![
            [32, 0, landing],
            [slot, 1, 5],
            [ret + CALL_STATUS.len() as u32, 0, landing],
        ];
        (t, fixups, vec![[1, 0, before], [1, 1, landing]], ret)
    }

    fn called_object(text: &[u8], fixups: &[[u32; 3]], states: &[[u32; 3]], ret: u32) -> Vec<u8> {
        let mut out = polled_object(text, fixups, states, ret);
        // A return map is the plain PC.
        let at = 60 + 12 * fixups.len();
        out[at..at + 4].copy_from_slice(&ret.to_le_bytes());
        out
    }

    #[test]
    fn calls_map_their_return_and_result() {
        let (text, fixups, states, ret) = called();
        let ok = called_object(&text, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.returns, [ret]);
        assert!(matches!(v.patches[1].1, Destination::Slot(5)));
        let after = &v.metadata.resumes[1];
        assert_eq!(after.phase, Phase::AfterCall);
        assert_eq!(after.direct_call, Some((ret - CALL.len() as u32, 2)));
        let slot = fixups[1][0] as usize;
        // LGRL into R2, BASR through R9 and a non-home result store.
        for (at, byte) in [
            (slot - 1, 0x28),
            (ret as usize - 1, 0xe9),
            (ret as usize + 11, 0xc0),
        ] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&called_object(&bad, &fixups, &states, ret)).is_err());
        }
        // Every non-forwarding return needs its after-call landing.
        assert!(verify(&called_object(&text, &fixups, &states[..1], ret)).is_err());
    }

    #[test]
    fn saved_calls_publish_their_packet() {
        let (mut text, mut fixups, mut states, ret) = called();
        // Replace the home store with the capture sequence.
        let store = ret as usize + CALL_STATUS.len() + 4;
        let d = EXEC_CAPTURE;
        let capture = [
            0xb9,
            0x04,
            0x00,
            0x64,
            0xb9,
            0x04,
            0x00,
            0x43,
            0xb9,
            0x04,
            0x00,
            0x32,
            0xb9,
            0x04,
            0x00,
            0x50,
            0xb9,
            0x04,
            0x00,
            0x2d,
            0xe3,
            0x10,
            0xd0 | (d >> 8) as u8,
            d as u8,
            0x00,
            0x04,
            0xa7,
            0xfb,
            0xff,
            0x60,
            0x0d,
            0xe1,
            0xa7,
            0xfb,
            0x00,
            0xa0,
        ];
        text.splice(store..store + 6, capture);
        let landing = (store + capture.len()) as u32;
        for fix in fixups.iter_mut().filter(|f| f[1] == 0) {
            fix[2] = landing;
        }
        states[1][2] = landing;
        let ok = called_object(&text, &fixups, &states, ret);
        assert!(verify(&ok).unwrap().metadata.resumes[1].packet);
        // R5 must carry the count from R0.
        let mut bad = text.clone();
        bad[store + 15] = 0x51;
        assert!(verify(&called_object(&bad, &fixups, &states, ret)).is_err());
    }

    /// An optional entry accepting one or two arguments with three homes.
    /// The raw count word keeps the 32-byte frame.
    fn ranged(text: &[u8]) -> Vec<u8> {
        let mut out = object(text, &[[34, 0, 56], [46, 0, 56]], &[[1, 0, 56]]);
        out[40..44].copy_from_slice(&(3u32 | 0x8000_0000).to_le_bytes());
        out
    }

    fn ranged_body() -> Vec<u8> {
        let mut t = LINK.to_vec();
        t.extend_from_slice(&[0xc2, 0xf8, 0xff, 0xff, 0xff, 0xe0]); // AGFI R15,-32
        t.extend_from_slice(&[0xc2, 0x0e, 0, 0, 0, 1, 0xc0, 0x44, 0, 0, 0, 0]); // min 1
        t.extend_from_slice(&[0xc2, 0x0e, 0, 0, 0, 2, 0xc0, 0x24, 0, 0, 0, 0]); // max 2
        t.extend_from_slice(&[0xe3, 0x00, 0xf0, 0x00, 0x00, 0x24]); // STG R0,0(R15)
        t.extend_from_slice(&[0xa7, 0x09, 0, 1, 0x07, 0xfe]);
        t
    }

    #[test]
    fn ranged_entries_spill_the_raw_count() {
        let text = ranged_body();
        let ok = ranged(&text);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.arity, 1..=2);
        assert_eq!(v.metadata.frame.scalar_end, 32);
        // Swapped bound conditions, no count spill, and a maximum that
        // reaches the homes.
        for (at, byte) in [(33, 0x24), (50, 0xe4), (43, 3)] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&ranged(&bad)).is_err());
        }
    }

    /// Prologue and arity check, then an inline guard and a deopt exit.
    fn specialized() -> (Vec<u8>, Records) {
        let mut t = body();
        t.truncate(36);
        let slot = t.len() as u32 + 2;
        t.extend_from_slice(&[0xc4, 0x88, 0, 0, 0, 0]); // LGRL R8,slot
        t.extend_from_slice(&[0xc6, 0x88, 0, 0, 0, 0]); // CGRL R8,expected
        t.extend_from_slice(&[0xc0, 0x74, 0, 0, 0, 0]); // BRCL 7,exit
        t.extend_from_slice(&[0xa7, 0x09, 0, 0, 0x07, 0xfe]);
        let exit = t.len() as u32;
        let d = EXEC_DEOPTS;
        let (hi, lo) = (0xd0 | (d >> 8 & 0xf) as u8, d as u8);
        t.extend_from_slice(&[
            0xeb, 0x01, hi, lo, 0x00, 0x7a, 0x41, 0x80, hi, lo, 0xc0, 0xf4,
        ]);
        t.extend_from_slice(&[0, 0, 0, 0]);
        let fixups = vec![
            [32, 0, exit],
            [slot, 5, 3],
            [slot + 6, 6, 9],
            [slot + 12, 0, exit],
            [exit + 12, 4, 1],
        ];
        (t, fixups)
    }

    #[test]
    fn specialized_exits_and_guards_resume_t1() {
        let (text, fixups) = specialized();
        let states = [[1, 0, 36]];
        let ok = object(&text, &fixups, &states);
        let v = verify(&ok).unwrap();
        assert!(matches!(v.patches[2].1, Destination::Expected(9, 3)));
        assert!(matches!(
            v.patches[4].1,
            Destination::Resume(1, Phase::Before, None)
        ));
        assert_eq!(v.guard_definitions().collect::<Vec<_>>(), [9]);
        // A deopt that does not count, a guard compared in another
        // register, and a guard whose comparison has no fixup.
        let exit = fixups[4][0] as usize - 12;
        for (at, byte) in [(exit + 3, 0x60), (fixups[2][0] as usize - 1, 0x98)] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&object(&bad, &fixups, &states)).is_err());
        }
        let unpaired: Records = fixups.iter().copied().filter(|f| f[1] != 6).collect();
        assert!(verify(&object(&text, &unpaired, &states)).is_err());
        let lone: Records = fixups.iter().copied().filter(|f| f[1] != 5).collect();
        assert!(verify(&object(&text, &lone, &states)).is_err());
    }

    #[test]
    fn frame_exits_restore_the_t1_frame() {
        let mut t = body();
        t.truncate(36);
        t.extend_from_slice(&[0xe3, 0xf0, 0xbf, 0xe0, 0xff, 0x71]); // LAY R15,-32(R11)
        let d = EXEC_DEOPTS;
        let (hi, lo) = (0xd0 | (d >> 8 & 0xf) as u8, d as u8);
        t.extend_from_slice(&[0xeb, 0x01, hi, lo, 0x00, 0x7a, 0x41, 0x80, hi, lo]);
        t.extend_from_slice(&[0xc0, 0x21, 0, 0, 0, 3, 0xc0, 0xf4, 0, 0, 0, 0]); // LGFI R2,3
        let field = t.len() as u32 - 4;
        t.extend_from_slice(&[0x07, 0xfe]);
        let fixups = [[32, 0, 36], [field, EXIT_BEFORE, 1]];
        let ok = object(&t, &fixups, &[[1, 0, 36]]);
        let v = verify(&ok).unwrap();
        assert!(matches!(
            v.patches[1].1,
            Destination::Resume(1, Phase::Before, Some(24))
        ));
        assert_eq!(v.frame_exits(), 1);
        // A frame of the wrong size, more homes than the body has, a state
        // inside the exit and an exit for another operation.
        for (at, byte) in [(39, 0xd0), (57, 4)] {
            let mut bad = t.clone();
            bad[at] = byte;
            assert!(verify(&object(&bad, &fixups, &[[1, 0, 36]])).is_err());
        }
        assert!(verify(&object(&t, &fixups, &[[1, 0, 44]])).is_err());
        assert!(
            verify(&object(
                &t,
                &[[32, 0, 36], [field, EXIT_BEFORE, 2]],
                &[[1, 0, 36]]
            ))
            .is_err()
        );
    }

    #[test]
    fn rejects_shapes_outside_the_subset() {
        let text = body();
        // Odd branch target, a non-branch fixup site and an unknown kind.
        for fix in [[32, 0, 37], [28, 0, 36], [32, 2, 36]] {
            assert!(verify(&object(&text, &[fix], &[[1, 0, 36]])).is_err());
        }
        // A wrong frame size in AGFI and a later prologue mutation.
        for (at, byte) in [(25, 0xd0), (17, 0x05)] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&object(&bad, &[[32, 0, 36]], &[[1, 0, 36]])).is_err());
        }
        // Only Before states, at even and ordered PCs.
        assert!(verify(&object(&text, &[[32, 0, 36]], &[[1, 1, 36]])).is_err());
        assert!(verify(&object(&text, &[[32, 0, 36]], &[[1, 0, 37]])).is_err());
    }
}
