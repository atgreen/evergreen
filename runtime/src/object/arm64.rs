// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux AArch64 template subset in the EGC1 envelope. The text holds
//! little-endian A64 words. A fixup names a whole instruction word whose
//! immediate field is still zero. Anything outside the accepted subset
//! is rejected, never guessed.
use super::{Checkpoint, Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::HashSet;

/// STP X29,X30,[SP,#-16]!; MOV X29,SP.
const LINK: [u32; 2] = [0xa9bf7bfd, 0x910003fd];
/// SUB SP,SP,X16,UXTX #4 after MOVZ X16,#(SIZE/16).
const RESERVE: u32 = 0xcb3073ff;
/// SUB SP,X29,X16,UXTX #4 after MOVZ X16,#(SIZE/16).
const RESTORE: u32 = 0xcb3073bf;
/// LDUR X9,[X7,#(ENTRY-CALLABLE)]; BLR X9. The mapped return follows.
const CALL: [u32; 2] = [
    0xf8400000 | (((ENTRY_OFFSET - CALLABLE_TAG) & 0x1ff) << 12) | (7 << 5) | 9,
    0xd63f0120,
];
/// The normal epilogue, which a forwarding call reaches with the
/// callee's results and count untouched.
const RETURN: [u32; 4] = [0xd2800008, 0x910003bf, 0xa8c17bfd, 0xd65f03c0];
/// MOV X0,X28; MOV X1,X29 before ADR X2,return; BLR X16.
const POLL_ARGS: [u32; 2] = [0xaa1c03e0, 0xaa1d03e1];
const BLR_X16: u32 = 0xd63f0200;
/// capture(exec, a, b, n, c): MOV X4,X2; MOV X3,X6; MOV X2,X1; MOV X1,X0;
/// MOV X0,X28; then the helper call through X16.
const CAPTURE: [u32; 7] = [
    0xaa0203e4,
    0xaa0603e3,
    0xaa0103e2,
    0xaa0003e1,
    0xaa1c03e0,
    ldr(16, 28, EXEC_CAPTURE),
    BLR_X16,
];

/// LDR Xt,[Xn,#offset] with a scaled unsigned offset.
const fn ldr(rt: u32, rn: u32, offset: u32) -> u32 {
    0xf9400000 | ((offset / 8) << 10) | (rn << 5) | rt
}

/// STR Xt,[Xn,#offset] with a scaled unsigned offset.
const fn str(rt: u32, rn: u32, offset: u32) -> u32 {
    0xf9000000 | ((offset / 8) << 10) | (rn << 5) | rt
}

/// Count a deoptimization: LDR X16; ADD X16,X16,#1; STR X16.
const DEOPT: [u32; 3] = [
    ldr(16, 28, EXEC_DEOPTS),
    0x91000610,
    str(16, 28, EXEC_DEOPTS),
];
/// LDR X17,[SP] and STR X17,[SP] carry a ranged frame's raw count.
const COUNT_LOAD: u32 = 0xf94003f1;
const COUNT_STORE: u32 = 0xf90003f1;
/// ADD X16,X16,#lo12 and BR X16 after the ADRP of a far branch.
const FAR_BRANCH: [u32; 2] = [0x91000210, 0xd61f0200];

/// A frame exit from assigned T2 restores the T1 frame, counts the
/// deoptimization and names the restored home count before branching
/// to the pinned T1 resume: [LDR X17,[SP]] MOVZ X16,#SIZE/16; SUB
/// SP,X29,X16,UXTX#4 [STR X17,[SP]] DEOPT; MOVZ X0,#HOMES; ADRP X16;
/// ADD X16; BR X16. A ranged entry moves its raw count with the
/// bracketed instructions. Returns the tagged extent in bytes.
fn exit_extent(code: &[u32], at: usize, ranged: bool, homes: u32) -> Result<u32, LoadError> {
    let span = exit_span(ranged);
    let start = at.checked_sub(span).ok_or(LoadError::Resume)?;
    let seq = &code[start..at];
    if code[at] != 0x90000010 || code.get(at + 1..at + 3) != Some(&FAR_BRANCH) {
        return Err(LoadError::Resume);
    }
    let (frame, deopt) = if ranged {
        if seq[0] != COUNT_LOAD || seq[3] != COUNT_STORE {
            return Err(LoadError::Resume);
        }
        (&seq[1..3], &seq[4..7])
    } else {
        (&seq[..2], &seq[2..5])
    };
    // MOVZ X0,#HOMES with no shift.
    let marker = seq[span - 1];
    if marker & 0xffe0_001f != 0xd280_0000 {
        return Err(LoadError::Resume);
    }
    let count = (marker >> 5) & 0xffff;
    let size = ((count + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT);
    if count > homes || frame != [movz(16, size / 16), RESTORE] || deopt != DEOPT {
        return Err(LoadError::Resume);
    }
    Ok(count * WORD)
}

/// After ADRP X16,site: ADD X16,X16,#lo12; LDR W17,[X16]; CMN W17,#1;
/// B.EQ over the update; ADD W17,W17,#1; STR W17,[X16]. A sampled site
/// continues with LDR W9,[X16,#4]; CMP W17,W9; B.LO over the call and
/// BL to its stub.
fn profile_site(tail: &[u32], sampled: bool) -> bool {
    let skip = if sampled { 0x540000e0 } else { 0x54000060 };
    tail.starts_with(&[
        0x91000210, 0xb9400211, 0x3100063f, skip, 0x11000631, 0xb9000211,
    ]) && (!sampled || tail.get(6..10) == Some(&[0xb9400609, 0x6b09023f, 0x54000043, 0x94000000]))
}
/// Words in a sampled site, ADRP included.
const PROFILE_SITE: usize = 11;

/// Checkpoint block, from its start to the mapped return and from the
/// return to the landing beyond the indirect branch:
/// LDR X16,checkpoint; CBZ X16,landing; MOV X0,X28; MOV X1,X29;
/// ADR X2,return; BLR X16; return: CMP X0,#1; B.EQ transfer;
/// B.LO landing; BR X0; landing:
const CHECKPOINT_RETURN: u32 = 24;
const CHECKPOINT_LANDING: u32 = 16;

/// The block around the ADR at AT.
fn checkpoint_block(code: &[u32], at: usize) -> bool {
    at >= 4
        && code[at - 4] == ldr(16, 28, EXEC_CHECKPOINT)
        && poll_skip(code[at - 3])
        && code[at - 2..at] == POLL_ARGS
        && code.get(at + 1..at + 6)
            == Some(&[BLR_X16, 0xf100041f, 0x54000000, 0x54000003, 0xd61f0000])
}

/// MOVZ Xd,#imm16 with no shift: its immediate.
fn movz_value(insn: u32, rd: u32) -> Option<u32> {
    (insn & 0xffe0_001f == 0xd280_0000 | rd).then_some((insn >> 5) & 0xffff)
}

/// A T1 loop header leaves its depth in X9 at the checkpoint landing.
fn osr_source(
    operation: u32,
    pc: u32,
    homes: u32,
    code: &[u32],
) -> Result<crate::osr::Entry, LoadError> {
    let at = ((pc + CHECKPOINT_RETURN + CHECKPOINT_LANDING) / 4) as usize;
    let depth = code
        .get(at)
        .and_then(|&w| movz_value(w, 9))
        .ok_or(LoadError::Resume)?;
    Ok(crate::osr::Entry {
        operation,
        pc,
        homes,
        depth,
        imports: 0,
    })
}

/// A load of a home into any register: the register, home and length.
fn home_load(code: &[u32], homes: u32) -> Option<(u32, u32, usize)> {
    let first = *code.first()?;
    let reg = if first & 0xff80_001f == 0x9280_0011 {
        *code.get(1)? & 31
    } else {
        first & 31
    };
    home_access(code, homes, true, reg).map(|(home, n)| (reg, home, n))
}

/// The no-safepoint import stub of an assigned body: MOVZ X0,HOMES;
/// MOVZ X9,DEPTH; the frame resize to TOTAL homes; one XZR store per
/// spill slot in order; loads from distinct canonical homes into
/// distinct allocatable registers or, through X0, fresh spills; and B
/// to the header's Before landing.
fn osr_target(
    operation: u32,
    pc: u32,
    total: u32,
    ranged: bool,
    code: &[u32],
    patches: &[(u32, Destination)],
    states: &[Resume],
) -> Option<crate::osr::Entry> {
    let mut at = pc as usize / 4;
    let homes = movz_value(*code.get(at)?, 0)?;
    let depth = movz_value(*code.get(at + 1)?, 9)?;
    if homes > total {
        return None;
    }
    at += 2;
    let size = ((total + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT);
    let resize = [movz(16, size / 16), RESTORE];
    if ranged {
        if code.get(at..at + 4)? != [COUNT_LOAD, resize[0], resize[1], COUNT_STORE] {
            return None;
        }
        at += 4;
    } else {
        if code.get(at..at + 2)? != resize {
            return None;
        }
        at += 2;
    }
    for i in homes..total {
        let (home, n) = home_access(code.get(at..)?, total, false, 31)?;
        if home != i {
            return None;
        }
        at += n;
    }
    let mut written = HashSet::new();
    let mut sources = HashSet::new();
    while *code.get(at)? != 0x14000000 {
        let (reg, src, n) = home_load(code.get(at..)?, total)?;
        if src >= homes || !sources.insert(src) {
            return None;
        }
        at += n;
        let dst = if reg == 0 {
            let (spill, n) = home_access(code.get(at..)?, total, false, 0)?;
            if spill < homes {
                return None;
            }
            at += n;
            32 + spill
        } else {
            if ARM64_ROOT_MASK & (1 << reg) == 0 {
                return None;
            }
            reg
        };
        if !written.insert(dst) {
            return None;
        }
    }
    let landing = states
        .iter()
        .find(|s| s.operation == operation && s.phase == Phase::Before)?
        .pc;
    let field = 4 * at as u32;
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

/// Words from the start of a frame exit to its ADRP.
fn exit_span(ranged: bool) -> usize {
    if ranged { 8 } else { 6 }
}

/// MOVZ Xd,#imm16 with no shift.
const fn movz(rd: u32, imm: u32) -> u32 {
    0xd2800000 | (imm << 5) | rd
}

fn words(text: &[u8]) -> Vec<u32> {
    text.chunks_exact(4)
        .map(|w| u32::from_le_bytes(w.try_into().unwrap()))
        .collect()
}

/// B, B.cond, CBZ or CBNZ whose PC-relative field is zero.
pub(crate) fn relative_branch(insn: u32) -> bool {
    insn == 0x14000000
        || (insn & 0xff00_0010 == 0x5400_0000 && insn & 0x0f < 14 && insn & 0x00ff_ffe0 == 0)
        || (insn & 0xfe00_0000 == 0xb400_0000 && insn & 0x00ff_ffe0 == 0 && insn & 31 != 31)
}

/// CBZ X16 over a disabled poll.
fn poll_skip(insn: u32) -> bool {
    insn & 0xff00_001f == 0xb400_0010
}

/// ADR Xd with a zero immediate.
fn adr(insn: u32, rd: u32) -> bool {
    insn == 0x10000000 | rd
}

/// ADRP Xr with a zero immediate, then LDR Xr,[Xr,#0].
fn root_load(code: &[u32], at: usize, reg: u32) -> bool {
    code.get(at) == Some(&(0x90000000 | reg))
        && code.get(at + 1) == Some(&(0xf9400000 | (reg << 5) | reg))
}

/// A store of X0 to a home: STUR X0,[X29,#-8(H+1)], or MOVN X17 with
/// the negated offset and STR X0,[X29,X17]. Returns its length in words.
fn home_store(code: &[u32], homes: u32) -> Option<usize> {
    home_access(code, homes, false, 0).map(|(_, n)| n)
}

/// The home index and length of a load or store of REG on FP.
fn home_access(code: &[u32], homes: u32, load: bool, reg: u32) -> Option<(u32, usize)> {
    let first = *code.first()?;
    let (disp, len) = if first & 0xffe0_0c00 == if load { 0xf840_0000 } else { 0xf800_0000 }
        && (first >> 5) & 31 == 29
        && first & 31 == reg
    {
        (((first << 11) as i32) >> 23, 1)
    } else if first & 0xff80_001f == 0x9280_0011 && first & 0x0060_0000 == 0 {
        let op = if load { 0xf871_6ba0 } else { 0xf831_6ba0 };
        if *code.get(1)? != op | reg {
            return None;
        }
        (-(((first >> 5) & 0xffff) as i32) - 1, 2)
    } else {
        return None;
    };
    if disp >= 0 || disp % WORD as i32 != 0 {
        return None;
    }
    let home = (disp.unsigned_abs() / WORD).checked_sub(1)?;
    (home < homes).then_some((home, len))
}

/// The value a MOVZ or MOVN followed by MOVKs leaves in REG, and the
/// number of words.
fn constant(code: &[u32], reg: u32) -> Option<(u64, usize)> {
    let first = *code.first()?;
    if first & 31 != reg {
        return None;
    }
    let hw = (first >> 21) & 3;
    let imm = u64::from((first >> 5) & 0xffff) << (16 * hw);
    let mut value = match first & 0xff80_0000 {
        0xd280_0000 => imm,
        0x9280_0000 => !imm,
        _ => return None,
    };
    let mut n = 1;
    while let Some(&k) = code.get(n)
        && k & 0xff80_001f == 0xf280_0000 | reg
    {
        let shift = 16 * ((k >> 21) & 3);
        value = (value & !(0xffff << shift)) | (u64::from((k >> 5) & 0xffff) << shift);
        n += 1;
    }
    Some((value, n))
}

/// CMP X6 with an immediate or with a constant in X16. Returns the
/// value and the number of words.
fn count_compare(code: &[u32]) -> Option<(u64, usize)> {
    let first = *code.first()?;
    if first & 0xffc0_03ff == 0xf100_00df {
        return Some((u64::from((first >> 10) & 0xfff), 1));
    }
    let (value, n) = constant(code, 16)?;
    (code.get(n) == Some(&0xeb1000df)).then_some((value, n + 1))
}

/// Follow the local relocations in the symbol fallback. X7 holds the
/// designator and X9 its low tag. A successful lookup rejoins the
/// original call with X6 and X0-X5 intact.
fn symbol_dispatch(
    code: &[u32],
    patches: &[(u32, Destination)],
    start: u32,
    call: u32,
    size: u32,
) -> Option<()> {
    let mut pc = start as usize / 4;
    let local = |at: usize| -> Option<u32> {
        let i = patches
            .binary_search_by_key(&(at as u32 * 4), |(p, _)| *p)
            .ok()?;
        match patches[i].1 {
            Destination::Local(target) => Some(target),
            _ => None,
        }
    };
    fn expect(code: &[u32], pc: &mut usize, seq: &[u32]) -> Option<()> {
        (code.get(*pc..*pc + seq.len())? == seq).then(|| *pc += seq.len())
    }
    expect(code, &mut pc, &[ldr(16, 28, EXEC_NIL), 0xeb1000ff])?; // CMP X7,X16
    let undefined = local(pc).filter(|_| code[pc] == 0x54000000)?;
    pc += 1;
    expect(
        code,
        &mut pc,
        &[0xf1000000 | (HEAP_TAG << 10) | (9 << 5) | 31],
    )?;
    let invalid = local(pc).filter(|_| code[pc] == 0x54000001)?;
    pc += 1;
    expect(
        code,
        &mut pc,
        &[0xb8400000 | (((-(HEAP_TAG as i32)) as u32 & 0x1ff) << 12) | (7 << 5) | 9],
    )?;
    expect(
        code,
        &mut pc,
        &[0x7100001f | (SYMBOL_LAYOUT << 10) | (9 << 5)],
    )?;
    if local(pc).filter(|_| code[pc] == 0x54000001)? != invalid {
        return None;
    }
    pc += 1;
    expect(
        code,
        &mut pc,
        &[0xf8400000 | (((SYMBOL_LINK_OFFSET - HEAP_TAG) & 0x1ff) << 12) | (7 << 5) | 7],
    )?;
    if local(pc).filter(|_| code[pc] == 0xb4000007)? != undefined {
        return None;
    }
    pc += 1;
    expect(code, &mut pc, &[ldr(7, 7, 0)])?;
    if local(pc).filter(|_| code[pc] == 0xb4000007)? != undefined {
        return None;
    }
    pc += 1;
    if local(pc).filter(|_| code[pc] == 0x14000000)? != call {
        return None;
    }
    let restore = [movz(16, size / 16), RESTORE];
    for target in [undefined, invalid] {
        let cold = code.get(target as usize / 4..)?.strip_prefix(&restore)?;
        if target == undefined {
            cold.strip_prefix(&[ldr(0, 28, EXEC_UNDEFINED_FUNCTION)])?;
        } else {
            cold.strip_prefix(&[0x14000000])?;
        }
    }
    (undefined != invalid).then_some(())
}

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut r = Reader(bytes);
    if r.word()? != OBJECT_MAGIC {
        return Err(LoadError::Format);
    }
    let target = r.word()?;
    let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
    Target::LinuxArm64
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
    // Compact records and dense return masks are x86-64 only.
    if definition == 0
        || revision == 0
        || homes > HOME_LIMIT
        || incoming_words > STACK_ARGUMENT_LIMIT - 6
        || (incoming_words != 0 && incoming_words + 6 > homes)
        || states == 0
        || size != storage.next_multiple_of(ALIGNMENT)
        || size / 16 > 0xffff
        || !len.is_multiple_of(4)
        || fixes >> 31 != 0
        || calls >> 31 != 0
    {
        return Err(LoadError::Format);
    }
    let required =
        12 * u64::from(fixes) + 4 * u64::from(calls) + 12 * u64::from(states) + u64::from(len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - len as usize..];
    let code = words(text);
    // The walker relies on the exact link sequence and frame size. Both
    // precede the full count check and any access to incoming words.
    if code.get(..4) != Some(&[LINK[0], LINK[1], movz(16, size / 16), RESERVE]) {
        return Err(LoadError::Format);
    }
    let (arity, arity_branches) = if ranged {
        // CMP X6,MIN and B.LO; CMP X6,MAX and B.HI; then STR X6,[SP]
        // spills the raw count at the frame bottom.
        let (min, a) = count_compare(&code[4..]).ok_or(LoadError::Format)?;
        let (max, b) = count_compare(&code[5 + a..]).ok_or(LoadError::Format)?;
        let low = 4 + a;
        let high = 5 + a + b;
        if code.get(low) != Some(&0x54000003)
            || code.get(high) != Some(&0x54000008)
            || code.get(high + 1) != Some(&0xf90003e6)
        {
            return Err(LoadError::Format);
        }
        let (min, max) = (
            u32::try_from(min).map_err(|_| LoadError::Format)?,
            u32::try_from(max).map_err(|_| LoadError::Format)?,
        );
        if let Some(start) = rest_start {
            if start < min || start >= homes || max != COUNT_LIMIT - 1 {
                return Err(LoadError::Format);
            }
        } else if min >= max || max >= homes {
            return Err(LoadError::Format);
        }
        (min..=max, vec![low, high])
    } else {
        let (arity, n) = count_compare(&code[4..]).ok_or(LoadError::Format)?;
        let arity = u32::try_from(arity).map_err(|_| LoadError::Format)?;
        // Beyond the stack argument limit one word holds the packed vector.
        let expected = if arity > STACK_ARGUMENT_LIMIT {
            1
        } else {
            arity.saturating_sub(6)
        };
        if code.get(4 + n) != Some(&0x54000001) || arity > homes || expected != incoming_words {
            return Err(LoadError::Format);
        }
        (arity..=arity, vec![4 + n])
    };
    let restore = [movz(16, size / 16), RESTORE];
    // After a call the status test may follow a stack restore.
    let result_start = |at: usize| -> Option<usize> {
        let cleanup = if code.get(at..at + 2) == Some(&restore) {
            2
        } else {
            0
        };
        (code.get(at + cleanup) == Some(&0xb5000008)).then_some(at + cleanup + 1)
    };
    let mut patches = Vec::new();
    let mut sites = Vec::new();
    let mut symbol_calls = Vec::new();
    let mut checkpoints = Vec::new();
    let mut profile_sites = Vec::new();
    let mut profile_keys = HashSet::new();
    let mut required_patch = None;
    let mut end = 0;
    for _ in 0..fixes {
        let pos = r.word()?;
        let kind = r.word()?;
        let value = r.word()?;
        if pos < end || !pos.is_multiple_of(4) || pos.checked_add(4).is_none_or(|p| p > len) {
            return Err(LoadError::Fixup);
        }
        end = pos + 4;
        let at = pos as usize / 4;
        let insn = code[at];
        // An inline guard's expected callable immediately follows its
        // slot load. A sampled call needs its whole relocation chain.
        let expected = required_patch.take();
        if expected.is_some_and(|pair| pair != (pos, kind))
            || (matches!(kind, 6 | PROFILE_CALL | PROFILE_INVOKE | PROFILE_SAMPLE) && expected.is_none())
        {
            return Err(LoadError::Fixup);
        }
        let local = value < len && value.is_multiple_of(4);
        let destination = match kind {
            0 if local && relative_branch(insn) => Destination::Local(value),
            // Assigned leaves load a root into an allocatable register.
            2 | 9 | 10
                if insn & 31 != 0
                    && ARM64_ROOT_MASK & (1 << (insn & 31)) != 0
                    && root_load(&code, at, insn & 31) =>
            {
                match kind {
                    2 => Destination::Symbol(value),
                    9 => Destination::String(value),
                    _ => Destination::Literal(value),
                }
            }
            // Roots load into X0 and go straight to a home.
            2 | 9 | 10 | FUNCTION_SLOT
                if root_load(&code, at, 0) && home_store(&code[at + 2..], homes).is_some() =>
            {
                match kind {
                    2 => Destination::Symbol(value),
                    9 => Destination::String(value),
                    10 => Destination::Literal(value),
                    _ => Destination::Slot(value),
                }
            }
            // A named call loads the callable from its slot into X7 and
            // calls the entry it holds.
            1 if root_load(&code, at, 7)
                && code.get(at + 2..at + 4) == Some(&CALL)
                && result_start(at + 4).is_some() =>
            {
                sites.push((pos + 16, Site::Return));
                Destination::Slot(value)
            }
            // A computed call tests the callable it loaded into X7. A miss
            // resolves a symbol designator in the fallback stub.
            INVOKE_GUARD
                if local
                    && insn == 0x54000001
                    && at >= 4
                    && (home_access(&code[at - 3..at - 2], homes, true, 7).is_some()
                        || home_access(&code[at - 4..at - 2], homes, true, 7)
                            .is_some_and(|(_, n)| n == 2))
                    && code[at - 2..at]
                        == [0x92400ce9, 0xf100001f | (CALLABLE_TAG << 10) | (9 << 5)] =>
            {
                // A resolved symbol rejoins before the optional sample.
                // Require its relocation and map the actual BLR return.
                let mut call = at + 1;
                if code.get(call) == Some(&0x90000010) {
                    required_patch = Some((pos + 4, PROFILE_INVOKE));
                    call += PROFILE_SITE;
                }
                if code.get(call..call + 2) != Some(&CALL) || result_start(call + 2).is_none() {
                    return Err(LoadError::Fixup);
                }
                sites.push((4 * (call + 2) as u32, Site::Return));
                symbol_calls.push((value, pos + 4));
                Destination::Local(value)
            }
            // poll and runtime_error receive the exact mapped return
            // address. Both can enter nested Lisp and trigger collection.
            // Assigned T2 saves register roots after the CBZ and reloads
            // the helper directly before the arguments.
            3 if adr(insn, 2)
                && value == pos + 8
                && at >= 4
                && code[at - 2..at] == POLL_ARGS
                && (code[at - 3] == ldr(16, 28, EXEC_POLL)
                    || code[at - 3] == ldr(16, 28, EXEC_RUNTIME_ERROR)
                    || (code[at - 4] == ldr(16, 28, EXEC_POLL) && poll_skip(code[at - 3])))
                && code.get(at + 1) == Some(&BLR_X16)
                && code.get(at + 2) == Some(&0xb5000000) =>
            {
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // A sampled call profiles the loaded callable, then calls it.
            PROFILE_SLOT
                if root_load(&code, at, 7)
                    && code.get(at + 2) == Some(&0x90000010)
                    && profile_site(&code[at + 3..], true)
                    && code.get(at + 2 + PROFILE_SITE..at + 4 + PROFILE_SITE) == Some(&CALL)
                    && result_start(at + 4 + PROFILE_SITE).is_some() =>
            {
                sites.push((4 * (at + 4 + PROFILE_SITE) as u32, Site::Return));
                required_patch = Some((pos + 8, PROFILE_CALL));
                Destination::Slot(value)
            }
            PROFILE_ENTRY | PROFILE_BACKEDGE | PROFILE_CALL | PROFILE_BRANCH | PROFILE_TAGS
            | PROFILE_LAYOUT | PROFILE_TRIPS | PROFILE_INVOKE
                if insn == 0x90000010 =>
            {
                let sampled = !matches!(kind, PROFILE_ENTRY | PROFILE_BACKEDGE);
                if !profile_site(&code[at + 1..], sampled) || !profile_keys.insert((kind, value)) {
                    return Err(LoadError::Fixup);
                }
                if sampled {
                    required_patch = Some((pos + 40, PROFILE_SAMPLE));
                }
                profile_sites.push((pos, kind, value));
                Destination::Profile {
                    kind,
                    operation: value,
                }
            }
            PROFILE_SAMPLE if local && insn == 0x94000000 => Destination::Local(value),
            // A checkpoint probe passes the exact mapped return. Both local
            // skips land just beyond the indirect branch.
            7 | 8 if adr(insn, 2) && value == pos + 8 && checkpoint_block(&code, at) => {
                checkpoints.push(Checkpoint {
                    operation: 0,
                    phase: if kind == 7 {
                        Phase::Before
                    } else {
                        Phase::AfterCall
                    },
                    return_pc: value,
                    landing: value + CHECKPOINT_LANDING,
                });
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // Specialized exits restore canonical homes, count the
            // deoptimization and resume the pinned T1 body.
            4 if at >= 3
                && code[at - 3..at] == DEOPT
                && insn == 0x90000010
                && code.get(at + 1..at + 3) == Some(&FAR_BRANCH) =>
            {
                Destination::Resume(value, Phase::Before, None)
            }
            // An inline guard loads the callee's slot into X9 and the
            // pinned expected callable into X16, then compares them.
            5 if root_load(&code, at, 9) && root_load(&code, at + 2, 16) => {
                required_patch = Some((pos + 8, 6));
                Destination::Slot(value)
            }
            6 if expected.is_some()
                && root_load(&code, at, 16)
                && code.get(at + 2) == Some(&0xeb10013f)
                && code.get(at + 3).is_some_and(|&b| b == 0x54000001) =>
            {
                let Some((_, Destination::Slot(slot))) = patches.last() else {
                    return Err(LoadError::Fixup);
                };
                Destination::Expected(value, *slot)
            }
            // Assigned frame exits restore the T1 frame and resume the
            // pinned T1 body.
            EXIT_BEFORE | EXIT_AFTER_CALL | EXIT_AFTER_POLL => {
                let phase = match kind {
                    EXIT_BEFORE => Phase::Before,
                    EXIT_AFTER_CALL => Phase::AfterCall,
                    _ => Phase::AfterPoll,
                };
                let extent = exit_extent(&code, at, ranged, homes)?;
                Destination::Resume(value, phase, Some(extent))
            }
            _ => return Err(LoadError::Fixup),
        };
        patches.push((pos, destination));
    }
    if required_patch.is_some() {
        return Err(LoadError::Fixup);
    }
    // Every arity branch is local.
    for at in arity_branches {
        if !patches.iter().any(|&(p, _)| p as usize == 4 * at) {
            return Err(LoadError::Fixup);
        }
    }
    // The poll's CBZ and status CBNZ are ordinary local branches.
    // Checkpoints are checked with their resume states below.
    for &(pc, site) in &sites {
        if checkpoints.iter().any(|c| c.return_pc == pc) {
            continue;
        }
        let at = pc as usize / 4;
        let needed = match site {
            Site::Poll if poll_skip(code[at - 5]) => [at - 5, at],
            Site::Poll => [at, at],
            Site::Return => {
                let s = result_start(at).ok_or(LoadError::Fixup)?;
                [s - 1, s - 1]
            }
        };
        for n in needed {
            if !matches!(
                patches.binary_search_by_key(&(4 * n as u32), |(p, _)| *p),
                Ok(i) if matches!(patches[i].1, Destination::Local(_))
            ) {
                return Err(LoadError::Fixup);
            }
        }
    }
    for (start, call) in symbol_calls {
        symbol_dispatch(&code, &patches, start, call, size).ok_or(LoadError::Fixup)?;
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
    verify::maps(Target::LinuxArm64, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
    // A forwarding call falls from its status test into the normal
    // epilogue with the callee's results. It has no after-call point.
    let mut pending = returns.iter().filter(|&&pc| {
        result_start(pc as usize / 4)
            .is_none_or(|start| code.get(start..start + RETURN.len()) != Some(&RETURN))
    });
    let mut resumes = Vec::new();
    let mut keys = HashSet::new();
    let mut prev: Option<(u32, u32)> = None;
    let mut osr_sources: Vec<crate::osr::Entry> = Vec::new();
    let mut osr_entries: Vec<crate::osr::Entry> = Vec::new();
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        if matches!(kind, 3 | 4) {
            if kind == 3 {
                // A T1 loop header shares its Before state's PC.
                if prev != Some((operation, pc))
                    || !osr_entries.is_empty()
                    || osr_sources.iter().any(|e| e.operation == operation)
                {
                    return Err(LoadError::Resume);
                }
                osr_sources.push(osr_source(operation, pc, homes, &code)?);
            } else {
                // Assigned entry stubs follow every ordinary state.
                if !osr_sources.is_empty()
                    || !pc.is_multiple_of(4)
                    || prev.is_none_or(|(_, p)| p >= pc)
                    || osr_entries
                        .iter()
                        .any(|e| e.operation == operation || e.pc >= pc)
                {
                    return Err(LoadError::Resume);
                }
                osr_entries.push(
                    osr_target(operation, pc, homes, ranged, &code, &patches, &resumes)
                        .ok_or(LoadError::Resume)?,
                );
            }
            continue;
        }
        if !osr_entries.is_empty() {
            return Err(LoadError::Resume);
        }
        let phase = match kind {
            0 => Phase::Before,
            1 => Phase::AfterCall,
            2 => Phase::AfterPoll,
            _ => return Err(LoadError::Resume),
        };
        if pc >= len
            || !pc.is_multiple_of(4)
            || prev.is_some_and(|(_, p)| pc < p)
            || !keys.insert((operation, phase))
        {
            return Err(LoadError::Resume);
        }
        if phase == Phase::AfterPoll {
            // The landing follows the status test of a mapped poll in
            // the same operation.
            let ret = pc.checked_sub(4).ok_or(LoadError::Resume)?;
            if prev.is_none_or(|(op, start)| op != operation || start >= ret)
                || polls.binary_search(&ret).is_err()
            {
                return Err(LoadError::Resume);
            }
        }
        let mut packet = false;
        if phase == Phase::AfterCall {
            // After the status branch the primary result store or the
            // packet capture completes before the landing.
            let call = *pending.next().ok_or(LoadError::Resume)?;
            let start = result_start(call as usize / 4).ok_or(LoadError::Resume)?;
            let result = code.get(start..pc as usize / 4).ok_or(LoadError::Resume)?;
            packet = result == CAPTURE;
            if prev.is_none_or(|(op, p)| op != operation || p >= call)
                || !(packet || home_store(result, homes) == Some(result.len()))
            {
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
            direct_call: None,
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
    let local = |at: u32, to: Option<u32>| {
        patches.iter().any(|(p, d)| {
            *p == at && matches!(d, Destination::Local(t) if to.is_none_or(|to| *t == to))
        })
    };
    for point in &mut checkpoints {
        // The block starts at its resume state. Its local skips reach
        // the landing, and the transfer test branches locally.
        let start = point.return_pc - CHECKPOINT_RETURN;
        if !local(start + 4, Some(point.landing))
            || !local(point.return_pc + 8, Some(point.landing))
            || !local(point.return_pc + 4, None)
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
                && c.return_pc == source.pc + CHECKPOINT_RETURN
        }) {
            return Err(LoadError::Resume);
        }
    }
    // A frame exit belongs to the latest resume state before it, which
    // must precede the complete exit sequence.
    for (pos, dest) in &patches {
        if let Destination::Resume(op, phase, Some(_)) = dest {
            let i = resumes.partition_point(|r| r.pc <= *pos);
            if i == 0
                || resumes[i - 1].operation != *op
                || resumes[i - 1].phase != *phase
                || resumes[i - 1].pc as usize > *pos as usize - 4 * exit_span(ranged)
                || resumes.get(i).is_some_and(|r| r.pc < pos + 12)
            {
                return Err(LoadError::Resume);
            }
        }
    }
    Ok(Verified {
        target: Target::LinuxArm64,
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
        },
        text,
        patches,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn object(text: &[u32], fixups: &[[u32; 3]], states: &[[u32; 3]]) -> Vec<u8> {
        mapped(text, fixups, &[], states)
    }

    fn mapped(text: &[u32], fixups: &[[u32; 3]], calls: &[u32], states: &[[u32; 3]]) -> Vec<u8> {
        let mut out = Vec::new();
        let header = [
            OBJECT_MAGIC,
            LINUX_ARM64,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            1,
            1,
            32,
            3,
            4 * text.len() as u32,
            fixups.len() as u32,
            calls.len() as u32,
            states.len() as u32,
        ];
        for w in header
            .iter()
            .chain(fixups.iter().flatten())
            .chain(calls)
            .chain(states.iter().flatten())
            .chain(text)
        {
            out.extend_from_slice(&w.to_le_bytes());
        }
        out
    }

    /// A zero-argument body with three homes that returns one value.
    fn body() -> Vec<u32> {
        vec![
            LINK[0],
            LINK[1],
            movz(16, 2),
            RESERVE,
            0xf10000df, // CMP X6,#0
            0x54000001, // B.NE to the arity tail
            movz(6, 1),
            0xd65f03c0, // RET
        ]
    }

    #[test]
    fn accepts_the_skeleton_subset() {
        let bytes = object(&body(), &[[20, 0, 28]], &[[1, 0, 24]]);
        let v = verify(&bytes).unwrap();
        assert_eq!(v.target, Target::LinuxArm64);
        assert_eq!(v.metadata.arity, 0..=0);
        let resume = &v.metadata.resumes[0];
        assert!(!resume.direct_bind && !resume.live_results);
        assert!(matches!(v.patches[..], [(20, Destination::Local(28))]));
    }

    /// A body whose Before state for operation 1 leaves for T1 through
    /// a frame exit naming HOMES restored homes.
    fn exiting(homes: u32) -> Vec<u32> {
        let mut text = body()[..6].to_vec();
        text.extend([movz(16, 2), RESTORE]);
        text.extend(DEOPT);
        text.extend([movz(0, homes), 0x90000010]);
        text.extend(FAR_BRANCH);
        text.push(0xd65f03c0);
        text
    }

    #[test]
    fn frame_exits_restore_the_t1_frame() {
        let fixups = [[20, 0, 60], [48, EXIT_BEFORE, 1]];
        let bytes = object(&exiting(3), &fixups, &[[1, 0, 24]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(
            v.patches[1],
            (48, Destination::Resume(1, Phase::Before, Some(24)))
        ));
        // More homes than the body has, and a missing deoptimization count.
        assert!(verify(&object(&exiting(4), &fixups, &[[1, 0, 24]])).is_err());
        let mut uncounted = exiting(3);
        uncounted[9] = 0x91000a10;
        assert!(verify(&object(&uncounted, &fixups, &[[1, 0, 24]])).is_err());
        // The exit belongs to a state that precedes the entire sequence.
        assert!(verify(&object(&exiting(3), &fixups, &[[1, 0, 28]])).is_err());
        assert!(verify(&object(&exiting(3), &fixups, &[[2, 0, 24]])).is_err());
    }

    #[test]
    fn leaves_load_roots_into_allocatable_registers() {
        // ADRP X1,root; LDR X1,[X1] keeps a symbol in an allocated register.
        let mut text = body()[..6].to_vec();
        text.extend([0x90000001, 0xf9400021, 0xd65f03c0]);
        let bytes = object(&text, &[[20, 0, 32], [24, 2, 7]], &[[1, 0, 24]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(v.patches[1], (24, Destination::Symbol(7))));
        // X9 is the scratch, outside the register bank.
        text[6..8].copy_from_slice(&[0x90000009, 0xf9400129]);
        assert!(verify(&object(&text, &[[20, 0, 32], [24, 2, 7]], &[[1, 0, 24]])).is_err());
    }

    /// An unsampled entry counter between the arity check and the return.
    fn counted() -> Vec<u32> {
        let mut text = body()[..6].to_vec();
        text.extend([
            0x90000010, 0x91000210, 0xb9400211, 0x3100063f, 0x54000060, 0x11000631, 0xb9000211,
        ]);
        text.push(0xd65f03c0);
        text
    }

    #[test]
    fn entry_counters_precede_every_state() {
        let fixups = [[20, 0, 52], [24, PROFILE_ENTRY, 0]];
        let bytes = object(&counted(), &fixups, &[[1, 0, 52]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(
            v.patches[1],
            (
                24,
                Destination::Profile {
                    kind: PROFILE_ENTRY,
                    operation: 0
                }
            )
        ));
        // Only operation zero, before the first state, and only the
        // unsampled shape for an unsampled kind.
        assert!(
            verify(&object(
                &counted(),
                &[[20, 0, 52], [24, PROFILE_ENTRY, 1]],
                &[[1, 0, 52]]
            ))
            .is_err()
        );
        assert!(verify(&object(&counted(), &fixups, &[[1, 0, 24]])).is_err());
        assert!(
            verify(&object(
                &counted(),
                &[[20, 0, 52], [24, PROFILE_BRANCH, 0]],
                &[[1, 0, 52]]
            ))
            .is_err()
        );
        // A sample call needs a sampled site in front of it.
        assert!(
            verify(&object(
                &counted(),
                &[[20, 0, 52], [24, PROFILE_SAMPLE, 52]],
                &[[1, 0, 52]]
            ))
            .is_err()
        );
    }

    #[test]
    fn invoke_samples_require_a_checked_callable() {
        // A complete sampled counter is valid for operand tags. Sampling
        // X7 as a callable also requires an immediately preceding guard.
        let mut text = body()[..6].to_vec();
        text.extend([
            0x90000010, 0x91000210, 0xb9400211, 0x3100063f, 0x540000e0, 0x11000631,
            0xb9000211, 0xb9400609, 0x6b09023f, 0x54000043, 0x94000000, 0xd65f03c0,
        ]);
        let mut fixes = [[20, 0, 68], [24, PROFILE_TAGS, 1], [64, PROFILE_SAMPLE, 68]];
        let states = [[1, 0, 24]];
        verify(&object(&text, &fixes, &states)).unwrap();
        fixes[1][1] = PROFILE_INVOKE;
        assert!(matches!(verify(&object(&text, &fixes, &states)), Err(LoadError::Fixup)));
    }

    /// A checkpoint for operation 1 whose transfer and skip reach the
    /// landing at the final return.
    fn checkpointed() -> Vec<u32> {
        let mut text = body()[..6].to_vec();
        text.extend([ldr(16, 28, EXEC_CHECKPOINT), 0xb4000010]);
        text.extend(POLL_ARGS);
        text.extend([
            0x10000002, BLR_X16, 0xf100041f, 0x54000000, 0x54000003, 0xd61f0000,
        ]);
        text.push(0xd65f03c0);
        text
    }

    #[test]
    fn checkpoints_land_beyond_their_branch() {
        let fixups = [
            [20, 0, 64],
            [28, 0, 64],
            [40, 7, 48],
            [52, 0, 64],
            [56, 0, 64],
        ];
        let calls = [0x8000_0000 | 48];
        let bytes = mapped(&checkpointed(), &fixups, &calls, &[[1, 0, 24]]);
        let v = verify(&bytes).unwrap();
        let point = &v.metadata.checkpoints[0];
        assert_eq!(
            (point.operation, point.phase, point.return_pc, point.landing),
            (1, Phase::Before, 48, 64)
        );
        // The skip must reach the landing, and the state must start the block.
        let mut short = fixups;
        short[1][2] = 60;
        assert!(verify(&mapped(&checkpointed(), &short, &calls, &[[1, 0, 24]])).is_err());
        assert!(verify(&mapped(&checkpointed(), &fixups, &calls, &[[1, 0, 28]])).is_err());
        // An after-call checkpoint needs a packet state.
        let mut after = fixups;
        after[2][1] = 8;
        assert!(verify(&mapped(&checkpointed(), &after, &calls, &[[1, 0, 24]])).is_err());
    }

    #[test]
    fn rejects_shapes_outside_the_subset() {
        let text = body();
        // Misaligned target, a non-branch site and an unknown kind.
        for fix in [[20, 0, 26], [24, 0, 28], [20, 2, 28]] {
            assert!(verify(&object(&text, &[fix], &[[1, 0, 24]])).is_err());
        }
        // A wrong frame size, a changed link and a filled branch field.
        for (at, insn) in [(2, movz(16, 3)), (1, 0x910003fe), (5, 0x54000021)] {
            let mut bad = text.clone();
            bad[at] = insn;
            assert!(verify(&object(&bad, &[[20, 0, 28]], &[[1, 0, 24]])).is_err());
        }
        // Only known phases, at aligned and ordered PCs.
        assert!(verify(&object(&text, &[[20, 0, 28]], &[[1, 5, 24]])).is_err());
        assert!(verify(&object(&text, &[[20, 0, 28]], &[[1, 0, 26]])).is_err());
    }

    #[test]
    fn decodes_constants_and_home_accesses() {
        assert_eq!(constant(&[movz(16, 5)], 16), Some((5, 1)));
        // MOVN X16,#0 then MOVK X16,#1: all ones but the low halfword.
        assert_eq!(
            constant(&[0x92800010, 0xf2800030], 16),
            Some((0xffff_ffff_ffff_0001, 2))
        );
        // STUR X0,[X29,#-8] is home 0; MOVN X17,#263 and STR X0,[X29,X17]
        // reach home 32.
        assert_eq!(home_store(&[0xf81f83a0], 3), Some(1));
        assert_eq!(
            home_access(&[0x928020f1, 0xf8316ba0], 40, false, 0),
            Some((32, 2))
        );
        assert_eq!(home_store(&[0xf81f83a0], 0), None);
    }
}
