// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux s390x template subset. The EGC1 envelope stays little-endian.
//! The text holds big-endian z/Architecture instructions. A fixup names
//! the 32-bit immediate of a RIL instruction, two bytes after its start.
//! Anything outside the accepted subset is rejected, never guessed.
use super::{
    Destination, Header, LoadError, Phase, Resume, Verified, fixup,
    risc::{self, Fixups, Isa},
};
use crate::{
    abi::*,
    osr::Entry,
    verify::{Site, Target},
};
use std::collections::HashSet;
use std::ops::RangeInclusive;

/// AGHI R15,-16; STG R11,0(R15); STG R14,8(R15); LGR R11,R15.
const LINK: [u8; 20] = [
    0xa7, 0xfb, 0xff, 0xf0, 0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24, 0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x24,
    0xb9, 0x04, 0x00, 0xbf,
];

/// BRCL with any condition mask. Its immediate starts at byte 2.
fn relative_branch(text: &[u8], pos: usize) -> bool {
    matches!(text.get(pos.wrapping_sub(2)..pos), Some([0xc0, m]) if m & 0x0f == 4 && m >> 4 != 0)
}

/// Whether straight-line code contains an unconditional register branch.
/// The first two bits of an instruction encode its length.
fn returns_between(text: &[u8]) -> bool {
    let mut at = 0;
    while let Some(&[op, reg]) = text.get(at..at + 2) {
        if op == 0x07 && reg >> 4 == 15 {
            return true;
        }
        at += [2, 4, 4, 6][usize::from(op >> 6)];
    }
    false
}

/// LGRL from a pinned root. Templates materialize one of HOMES through
/// R2. Register-selected code targets an allocatable tagged register.
fn root_load(text: &[u8], pos: usize, homes: u32) -> bool {
    let Some(&[0xc4, b]) = text.get(pos.wrapping_sub(2)..pos) else {
        return false;
    };
    let reg = b >> 4;
    if b & 0x0f != 8 {
        return false;
    }
    if reg == 2 {
        text.get(pos + 4..pos + 10)
            .is_some_and(|store| home_store(store, homes))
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

/// After LARL R8,site: L R9,0(R8); CLFI R9,-1; BRC 8 over the update;
/// AHI R9,1; ST R9,0(R8). A sampled site continues with CL R9,4(R8);
/// BRC 4 over the call; BRASL R14,stub.
fn profile_site(tail: &[u8], sampled: bool) -> bool {
    let skip = if sampled { 13 } else { 6 };
    tail.starts_with(&[
        0x58, 0x90, 0x80, 0x00, 0xc2, 0x9f, 0xff, 0xff, 0xff, 0xff, 0xa7, 0x84, 0x00, skip, 0xa7,
        0x9a, 0x00, 0x01, 0x50, 0x90, 0x80, 0x00,
    ]) && (!sampled
        || tail[22..].starts_with(&[0x55, 0x90, 0x80, 0x04, 0xa7, 0x44, 0x00, 0x05, 0xc0, 0xe5]))
}
/// From the end of a sampled site's LARL field to its BRASL field.
const PROFILE_SAMPLE_FIELD: u32 = 32;
/// A complete sampled site, LARL included.
const PROFILE_SITE: u32 = 42;

/// STG R2 to one of HOMES below FP.
fn home_store(code: &[u8], homes: u32) -> bool {
    matches!(code, [0xe3, 0x20, b, _, _, 0x24] if b >> 4 == 0xb)
        && rxy_home(code).is_some_and(|home| home < homes)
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

/// Checkpoint block, from its start to the mapped return and from the
/// return to the landing beyond the indirect branch:
/// LG R1,EXEC_CHECKPOINT(R13); LTGR R1,R1; BRCL 8,landing;
/// LGR R2,R13; LGR R3,R11; LARL R4,return; AGHI R15,-160; BASR R14,R1;
/// return: AGHI R15,160; CLGFI R2,1; BRCL 8,transfer; BRCL 4,landing;
/// BR R2; landing:
const CHECKPOINT_RETURN: u32 = 36;
const CHECKPOINT_LANDING: u32 = 24;

fn checkpoint_block(text: &[u8], ret: u32) -> bool {
    let Some(start) = ret.checked_sub(CHECKPOINT_RETURN) else {
        return false;
    };
    let Some(block) = text.get(start as usize..(ret + CHECKPOINT_LANDING) as usize) else {
        return false;
    };
    let d = EXEC_CHECKPOINT;
    block[..6] == [0xe3, 0x10, 0xd0 | (d >> 8 & 0xf) as u8, d as u8, 0x00, 0x04]
        && block[6..12] == [0xb9, 0x02, 0x00, 0x11, 0xc0, 0x84]
        && block[16..26] == [0xb9, 0x04, 0x00, 0x2d, 0xb9, 0x04, 0x00, 0x3b, 0xc0, 0x40]
        && block[30..36] == POLL_CALL
        && block[36..48] == [0xa7, 0xfb, 0x00, 0xa0, 0xc2, 0x2e, 0, 0, 0, 1, 0xc0, 0x84]
        && block[52..54] == [0xc0, 0x44]
        && block[58..60] == [0x07, 0xf2]
}

/// The home index an RXY load or store on FP addresses.
fn rxy_home(code: &[u8]) -> Option<u32> {
    if code[2] >> 4 != 0xb {
        return None;
    }
    let d = (u32::from(code[4]) << 12) | (u32::from(code[2] & 0xf) << 8) | u32::from(code[3]);
    let disp = ((d << 12) as i32) >> 12;
    if disp >= 0 || disp % WORD as i32 != 0 {
        return None;
    }
    (disp.unsigned_abs() / WORD).checked_sub(1)
}

/// LAY R15,-SIZE(R11).
fn lay(size: u32) -> [u8; 6] {
    let d = (size as i32).wrapping_neg() as u32 & 0xf_ffff;
    [
        0xe3,
        0xf0,
        0xb0 | (d >> 8 & 0xf) as u8,
        d as u8,
        (d >> 12) as u8,
        0x71,
    ]
}

/// An RXY instruction with no index register.
fn rxy(op: u16, r: u8, base: u8, disp: i32) -> [u8; 6] {
    let d = disp as u32 & 0xf_ffff;
    [
        (op >> 8) as u8,
        r << 4,
        (base << 4) | (d >> 8 & 0xf) as u8,
        d as u8,
        (d >> 12) as u8,
        op as u8,
    ]
}

/// LG R1,home(R11); LGHI R8,mask; NGR R8,R1; CGHI R8,callable; BRCL 7.
/// The fixup is the BRCL immediate, which names the symbol fallback.
fn invoke_guard(before: &[u8], homes: u32) -> bool {
    let Some(code) = before.len().checked_sub(20).map(|at| &before[at..]) else {
        return false;
    };
    let tag = CALLABLE_TAG as u8;
    code[..2] == [0xe3, 0x10]
        && code[5] == 0x04
        && rxy_home(&code[..6]).is_some_and(|h| h < homes)
        && code[6..]
            == [
                0xa7,
                0x89,
                0x00,
                TAG_MASK as u8,
                0xb9,
                0x80,
                0x00,
                0x81,
                0xa7,
                0x8f,
                0x00,
                tag,
                0xc0,
                0x74,
            ]
}

// Follow the six local relocations in the symbol fallback. R1 holds the
// designator and R8 its low tag. A successful lookup rejoins the original
// call with R0 and R2-R7 intact.
fn symbol_dispatch(
    text: &[u8],
    patches: &[(u32, Destination)],
    start: u32,
    call: u32,
    frame: u32,
) -> Option<()> {
    let mut pc = start as usize;
    let mut index = patches.partition_point(|&(pos, _)| pos < start);
    let mut step = |code: &[u8], mask: u8| -> Option<u32> {
        let code = [code, &[0xc0, (mask << 4) | 4]].concat();
        if !text.get(pc..)?.starts_with(&code) {
            return None;
        }
        pc += code.len();
        let (pos, Destination::Local(target)) = patches.get(index)? else {
            return None;
        };
        if *pos as usize != pc {
            return None;
        }
        index += 1;
        pc += 4;
        Some(*target)
    };
    let nil = rxy(0xe321, 1, 13, EXEC_NIL as i32);
    let heap = [0xa7, 0x8f, 0x00, HEAP_TAG as u8];
    let layout = [
        &rxy(0xe316, 8, 1, 4 - HEAP_TAG as i32)[..],
        &[0xc2, 0x8f],
        &SYMBOL_LAYOUT.to_be_bytes(),
    ]
    .concat();
    let link = [
        &rxy(0xe304, 1, 1, (SYMBOL_LINK_OFFSET - HEAP_TAG) as i32)[..],
        &[0xb9, 0x02, 0x00, 0x11],
    ]
    .concat();
    let slot = [&rxy(0xe304, 1, 1, 0)[..], &[0xb9, 0x02, 0x00, 0x11]].concat();
    let undefined = step(&nil, 8)?;
    let invalid = step(&heap, 7)?;
    if step(&layout, 7)? != invalid
        || step(&link, 8)? != undefined
        || step(&slot, 8)? != undefined
        || step(&[], 15)? != call
    {
        return None;
    }
    let restore = lay(frame);
    for target in [undefined, invalid] {
        let cold = text.get(target as usize..)?.strip_prefix(&restore)?;
        if target == undefined {
            cold.strip_prefix(&rxy(0xe304, 2, 13, EXEC_UNDEFINED_FUNCTION as i32))?;
        } else {
            cold.strip_prefix(&[0xc0, 0xf4])?;
        }
    }
    (undefined != invalid).then_some(())
}

/// A T1 loop header leaves its depth in R8 at the checkpoint landing.
fn osr_source(
    operation: u32,
    pc: u32,
    homes: u32,
    text: &[u8],
) -> Result<crate::osr::Entry, LoadError> {
    let at = (pc + CHECKPOINT_RETURN + CHECKPOINT_LANDING) as usize;
    let Some([0xc0, 0x81, a, b, c, d, ..]) = text.get(at..) else {
        return Err(LoadError::Resume);
    };
    Ok(crate::osr::Entry {
        operation,
        pc,
        homes,
        depth: u32::from_be_bytes([*a, *b, *c, *d]),
        imports: 0,
    })
}

/// The no-safepoint import stub of an assigned body: LGFI R2,HOMES;
/// LGFI R8,DEPTH; the frame resize to TOTAL homes; LGHI R2,0; one store
/// per spill slot in order; LG imports from distinct canonical homes into
/// distinct allocatable registers or, through R2, fresh spills; and BRCL
/// to the header's Before landing.
fn osr_target(
    operation: u32,
    pc: u32,
    total: u32,
    ranged: bool,
    text: &[u8],
    patches: &[(u32, Destination)],
    states: &[Resume],
) -> Option<crate::osr::Entry> {
    let head = text.get(pc as usize..pc as usize + 12)?;
    let homes = u32::from_be_bytes(head[2..6].try_into().unwrap());
    let depth = u32::from_be_bytes(head[8..12].try_into().unwrap());
    if homes > total || head[..2] != [0xc0, 0x21] || head[6..8] != [0xc0, 0x81] {
        return None;
    }
    let mut at = pc as usize + 12;
    let resize = lay(((total + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT));
    if ranged {
        if text.get(at..at + 6)? != [0xe3, 0x00, 0xf0, 0x00, 0x00, 0x04]
            || text.get(at + 6..at + 12)? != resize
            || text.get(at + 12..at + 18)? != [0xe3, 0x00, 0xf0, 0x00, 0x00, 0x24]
        {
            return None;
        }
        at += 18;
    } else {
        if text.get(at..at + 6)? != resize {
            return None;
        }
        at += 6;
    }
    if text.get(at..at + 4)? != [0xa7, 0x29, 0x00, 0x00] {
        return None;
    }
    at += 4;
    let store = |at: usize| -> Option<u32> {
        let code = text.get(at..at + 6)?;
        if code[..2] != [0xe3, 0x20] || code[5] != 0x24 {
            return None;
        }
        rxy_home(code)
    };
    for i in homes..total {
        if store(at)? != i {
            return None;
        }
        at += 6;
    }
    let mut written = HashSet::new();
    let mut sources = HashSet::new();
    while text.get(at..at + 2)? != [0xc0, 0xf4] {
        let code = text.get(at..at + 6)?;
        if code[0] != 0xe3 || code[1] & 0x0f != 0 || code[5] != 0x04 {
            return None;
        }
        let reg = code[1] >> 4;
        let src = rxy_home(code)?;
        if src >= homes || !sources.insert(src) {
            return None;
        }
        at += 6;
        let dst = if reg == 2 {
            let spill = store(at)?;
            if spill < homes || spill >= total {
                return None;
            }
            at += 6;
            16 + spill
        } else {
            if S390X_ROOT_MASK & (1 << reg) == 0 {
                return None;
            }
            u32::from(reg)
        };
        if !written.insert(dst) {
            return None;
        }
    }
    let landing = states
        .iter()
        .find(|s| s.operation == operation && s.phase == Phase::Before)?
        .pc;
    let field = at as u32 + 2;
    let mut local = patches.iter().filter(|(p, _)| *p >= pc && *p <= field);
    if !matches!(local.next(), Some((p, Destination::Local(t))) if *p == field && *t == landing && landing < pc)
        || local.next().is_some()
    {
        return None;
    }
    Some(crate::osr::Entry {
        operation,
        pc,
        depth,
        homes,
        imports: written.len(),
    })
}

struct S390x<'a> {
    text: &'a [u8],
    size: u32,
    /// The mapped return and the slot field end of each sampled call.
    sampled_calls: Vec<(u32, u32)>,
}

impl S390x<'_> {
    /// LAY R15,-SIZE(R11): a call that passed stack words restores SP
    /// from FP before testing the status.
    fn status_end(&self, pc: usize) -> Option<usize> {
        let tail = self.text.get(pc..)?;
        let restore = lay(self.size);
        let cleanup = if tail.starts_with(&restore) {
            restore.len()
        } else {
            0
        };
        tail.get(cleanup..)?
            .starts_with(&CALL_STATUS)
            .then_some(pc + cleanup + CALL_STATUS.len() + 4)
    }

    /// The entry's argument counts and the fields of its count branches.
    /// The walker relies on the exact link sequence and frame size. Both
    /// precede the full count check and any access to incoming words.
    fn entry(&self, h: &Header) -> Result<(RangeInclusive<u32>, Vec<u32>), LoadError> {
        let text = self.text;
        if !text.starts_with(&LINK)
            || text.get(20..22) != Some(&[0xc2, 0xf8])
            || text.get(22..26) != Some((-(h.size as i32)).to_be_bytes().as_slice())
        {
            return Err(LoadError::Format);
        }
        if h.ranged {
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
            Ok((h.ranged_arity(min, max)?, vec![34, 46]))
        } else {
            // CGHI or CGFI R0, then BRCL 7.
            let (arity, field) = match text.get(26..) {
                Some([0xa7, 0x0f, a, b, 0xc0, 0x74, ..]) => (
                    u32::try_from(i16::from_be_bytes([*a, *b])).map_err(|_| LoadError::Format)?,
                    32,
                ),
                Some([0xc2, 0x0c, a, b, c, d, 0xc0, 0x74, ..]) => {
                    (u32::from_be_bytes([*a, *b, *c, *d]), 34)
                }
                _ => return Err(LoadError::Format),
            };
            Ok((h.fixed_arity(arity)?, vec![field]))
        }
    }
}

impl Isa for S390x<'_> {
    const TARGET: Target = Target::LinuxS390x;
    const ALIGN: u32 = 2;
    // LAY takes a signed 20-bit displacement.
    const FRAME_LIMIT: u32 = 0x8_0000;
    const POLL_STATUS: u32 = POLL_STATUS.len() as u32;
    const POLL_LANDING: u32 = POLL_LANDING;
    // The far BRCL's field.
    const EXIT_TAIL: u32 = 4;
    const CHECKPOINT_RETURN: u32 = CHECKPOINT_RETURN;
    // BRCL 8,landing, then BRCL 8,transfer and BRCL 4,landing.
    const CHECKPOINT_SKIP: u32 = 12;
    const CHECKPOINT_TRANSFER: u32 = 12;
    const CHECKPOINT_CONTINUE: u32 = 18;

    fn exit_span(ranged: bool) -> u32 {
        exit_span(ranged)
    }

    fn result_start(&self, ret: u32) -> Option<u32> {
        self.status_end(ret as usize).map(|start| start as u32)
    }

    fn forwards(&self, start: u32) -> bool {
        let start = start as usize;
        self.text.get(start..start + RETURN.len()) == Some(&RETURN)
    }

    fn poll_branches(&self, ret: u32) -> [u32; 2] {
        [ret + POLL_STATUS.len() as u32; 2]
    }

    fn symbol_dispatch(&self, patches: &[(u32, Destination)], start: u32, call: u32) -> Option<()> {
        symbol_dispatch(self.text, patches, start, call, self.size)
    }

    // A direct site set the count in R0 just before the slot load.
    fn result(
        &self,
        call: u32,
        start: u32,
        pc: u32,
        homes: u32,
    ) -> Option<(bool, Option<(u32, u32)>)> {
        let text = self.text;
        let result = text.get(start as usize..pc as usize)?;
        let packet = packet_capture(result);
        if !(packet || home_store(result, homes)) {
            return None;
        }
        // A sampled call has its profile site between the slot load and
        // the call. Find the count before the slot load.
        let slot_end = self
            .sampled_calls
            .iter()
            .find(|&&(pc, _)| pc == call)
            .map_or(call as usize - CALL.len(), |&(_, end)| end as usize);
        let load = slot_end - 6;
        let direct = match text.get(load.wrapping_sub(4)..load) {
            Some([0xa7, 0x09, a, b]) => Some((
                call - CALL.len() as u32,
                u32::from(u16::from_be_bytes([*a, *b])),
            )),
            _ => None,
        };
        Some((packet, direct))
    }

    fn osr_source(&self, operation: u32, pc: u32, homes: u32) -> Result<Entry, LoadError> {
        osr_source(operation, pc, homes, self.text)
    }

    fn osr_target(
        &self,
        operation: u32,
        pc: u32,
        total: u32,
        ranged: bool,
        patches: &[(u32, Destination)],
        states: &[Resume],
    ) -> Option<Entry> {
        osr_target(operation, pc, total, ranged, self.text, patches, states)
    }

    // A guard's exit can lie after every resume state, out of the hot
    // path. Each conditional branch into it must then come from the Before
    // interval of the operation it resumes, and must reach the exit before
    // its first instruction. Repairs, home moves and the miss log that
    // precede the exit contain no relocations.
    fn cold_exits(
        &self,
        patches: &[(u32, Destination)],
        resumes: &[Resume],
        ranged: bool,
    ) -> Result<HashSet<u32>, LoadError> {
        let text = self.text;
        let mut cold = HashSet::new();
        let last_state = resumes.last().map_or(u32::MAX, |r| r.pc);
        for (pos, dest) in patches {
            let Destination::Local(target) = dest else {
                continue;
            };
            if *target <= last_state {
                continue;
            }
            let next = patches.partition_point(|(at, _)| at < target);
            let Some((jump, Destination::Resume(op, phase, Some(_)))) = patches.get(next) else {
                continue;
            };
            // An unrelated tail before the exit ends in BR R14. A target
            // inside the exit is rejected below.
            if text
                .get(*target as usize..*jump as usize - 2)
                .is_some_and(returns_between)
            {
                continue;
            }
            let at = *pos as usize;
            let conditional = match text[at - 2..at] {
                // A clone's own cold exit joins the original after its moves.
                [0xc0, 0xf4] if *pos > last_state => continue,
                [0xc0, m] => m & 0xf == 4 && !matches!(m >> 4, 0 | 15),
                _ => false,
            };
            let i = resumes.partition_point(|r| r.pc + 2 <= *pos);
            if i == 0
                || !conditional
                || *phase != Phase::Before
                || resumes[i - 1].phase != Phase::Before
                || resumes[i - 1].operation != *op
                || resumes.get(i).is_some_and(|r| r.pc < pos + 4)
                || jump - target < exit_span(ranged)
            {
                return Err(LoadError::Resume);
            }
            cold.insert(*jump);
        }
        Ok(cold)
    }
}

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut envelope = risc::envelope::<S390x>(bytes)?;
    let text = envelope.text;
    let mut isa = S390x {
        text,
        size: envelope.header.size,
        sampled_calls: Vec::new(),
    };
    let (arity, arity_fields) = isa.entry(&envelope.header)?;
    let Header {
        homes, ranged, len, ..
    } = envelope.header;
    let mut sampled_calls = Vec::new();
    let mut fx = Fixups::default();
    for _ in 0..envelope.fixes {
        let (pos, kind, value, expected) = fx.next(&mut envelope.r, len, 2)?;
        let end = pos + 4;
        if text[pos as usize..end as usize] != [0; 4] {
            return Err(LoadError::Fixup);
        }
        // The opcode and register byte of the RIL instruction, and what
        // follows it.
        let before = &text[..pos as usize];
        let after = &text[end as usize..];
        let from = |at: u32| text.get(at as usize..).unwrap_or(&[]);
        let local = value < len && value.is_multiple_of(2);
        let destination = match kind {
            fixup::LOCAL if local && relative_branch(text, pos as usize) => {
                Destination::Local(value)
            }
            fixup::SYMBOL | fixup::STRING | fixup::LITERAL
                if root_load(text, pos as usize, homes) =>
            {
                super::root(kind, value)
            }
            // A sampled call profiles the loaded callable, then calls it.
            PROFILE_SLOT
                if before.ends_with(&[0xc4, 0x18])
                    && from(end + PROFILE_SITE).starts_with(&CALL)
                    && isa
                        .status_end((end + PROFILE_SITE) as usize + CALL.len())
                        .is_some() =>
            {
                let pc = end + PROFILE_SITE + CALL.len() as u32;
                sampled_calls.push((pc, end));
                fx.required = Some((end + 2, PROFILE_CALL));
                fx.sites.push((pc, Site::Return));
                Destination::Slot(value)
            }
            PROFILE_ENTRY | PROFILE_BACKEDGE | PROFILE_CALL | PROFILE_BRANCH | PROFILE_TAGS
            | PROFILE_LAYOUT | PROFILE_TRIPS
                if before.ends_with(&[0xc0, 0x80]) =>
            {
                let shaped = |sampled| profile_site(after, sampled);
                fx.profile(pos, kind, value, shaped, 4 + PROFILE_SAMPLE_FIELD)?
            }
            PROFILE_SAMPLE if local => Destination::Local(value),
            // A named call loads the callable from its slot into R1 and
            // calls the entry it holds.
            fixup::CALL_SLOT
                if before.ends_with(&[0xc4, 0x18])
                    && after.starts_with(&CALL)
                    && isa.status_end(end as usize + CALL.len()).is_some() =>
            {
                fx.sites.push((end + CALL.len() as u32, Site::Return));
                Destination::Slot(value)
            }
            // A function object loads into R2 and goes straight to a home.
            FUNCTION_SLOT
                if before.ends_with(&[0xc4, 0x28])
                    && after.get(..6).is_some_and(|store| home_store(store, homes)) =>
            {
                Destination::Slot(value)
            }
            // A computed call tests the callable it loaded into R1. A miss
            // resolves a symbol designator in the fallback stub.
            INVOKE_GUARD
                if local
                    && invoke_guard(before, homes)
                    && after.starts_with(&CALL)
                    && isa.status_end(end as usize + CALL.len()).is_some() =>
            {
                fx.sites.push((end + CALL.len() as u32, Site::Return));
                fx.symbol_calls.push((value, end));
                Destination::Local(value)
            }
            // poll(exec, fp, pc) receives the exact mapped return address.
            fixup::POLL_RETURN
                if before.ends_with(&[0xc0, 0x40])
                    && value == end + POLL_CALL.len() as u32
                    && after.starts_with(&POLL_CALL)
                    && from(value).starts_with(&POLL_STATUS) =>
            {
                fx.sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // Specialized exits restore canonical homes, count the
            // deoptimization and resume the pinned T1 body.
            fixup::DEOPT if deopt_exit(text, pos as usize) => {
                Destination::Resume(value, Phase::Before, None)
            }
            // A checkpoint probe passes the exact mapped return.
            fixup::CHECKPOINT_BEFORE | fixup::CHECKPOINT_AFTER_CALL
                if before.ends_with(&[0xc0, 0x40])
                    && value == end + POLL_CALL.len() as u32
                    && checkpoint_block(text, value) =>
            {
                fx.checkpoint(kind, value, CHECKPOINT_LANDING)
            }
            EXIT_BEFORE | EXIT_AFTER_CALL | EXIT_AFTER_POLL => {
                let extent = exit_extent(text, pos as usize, ranged, homes)?;
                Destination::Resume(value, risc::exit_phase(kind), Some(extent))
            }
            // An inline guard is a slot load immediately followed by the
            // comparison with the pinned expected callable.
            fixup::GUARD_SLOT
                if before.ends_with(&[0xc4, 0x88]) && after.starts_with(&[0xc6, 0x88]) =>
            {
                fx.required = Some((end + 2, fixup::GUARD_EXPECTED));
                Destination::Slot(value)
            }
            fixup::GUARD_EXPECTED
                if expected
                    && before.ends_with(&[0xc6, 0x88])
                    && after.starts_with(&[0xc0, 0x74]) =>
            {
                fx.expected(value)?
            }
            _ => return Err(LoadError::Fixup),
        };
        fx.patches.push((pos, destination));
    }
    isa.sampled_calls = sampled_calls;
    risc::finish(&isa, envelope, arity, &arity_fields, fx)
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

    /// A computed call of the callable in home 0, with the symbol
    /// fallback and both cold exits exactly as the T1 emitter lays them
    /// out. Returns the text, fixups, states, return PC and stub start.
    fn invoked() -> (Vec<u8>, Records, Records, u32, u32) {
        let mut t = body();
        t.truncate(36);
        let before = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 2]); // LGHI R0,2
        t.extend_from_slice(&rxy(0xe304, 1, 11, -8)); // LG R1,-8(R11)
        t.extend_from_slice(&[0xa7, 0x89, 0, TAG_MASK as u8, 0xb9, 0x80, 0, 0x81]);
        t.extend_from_slice(&[0xa7, 0x8f, 0, CALLABLE_TAG as u8, 0xc0, 0x74]);
        let guard = t.len() as u32;
        t.extend_from_slice(&[0; 4]);
        let entry = t.len() as u32;
        t.extend_from_slice(&CALL);
        let ret = t.len() as u32;
        t.extend_from_slice(&CALL_STATUS);
        let status = t.len() as u32;
        t.extend_from_slice(&[0; 4]);
        t.extend_from_slice(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x24]); // STG R2,-8(R11)
        let landing = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 1, 0x07, 0xfe]);
        let stub = t.len() as u32;
        let mut branches = Vec::new();
        let mut branch = |t: &mut Vec<u8>, code: &[u8], mask: u8| {
            t.extend_from_slice(code);
            t.extend_from_slice(&[0xc0, (mask << 4) | 4]);
            branches.push(t.len() as u32);
            t.extend_from_slice(&[0; 4]);
        };
        branch(&mut t, &rxy(0xe321, 1, 13, EXEC_NIL as i32), 8);
        branch(&mut t, &[0xa7, 0x8f, 0, HEAP_TAG as u8], 7);
        let layout = [
            &rxy(0xe316, 8, 1, 4 - HEAP_TAG as i32)[..],
            &[0xc2, 0x8f],
            &SYMBOL_LAYOUT.to_be_bytes(),
        ]
        .concat();
        branch(&mut t, &layout, 7);
        let link = rxy(0xe304, 1, 1, (SYMBOL_LINK_OFFSET - HEAP_TAG) as i32);
        branch(&mut t, &[&link[..], &[0xb9, 0x02, 0, 0x11]].concat(), 8);
        branch(
            &mut t,
            &[&rxy(0xe304, 1, 1, 0)[..], &[0xb9, 0x02, 0, 0x11]].concat(),
            8,
        );
        branch(&mut t, &[], 15);
        let undefined = t.len() as u32;
        t.extend_from_slice(&lay(32));
        t.extend_from_slice(&rxy(0xe304, 2, 13, EXEC_UNDEFINED_FUNCTION as i32));
        t.extend_from_slice(&rxy(0xe324, 2, 13, EXEC_PENDING as i32));
        branch(&mut t, &[], 15);
        let invalid = t.len() as u32;
        t.extend_from_slice(&lay(32));
        branch(&mut t, &[], 15);
        let targets = [
            undefined, invalid, invalid, undefined, undefined, entry, landing, landing,
        ];
        let mut fixups = vec![
            [32, 0, landing],
            [guard, INVOKE_GUARD, stub],
            [status, 0, landing],
        ];
        fixups.extend(branches.iter().zip(targets).map(|(&pos, to)| [pos, 0, to]));
        (t, fixups, vec![[1, 0, before], [1, 1, landing]], ret, stub)
    }

    #[test]
    fn computed_calls_resolve_symbols_in_their_fallback() {
        let (text, fixups, states, ret, stub) = invoked();
        let ok = called_object(&text, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.returns, [ret]);
        assert!(matches!(v.patches[1].1, Destination::Local(s) if s == stub));
        let guard = fixups[1][0] as usize;
        // The guard's tag, its home load and the stub's symbol layout.
        for (at, byte) in [
            (guard - 3, HEAP_TAG as u8),
            (guard - 19, 0x20),
            (stub as usize + 12 + 10 + 6 + 5, SYMBOL_LAYOUT as u8 ^ 1),
        ] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&called_object(&bad, &fixups, &states, ret)).is_err());
        }
        // A fallback must rejoin the original call and keep two exits.
        for (index, value) in [(8, fixups[1][0] + 4 + 2), (4, fixups[3][2])] {
            let mut bad = fixups.clone();
            bad[index][2] = value;
            assert!(verify(&called_object(&text, &bad, &states, ret)).is_err());
        }
        // The unbound exit must restore the fixed frame before failing.
        let mut bad = text.clone();
        bad[fixups[3][2] as usize + 3] ^= 8;
        assert!(verify(&called_object(&bad, &fixups, &states, ret)).is_err());
    }

    #[test]
    fn function_objects_load_into_a_home() {
        let (mut text, mut fixups, states, ret) = called();
        // Replace LGHI R0,2 and the LGRL R1 call slot with a function
        // object load stored to home 1, keeping every later offset.
        let slot = fixups[1][0] as usize;
        let at = slot - 6;
        text.splice(
            at..slot + 4,
            [0xc4, 0x28, 0, 0, 0, 0, 0xe3, 0x20, 0xbf, 0xf0, 0xff, 0x24],
        );
        text.splice(at + 12..at + 12, [0xa7, 0x09, 0, 2, 0xc4, 0x18, 0, 0, 0, 0]);
        let shift = 12;
        fixups[1][0] = (at + 12 + 6) as u32;
        fixups[2][0] += shift;
        fixups.insert(1, [at as u32 + 2, FUNCTION_SLOT, 9]);
        let mut states = states;
        let ret = ret + shift;
        for state in &mut states {
            state[2] += if state[2] > at as u32 { shift } else { 0 };
        }
        for fixup in &mut fixups {
            fixup[2] += if fixup[1] == 0 && fixup[2] > at as u32 {
                shift
            } else {
                0
            };
        }
        let ok = called_object(&text, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert!(matches!(v.patches[1].1, Destination::Slot(9)));
        // Only a home store may consume the loaded function.
        text[at + 7] = 0x30;
        assert!(verify(&called_object(&text, &fixups, &states, ret)).is_err());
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
    fn cold_exits_belong_to_their_guards() {
        // Operation 1 guards and falls through to operation 2, which
        // returns. The exit for 1 follows the last state.
        let mut t = body();
        t.truncate(36);
        t.extend_from_slice(&[0xa7, 0x21, 0, 1, 0xc0, 0x74, 0, 0, 0, 0]); // TMLL R2,1; BRCL 7
        t.extend_from_slice(&[0xa7, 0x09, 0, 0, 0x07, 0xfe]);
        let exit = t.len() as u32;
        t.extend_from_slice(&[0xe3, 0xf0, 0xbf, 0xe0, 0xff, 0x71]); // LAY R15,-32(R11)
        let d = EXEC_DEOPTS;
        let (hi, lo) = (0xd0 | (d >> 8 & 0xf) as u8, d as u8);
        t.extend_from_slice(&[0xeb, 0x01, hi, lo, 0x00, 0x7a, 0x41, 0x80, hi, lo]);
        t.extend_from_slice(&[0xc0, 0x21, 0, 0, 0, 3, 0xc0, 0xf4, 0, 0, 0, 0]); // LGFI R2,3
        let field = t.len() as u32 - 4;
        t.extend_from_slice(&[0x07, 0xfe]);
        let fixups = |op| [[32, 0, 46], [42, 0, exit], [field, EXIT_BEFORE, op]];
        let states = [[1, 0, 36], [2, 0, 46]];
        let ok = object(&t, &fixups(1), &states);
        assert_eq!(verify(&ok).unwrap().frame_exits(), 1);
        // An exit for another operation, a guard outside its operation's
        // interval, an unconditional branch and a branch into the exit.
        assert!(verify(&object(&t, &fixups(2), &states)).is_err());
        assert!(verify(&object(&t, &fixups(1), &[[1, 0, 36], [2, 0, 40]])).is_err());
        let mut bad = t.clone();
        bad[41] = 0xf4;
        assert!(verify(&object(&bad, &fixups(1), &states)).is_err());
        let inside = [[32, 0, 46], [42, 0, exit + 6], [field, EXIT_BEFORE, 1]];
        assert!(verify(&object(&t, &inside, &states)).is_err());
        // A branch to the exit's own field.
        let into = [[32, 0, 46], [42, 0, field], [field, EXIT_BEFORE, 1]];
        assert!(matches!(
            verify(&object(&t, &into, &states)),
            Err(LoadError::Resume)
        ));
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
    fn checkpoints_land_beyond_their_branch() {
        let mut t = body();
        t.truncate(36);
        let start = t.len() as u32;
        let d = EXEC_CHECKPOINT;
        t.extend_from_slice(&[0xe3, 0x10, 0xd0 | (d >> 8 & 0xf) as u8, d as u8, 0x00, 0x04]);
        t.extend_from_slice(&[0xb9, 0x02, 0x00, 0x11, 0xc0, 0x84, 0, 0, 0, 0]);
        t.extend_from_slice(&[0xb9, 0x04, 0x00, 0x2d, 0xb9, 0x04, 0x00, 0x3b]);
        t.extend_from_slice(&[0xc0, 0x40, 0, 0, 0, 0]);
        t.extend_from_slice(&POLL_CALL);
        t.extend_from_slice(&[0xa7, 0xfb, 0x00, 0xa0, 0xc2, 0x2e, 0, 0, 0, 1]);
        t.extend_from_slice(&[0xc0, 0x84, 0, 0, 0, 0, 0xc0, 0x44, 0, 0, 0, 0, 0x07, 0xf2]);
        let landing = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 0, 0x07, 0xfe]);
        let ret = start + CHECKPOINT_RETURN;
        let fixups = vec![
            [32, 0, landing],
            [start + 12, 0, landing],
            [start + 26, 7, ret],
            [start + 48, 0, landing + 4],
            [start + 54, 0, landing],
        ];
        let states = [[5, 0, start]];
        let ok = polled_object(&t, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.checkpoints.len(), 1);
        assert_eq!(v.metadata.checkpoints[0].operation, 5);
        assert_eq!(v.metadata.checkpoints[0].landing, landing);
        let mut bad = t.clone();
        bad[start as usize + 3] ^= 8; // another execution field
        assert!(verify(&polled_object(&bad, &fixups, &states, ret)).is_err());
        let mut skip = fixups.clone();
        skip[4][2] = landing + 4; // second skip misses the landing
        assert!(verify(&polled_object(&t, &skip, &states, ret)).is_err());
        assert!(verify(&polled_object(&t, &fixups, &[[5, 0, start - 2]], ret)).is_err());
    }

    #[test]
    fn sampled_profile_sites_call_their_stub() {
        let mut t = body();
        t.truncate(36);
        t.extend_from_slice(&[0xc0, 0x80, 0, 0, 0, 0]); // LARL R8,site
        t.extend_from_slice(&[0x58, 0x90, 0x80, 0x00, 0xc2, 0x9f, 0xff, 0xff, 0xff, 0xff]);
        t.extend_from_slice(&[
            0xa7, 0x84, 0x00, 13, 0xa7, 0x9a, 0x00, 0x01, 0x50, 0x90, 0x80, 0x00,
        ]);
        t.extend_from_slice(&[0x55, 0x90, 0x80, 0x04, 0xa7, 0x44, 0x00, 0x05]);
        t.extend_from_slice(&[0xc0, 0xe5, 0, 0, 0, 0]); // BRASL R14,stub
        let stub = t.len() as u32;
        t.extend_from_slice(&[0x07, 0xfe]);
        let fixups = vec![
            [32, 0, stub],
            [38, PROFILE_BRANCH, 1],
            [38 + 4 + PROFILE_SAMPLE_FIELD, PROFILE_SAMPLE, stub],
        ];
        let states = [[1, 0, 36]];
        let ok = object(&t, &fixups, &states);
        let v = verify(&ok).unwrap();
        assert!(matches!(
            v.patches[1].1,
            Destination::Profile {
                kind: PROFILE_BRANCH,
                operation: 1
            }
        ));
        let mut bad = t.clone();
        bad[55] = 6; // the saturation skip of an unsampled site
        assert!(verify(&object(&bad, &fixups, &states)).is_err());
        assert!(verify(&object(&t, &fixups[..2], &states)).is_err());
        assert!(verify(&object(&t, &fixups, &[[2, 0, 36]])).is_err());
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

    #[test]
    fn arity_and_status_branches_are_local() {
        assert!(matches!(
            verify(&object(&body(), &[], &[[1, 0, 36]])),
            Err(LoadError::Fixup)
        ));
        let mut ranged = object(&ranged_body(), &[[34, 0, 56]], &[[1, 0, 56]]);
        ranged[40..44].copy_from_slice(&(3u32 | 0x8000_0000).to_le_bytes());
        assert!(matches!(verify(&ranged), Err(LoadError::Fixup)));
        // A call's status branch, and a poll's with or without its
        // AfterPoll landing.
        let (text, fixups, states, ret) = called();
        let unpatched: Records = fixups.iter().copied().filter(|f| f[0] != ret + 6).collect();
        let bytes = called_object(&text, &unpatched, &states[..1], ret);
        assert!(matches!(verify(&bytes), Err(LoadError::Fixup)));
        let (text, fixups, states) = polled();
        let ret = fixups[2][2];
        let unpatched: Records = fixups
            .iter()
            .copied()
            .filter(|f| f[0] != ret + 10)
            .collect();
        for states in [&states[..], &states[..1]] {
            let bytes = polled_object(&text, &unpatched, states, ret);
            assert!(matches!(verify(&bytes), Err(LoadError::Fixup)));
        }
    }

    #[test]
    fn home_stores_stay_within_the_homes() {
        // STG R2,-32(R11) is home 3 of three.
        let beyond = [0xbf, 0xe0, 0xff];
        let (mut text, fixups, states, ret) = called();
        let store = ret as usize + CALL_STATUS.len() + 4;
        text[store + 2..store + 5].copy_from_slice(&beyond);
        let bytes = called_object(&text, &fixups, &states, ret);
        assert!(matches!(verify(&bytes), Err(LoadError::Resume)));
        let mut text = body();
        text.truncate(36);
        let load = text.len() as u32 + 2;
        text.extend_from_slice(&[0xc4, 0x28, 0, 0, 0, 0, 0xe3, 0x20, 0xbf, 0xe0, 0xff, 0x24]);
        text.extend_from_slice(&[0x07, 0xfe]);
        for kind in [fixup::SYMBOL, FUNCTION_SLOT] {
            let bytes = object(&text, &[[32, 0, 36], [load, kind, 7]], &[[1, 0, 36]]);
            assert!(matches!(verify(&bytes), Err(LoadError::Fixup)));
        }
    }

    #[test]
    fn short_or_misplaced_fields_are_rejected() {
        // A sampled slot load whose site would run past the text.
        let mut text = body();
        text.truncate(36);
        let slot = text.len() as u32 + 2;
        text.extend_from_slice(&[0xc4, 0x18, 0, 0, 0, 0, 0x07, 0xfe]);
        let fixups = [[32, 0, 36], [slot, PROFILE_SLOT, 1]];
        assert!(matches!(
            verify(&object(&text, &fixups, &[[1, 0, 36]])),
            Err(LoadError::Fixup)
        ));
        // A root load into a home, one byte off the instruction grid.
        let mut text = body();
        text.truncate(36);
        text.extend_from_slice(&[0x07, 0xc4, 0x28, 0, 0, 0, 0]);
        text.extend_from_slice(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x24, 0x07, 0xfe, 0]);
        let fixups = [[32, 0, 36], [39, fixup::SYMBOL, 1]];
        assert!(matches!(
            verify(&object(&text, &fixups, &[[1, 0, 36]])),
            Err(LoadError::Fixup)
        ));
    }
}
