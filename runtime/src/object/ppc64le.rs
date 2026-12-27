// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux ppc64le (ELFv2) template subset in the EGC1 envelope. The text
//! holds little-endian Power words. A fixup names a whole word whose
//! immediate field is still zero: a B for a local label, the ADDI of a
//! BCL/MFLR/ADDI return address, or the ADDIS of a BCL/MFLR/ADDIS/LD
//! root load, or the ADDIS of a BCL/MFLR/ADDIS/ADDI/MTCTR/BCTR far
//! branch. Conditional branches are an inverted BC over such a B.
//! Anything outside the accepted subset is rejected, never guessed.
use super::{Checkpoint, Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::HashSet;

/// Every frame ends with the ELFv2 link area, where C helpers save LR
/// and CR.
const LINK_AREA: u32 = 32;
/// MFLR r0; STD r31,-16(r1); STD r0,-8(r1); ADDI r31,r1,-16.
const LINK: [u32; 4] = [0x7c0802a6, 0xfbe1fff0, 0xf801fff8, 0x3be1fff0];
const B: u32 = 0x48000000;
const BCL_NEXT: u32 = 0x429f0005;
const MTCTR_R12: u32 = 0x7d8903a6;
const BCTRL: u32 = 0x4e800421;
/// The BC that skips the following B unless the condition holds.
const UNLESS_EQ: u32 = 0x40820008;
const UNLESS_NE: u32 = 0x41820008;
const UNLESS_LO: u32 = 0x40800008;
const UNLESS_HI: u32 = 0x40810008;
/// STD r9,0(r1): the raw count of a ranged entry.
const SAVE_COUNT: u32 = 0xf9210000;
/// CMPLD r9,r14.
const COUNT_WIDE: u32 = 0x7c297040;
/// The normal epilogue, which a forwarding call reaches with the
/// callee's results and count untouched.
const RETURN: [u32; 6] = [
    0x39600000, // LI r11,0
    0xe81f0008, // LD r0,8(r31)
    0x7c0803a6, // MTLR r0
    0x383f0010, // ADDI r1,r31,16
    0xebff0000, // LD r31,0(r31)
    0x4e800020, // BLR
];

const fn d_form(op: u32, rt: u32, ra: u32, imm: u32) -> u32 {
    (op << 26) | (rt << 21) | (ra << 16) | (imm & 0xffff)
}

/// MR RA,RS.
const fn mr(ra: u32, rs: u32) -> u32 {
    0x7c000378 | (rs << 21) | (ra << 16) | (rs << 11)
}

/// LD RT,OFFSET(RA) for a multiple of four.
const fn ld(rt: u32, ra: u32, offset: u32) -> u32 {
    d_form(58, rt, ra, offset)
}

/// CMPDI RA,IMM.
const fn cmpdi(ra: u32, imm: u32) -> u32 {
    d_form(11, 1, ra, imm)
}

/// ADDI r1,r31,-SIZE.
const fn reserve(size: u32) -> u32 {
    d_form(14, 1, 31, size.wrapping_neg())
}

/// The words of a tagged load: ADDI then LD unless the displacement is
/// a multiple of four.
fn tagged_load(rt: u32, ra: u32, offset: i32) -> Vec<u32> {
    if offset % 4 == 0 {
        vec![ld(rt, ra, offset as u32)]
    } else {
        vec![d_form(14, rt, ra, offset as u32), ld(rt, rt, 0)]
    }
}

/// ADDI r12,r10,ENTRY-CALLABLE; LD r12,0(r12); MTCTR r12; BCTRL. The
/// mapped return follows.
fn call() -> Vec<u32> {
    let mut words = tagged_load(12, 10, (ENTRY_OFFSET - CALLABLE_TAG) as i32);
    words.extend([MTCTR_R12, BCTRL]);
    words
}

/// capture(exec, a, b, n, c): MR r7,r5; MR r6,r9; MR r5,r4; MR r4,r3;
/// MR r3,r30; then the helper call through r12.
const CAPTURE: [u32; 8] = [
    mr(7, 5),
    mr(6, 9),
    mr(5, 4),
    mr(4, 3),
    mr(3, 30),
    ld(12, 30, EXEC_CAPTURE),
    MTCTR_R12,
    BCTRL,
];

/// Count a deoptimization: LD r14; ADDI r14,r14,1; STD r14.
const DEOPT: [u32; 3] = [
    ld(14, 30, EXEC_DEOPTS),
    d_form(14, 14, 14, 1),
    d_form(62, 14, 30, EXEC_DEOPTS),
];
/// LD r15,0(r1) and STD r15,0(r1) carry a ranged frame's raw count.
const COUNT_LOAD: u32 = 0xe9e10000;
const COUNT_STORE: u32 = 0xf9e10000;
/// BCL 20,31,.+4; MFLR r14 before the ADDIS r14,r14 of a far branch,
/// and ADDI r14,r14,lo; MTCTR r14; BCTR after it.
const FAR_LINK: [u32; 2] = [BCL_NEXT, 0x7dc802a6];
const FAR_ADDIS: u32 = 0x3dce0000;
const FAR_BRANCH: [u32; 3] = [0x39ce0000, 0x7dc903a6, 0x4e800420];
/// CMPD r12,r14 between an inline guard's slot and expected callable.
const GUARD_COMPARE: u32 = 0x7c2c7000;

/// A far branch to the pinned T1 body with its ADDIS at AT.
fn far_branch(code: &[u32], at: usize) -> bool {
    at >= 2
        && code[at - 2..at] == FAR_LINK
        && code[at] == FAR_ADDIS
        && code.get(at + 1..at + 4) == Some(&FAR_BRANCH)
}

/// A frame exit from assigned T2 restores the T1 frame, counts the
/// deoptimization and names the restored home count before branching
/// to the pinned T1 resume: [LD r15,0(r1)] ADDI r1,r31,-SIZE [STD
/// r15,0(r1)] DEOPT; LI r3,HOMES; then the far branch. A ranged entry
/// moves its raw count with the bracketed instructions. Returns the
/// tagged extent in bytes.
fn exit_extent(code: &[u32], at: usize, ranged: bool, homes: u32) -> Result<u32, LoadError> {
    let span = exit_span(ranged);
    let start = at.checked_sub(span).ok_or(LoadError::Resume)?;
    if !far_branch(code, at) {
        return Err(LoadError::Resume);
    }
    let seq = &code[start..at - 2];
    let (frame, deopt) = if ranged {
        if seq[0] != COUNT_LOAD || seq[2] != COUNT_STORE {
            return Err(LoadError::Resume);
        }
        (seq[1], &seq[3..6])
    } else {
        (seq[0], &seq[1..4])
    };
    // LI r3,HOMES.
    let marker = seq[seq.len() - 1];
    if marker & !0x7fff != d_form(14, 3, 0, 0) {
        return Err(LoadError::Resume);
    }
    let count = marker & 0x7fff;
    let size = ((count + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT) + LINK_AREA;
    if count > homes || frame != reserve(size) || deopt != DEOPT {
        return Err(LoadError::Resume);
    }
    Ok(count * WORD)
}

/// From the ADDIS r14 of a profile site, after BCL and MFLR: ADDI
/// r14,r14,lo; LWZ r15,0(r14); CMPWI r15,-1; BEQ over the update; ADDI
/// r15,r15,1; STW r15,0(r14). A sampled site continues with LWZ
/// r0,4(r14); CMPLW r15,r0; BLT over the call and BL to its stub.
fn profile_site(code: &[u32], at: usize, sampled: bool) -> bool {
    let skip = if sampled { 0x4182001c } else { 0x4182000c };
    at >= 2
        && code[at - 2..at] == FAR_LINK
        && code[at..].starts_with(&[
            FAR_ADDIS, FAR_BRANCH[0], 0x81ee0000, 0x2c0fffff, skip, 0x39ef0001, 0x91ee0000,
        ])
        && (!sampled
            || code.get(at + 7..at + PROFILE_SITE)
                == Some(&[0x800e0004, 0x7c0f0040, 0x41800008, BL]))
}
/// Words in a sampled site from its ADDIS.
const PROFILE_SITE: usize = 11;
const BL: u32 = 0x48000001;

/// Checkpoint block, from its start to the mapped return and from the
/// return to the landing beyond the indirect branch:
/// LD r12,checkpoint; CMPDI r12,0; B landing if EQ; MR r3,r30; MR
/// r4,r31; BCL; MFLR r5; ADDI r5,r5,return; MTCTR r12; BCTRL; return:
/// CMPLDI r3,1; B transfer if EQ; B landing if LO; MTCTR r3; BCTR;
/// landing:
const CHECKPOINT_RETURN: u32 = 44;
const CHECKPOINT_LANDING: u32 = 28;

/// The block around the ADDI at AT.
fn checkpoint_block(code: &[u32], at: usize) -> bool {
    at >= 8
        && code[at - 8..at]
            == [
                ld(12, 30, EXEC_CHECKPOINT),
                cmpdi(12, 0),
                UNLESS_EQ,
                B,
                mr(3, 30),
                mr(4, 31),
                BCL_NEXT,
                0x7ca802a6,
            ]
        && code.get(at + 1..at + 10)
            == Some(&[
                MTCTR_R12,
                BCTRL,
                d_form(10, 1, 3, 1),
                UNLESS_EQ,
                B,
                UNLESS_LO,
                B,
                0x7c6903a6,
                0x4e800420,
            ])
}

/// LI RT,imm with a nonnegative immediate: its value.
fn li_value(insn: u32, rt: u32) -> Option<u32> {
    (insn & !0x7fff == d_form(14, rt, 0, 0)).then_some(insn & 0x7fff)
}

/// A T1 loop header leaves its depth in r12 at the checkpoint landing.
fn osr_source(
    operation: u32,
    pc: u32,
    homes: u32,
    code: &[u32],
) -> Result<crate::osr::Entry, LoadError> {
    let at = ((pc + CHECKPOINT_RETURN + CHECKPOINT_LANDING) / 4) as usize;
    let depth = code
        .get(at)
        .and_then(|&w| li_value(w, 12))
        .ok_or(LoadError::Resume)?;
    Ok(crate::osr::Entry {
        operation,
        pc,
        homes,
        depth,
        imports: 0,
    })
}

/// The no-safepoint import stub of an assigned body: LI r3,HOMES; LI
/// r12,DEPTH; the frame resize to TOTAL homes; LI r0,0 and one store of
/// r0 per spill slot in order; loads from distinct canonical homes into
/// distinct allocatable registers or, through r3, fresh spills; and B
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
    let homes = li_value(*code.get(at)?, 3)?;
    let depth = li_value(*code.get(at + 1)?, 12)?;
    if homes > total {
        return None;
    }
    at += 2;
    let size = ((total + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT) + LINK_AREA;
    if ranged {
        if code.get(at..at + 3)? != [COUNT_LOAD, reserve(size), COUNT_STORE] {
            return None;
        }
        at += 3;
    } else {
        if *code.get(at)? != reserve(size) {
            return None;
        }
        at += 1;
    }
    if homes < total {
        if *code.get(at)? != d_form(14, 0, 0, 0) {
            return None;
        }
        at += 1;
    }
    for i in homes..total {
        if home_access(code.get(at..)?, total, false, 0)? != i {
            return None;
        }
        at += 1;
    }
    let mut written = HashSet::new();
    let mut sources = HashSet::new();
    while *code.get(at)? != B {
        let reg = (code[at] >> 21) & 31;
        let src = home_access(&code[at..], total, true, reg)?;
        if src >= homes || !sources.insert(src) {
            return None;
        }
        at += 1;
        let dst = if reg == 3 {
            let spill = home_access(code.get(at..)?, total, false, 3)?;
            if spill < homes {
                return None;
            }
            at += 1;
            32 + spill
        } else {
            if PPC64LE_ROOT_MASK & (1 << reg) == 0 {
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

/// Words from the start of a frame exit to its ADDIS.
fn exit_span(ranged: bool) -> usize {
    if ranged { 9 } else { 7 }
}

fn words(text: &[u8]) -> Vec<u32> {
    text.chunks_exact(4)
        .map(|w| u32::from_le_bytes(w.try_into().unwrap()))
        .collect()
}

/// BCL 20,31,.+4; MFLR r; ADDIS r,r,0; LD r,0(r) with the fixup at the
/// ADDIS.
fn root_load(code: &[u32], at: usize, reg: u32) -> bool {
    at >= 2
        && code[at - 2] == BCL_NEXT
        && code[at - 1] == 0x7c0802a6 | (reg << 21)
        && code.get(at) == Some(&d_form(15, reg, reg, 0))
        && code.get(at + 1) == Some(&ld(reg, reg, 0))
}

/// A store of r3 to a home: STD r3,-8(H+1)(r31).
fn home_store(code: &[u32], homes: u32) -> Option<usize> {
    home_access(code, homes, false, 3).map(|_| 1)
}

/// The home index of a load or store of REG on FP.
fn home_access(code: &[u32], homes: u32, load: bool, reg: u32) -> Option<u32> {
    let first = *code.first()?;
    let op = if load { 58 } else { 62 };
    if first >> 16 != d_form(op, reg, 31, 0) >> 16 || first & 3 != 0 {
        return None;
    }
    let disp = i32::from(first as u16 as i16);
    if disp >= 0 || disp % WORD as i32 != 0 {
        return None;
    }
    let home = (disp.unsigned_abs() / WORD).checked_sub(1)?;
    (home < homes).then_some(home)
}

/// The value LI or LIS, an optional ORI, and an optional SLDI 32 with
/// ORIS and ORI leave in REG, and the number of words.
fn constant(code: &[u32], reg: u32) -> Option<(u64, usize)> {
    let first = *code.first()?;
    let imm = u64::from(first & 0xffff);
    let mut value = if first & !0xffff == d_form(14, reg, 0, 0) {
        imm as i16 as i64 as u64
    } else if first & !0xffff == d_form(15, reg, 0, 0) {
        ((imm << 16) as u32 as i32) as i64 as u64
    } else {
        return None;
    };
    let mut n = 1;
    let take = |n: &mut usize, op: u32, shift: u32, value: &mut u64| {
        if let Some(&k) = code.get(*n)
            && k & !0xffff == d_form(op, reg, reg, 0)
        {
            *value |= u64::from(k & 0xffff) << shift;
            *n += 1;
        }
    };
    take(&mut n, 24, 0, &mut value);
    // SLDI r,r,32 is RLDICR r,r,32,31.
    let sldi = 0x78000000 | (reg << 21) | (reg << 16) | (31 << 6) | (1 << 2) | (1 << 1);
    if code.get(n) == Some(&sldi) {
        value <<= 32;
        n += 1;
        take(&mut n, 25, 16, &mut value);
        take(&mut n, 24, 0, &mut value);
    }
    Some((value, n))
}

/// CMPLDI r9 with an immediate, or with a constant in r14. Returns the
/// value and the number of words.
fn count_compare(code: &[u32]) -> Option<(u64, usize)> {
    let first = *code.first()?;
    if first & !0xffff == d_form(10, 1, 9, 0) {
        return Some((u64::from(first & 0xffff), 1));
    }
    let (value, n) = constant(code, 14)?;
    (code.get(n) == Some(&COUNT_WIDE)).then_some((value, n + 1))
}

/// Follow the local relocations in the symbol fallback. r10 holds the
/// designator and r12 its low tag. A successful lookup rejoins the
/// original call with r9 and r3-r8 intact.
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
    // A conditional branch: the skip word, then a local B.
    let branch = |pc: &mut usize, skip: u32| -> Option<u32> {
        expect(code, pc, &[skip])?;
        let target = local(*pc).filter(|_| code[*pc] == B)?;
        *pc += 1;
        Some(target)
    };
    expect(code, &mut pc, &[ld(14, 30, EXEC_NIL), 0x7c2a7000])?; // CMPD r10,r14
    let undefined = branch(&mut pc, UNLESS_EQ)?;
    expect(code, &mut pc, &[cmpdi(12, HEAP_TAG)])?;
    let invalid = branch(&mut pc, UNLESS_NE)?;
    expect(
        code,
        &mut pc,
        &[
            d_form(32, 12, 10, HEAP_TAG.wrapping_neg()), // LWZ r12,-tag(r10)
            d_form(10, 0, 12, SYMBOL_LAYOUT),            // CMPLWI r12,symbol
        ],
    )?;
    if branch(&mut pc, UNLESS_NE)? != invalid {
        return None;
    }
    expect(
        code,
        &mut pc,
        &tagged_load(10, 10, (SYMBOL_LINK_OFFSET - HEAP_TAG) as i32),
    )?;
    expect(code, &mut pc, &[cmpdi(10, 0)])?;
    if branch(&mut pc, UNLESS_EQ)? != undefined {
        return None;
    }
    expect(code, &mut pc, &[ld(10, 10, 0), cmpdi(10, 0)])?;
    if branch(&mut pc, UNLESS_EQ)? != undefined {
        return None;
    }
    if local(pc).filter(|_| code[pc] == B)? != call {
        return None;
    }
    for target in [undefined, invalid] {
        let cold = code.get(target as usize / 4..)?.strip_prefix(&[reserve(size)])?;
        if target == undefined {
            cold.strip_prefix(&[ld(3, 30, EXEC_UNDEFINED_FUNCTION)])?;
        } else {
            cold.strip_prefix(&[B])?;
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
    Target::LinuxPpc64le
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
        || size != storage.next_multiple_of(ALIGNMENT) + LINK_AREA
        || size >= 0x8000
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
    let mut prologue = LINK.to_vec();
    prologue.push(reserve(size));
    if code.get(..5) != Some(&prologue[..]) {
        return Err(LoadError::Format);
    }
    let (arity, arity_branches) = if ranged {
        // CMPLD r9,MIN, then B unless LO; CMPLD r9,MAX, then B unless
        // HI; then STD r9,0(r1) spills the raw count at the frame bottom.
        let (min, a) = count_compare(&code[5..]).ok_or(LoadError::Format)?;
        let low = 5 + a;
        let (max, b) = count_compare(&code[low + 2..]).ok_or(LoadError::Format)?;
        let high = low + 2 + b;
        if code.get(low) != Some(&UNLESS_LO)
            || code.get(high) != Some(&UNLESS_HI)
            || code.get(high + 2) != Some(&SAVE_COUNT)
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
        (min..=max, vec![low + 1, high + 1])
    } else {
        let (arity, n) = count_compare(&code[5..]).ok_or(LoadError::Format)?;
        let arity = u32::try_from(arity).map_err(|_| LoadError::Format)?;
        // Beyond the stack argument limit one word holds the packed vector.
        let expected = if arity > STACK_ARGUMENT_LIMIT {
            1
        } else {
            arity.saturating_sub(6)
        };
        if code.get(5 + n) != Some(&UNLESS_NE) || arity > homes || expected != incoming_words {
            return Err(LoadError::Format);
        }
        (arity..=arity, vec![6 + n])
    };
    let call = call();
    // After a call the status test may follow a stack restore: CMPDI
    // r11,0 and a B unless EQ.
    let result_start = |at: usize| -> Option<usize> {
        let cleanup = usize::from(code.get(at) == Some(&reserve(size)));
        let at = at + cleanup;
        (code.get(at..at + 3)? == [cmpdi(11, 0), UNLESS_NE, B]).then_some(at + 3)
    };
    let mut patches = Vec::new();
    let mut sites = Vec::new();
    let mut symbol_calls = Vec::new();
    let mut signals = Vec::new();
    let mut reloaded = Vec::new();
    let mut required_patch = None;
    let mut checkpoints = Vec::new();
    let mut profile_sites = Vec::new();
    let mut profile_keys = HashSet::new();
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
        // slot load.
        let expected = required_patch.take();
        if expected.is_some_and(|pair| pair != (pos, kind))
            || (matches!(kind, 6 | PROFILE_CALL | PROFILE_SAMPLE) && expected.is_none())
        {
            return Err(LoadError::Fixup);
        }
        let local = value < len && value.is_multiple_of(4);
        let destination = match kind {
            0 if local && insn == B => Destination::Local(value),
            // Assigned leaves load a root into an allocatable register.
            2 | 9 | 10
                if (insn >> 21) & 31 != 3
                    && PPC64LE_ROOT_MASK & (1 << ((insn >> 21) & 31)) != 0
                    && root_load(&code, at, (insn >> 21) & 31) =>
            {
                match kind {
                    2 => Destination::Symbol(value),
                    9 => Destination::String(value),
                    _ => Destination::Literal(value),
                }
            }
            // Roots load into r3 and go straight to a home.
            2 | 9 | 10 | FUNCTION_SLOT
                if root_load(&code, at, 3) && home_store(&code[at + 2..], homes).is_some() =>
            {
                match kind {
                    2 => Destination::Symbol(value),
                    9 => Destination::String(value),
                    10 => Destination::Literal(value),
                    _ => Destination::Slot(value),
                }
            }
            // A named call loads the callable from its slot into r10 and
            // calls the entry it holds.
            1 if root_load(&code, at, 10)
                && code.get(at + 2..at + 2 + call.len()) == Some(&call[..])
                && result_start(at + 2 + call.len()).is_some() =>
            {
                sites.push((pos + 4 * (2 + call.len() as u32), Site::Return));
                Destination::Slot(value)
            }
            // A computed call tests the callable it loaded into r10. A
            // miss resolves a symbol designator in the fallback stub.
            INVOKE_GUARD
                if local
                    && insn == B
                    && at >= 4
                    && home_access(&code[at - 4..at - 3], homes, true, 10).is_some()
                    && code[at - 3..at]
                        == [
                            d_form(28, 10, 12, 15), // ANDI. r12,r10,15
                            cmpdi(12, CALLABLE_TAG),
                            UNLESS_NE,
                        ]
                    && code.get(at + 1..at + 1 + call.len()) == Some(&call[..])
                    && result_start(at + 1 + call.len()).is_some() =>
            {
                sites.push((pos + 4 * (1 + call.len() as u32), Site::Return));
                symbol_calls.push((value, pos + 4));
                Destination::Local(value)
            }
            // poll(exec, fp, pc) receives the exact mapped return address.
            3 if insn == d_form(14, 5, 5, 0)
                && value == pos + 12
                && at >= 8
                && code[at - 8..at - 5] == [ld(12, 30, EXEC_POLL), cmpdi(12, 0), UNLESS_EQ]
                && code[at - 5] == B
                && code[at - 4..at] == [mr(3, 30), mr(4, 31), BCL_NEXT, 0x7ca802a6]
                && code.get(at + 1..at + 6)
                    == Some(&[MTCTR_R12, BCTRL, cmpdi(3, 0), UNLESS_NE, B]) =>
            {
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // Assigned T2 saves register roots after the disabled
            // branch and reloads the helper directly before the
            // arguments.
            3 if insn == d_form(14, 5, 5, 0)
                && value == pos + 12
                && at >= 5
                && code[at - 5..at] == [ld(12, 30, EXEC_POLL), mr(3, 30), mr(4, 31), BCL_NEXT, 0x7ca802a6]
                && code.get(at + 1..at + 6)
                    == Some(&[MTCTR_R12, BCTRL, cmpdi(3, 0), UNLESS_NE, B]) =>
            {
                sites.push((value, Site::Poll));
                reloaded.push(value);
                Destination::Local(value)
            }
            // A sampled call profiles the loaded callable, then calls it.
            PROFILE_SLOT
                if root_load(&code, at, 10)
                    && profile_site(&code, at + 4, true)
                    && code.get(at + 4 + PROFILE_SITE..at + 4 + PROFILE_SITE + call.len())
                        == Some(&call[..])
                    && result_start(at + 4 + PROFILE_SITE + call.len()).is_some() =>
            {
                sites.push((
                    4 * (at + 4 + PROFILE_SITE + call.len()) as u32,
                    Site::Return,
                ));
                required_patch = Some((pos + 16, PROFILE_CALL));
                Destination::Slot(value)
            }
            PROFILE_ENTRY | PROFILE_BACKEDGE | PROFILE_CALL | PROFILE_BRANCH | PROFILE_TAGS
            | PROFILE_LAYOUT | PROFILE_TRIPS => {
                let sampled = !matches!(kind, PROFILE_ENTRY | PROFILE_BACKEDGE);
                if !profile_site(&code, at, sampled) || !profile_keys.insert((kind, value)) {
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
            PROFILE_SAMPLE if local && insn == BL => Destination::Local(value),
            // A checkpoint probe passes the exact mapped return. Both local
            // skips land just beyond the indirect branch.
            7 | 8
                if insn == d_form(14, 5, 5, 0)
                    && value == pos + 12
                    && checkpoint_block(&code, at) =>
            {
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
            4 if at >= 5 && code[at - 5..at - 2] == DEOPT && far_branch(&code, at) => {
                Destination::Resume(value, Phase::Before, None)
            }
            // An inline guard loads the callee's slot into r12 and the
            // pinned expected callable into r14, then compares them.
            5 if root_load(&code, at, 12) && root_load(&code, at + 4, 14) => {
                required_patch = Some((pos + 16, 6));
                Destination::Slot(value)
            }
            6 if expected.is_some()
                && root_load(&code, at, 14)
                && code.get(at + 2..at + 5) == Some(&[GUARD_COMPARE, UNLESS_NE, B]) =>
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
            // runtime_error(exec, fp, pc, kind, datum) at a poll-shaped
            // site, which returns nonzero when a handler transfers.
            3 if insn == d_form(14, 5, 5, 0)
                && value == pos + 12
                && at >= 5
                && code[at - 5..at] == [ld(12, 30, EXEC_RUNTIME_ERROR), mr(3, 30), mr(4, 31), BCL_NEXT, 0x7ca802a6]
                && code.get(at + 1..at + 6)
                    == Some(&[MTCTR_R12, BCTRL, cmpdi(3, 0), UNLESS_NE, B]) =>
            {
                sites.push((value, Site::Poll));
                signals.push(value);
                Destination::Local(value)
            }
            _ => return Err(LoadError::Fixup),
        };
        patches.push((pos, destination));
    }
    if required_patch.is_some() {
        return Err(LoadError::Fixup);
    }
    let is_local = |at: usize| {
        matches!(
            patches.binary_search_by_key(&(4 * at as u32), |(p, _)| *p),
            Ok(i) if matches!(patches[i].1, Destination::Local(_))
        )
    };
    // Every arity branch is local.
    if !arity_branches.iter().all(|&at| is_local(at)) {
        return Err(LoadError::Fixup);
    }
    // The poll's disabled branch and every status branch are local.
    // Checkpoints are checked with their resume states below.
    for &(pc, site) in &sites {
        if checkpoints.iter().any(|c| c.return_pc == pc) {
            continue;
        }
        let at = pc as usize / 4;
        let needed = match site {
            Site::Poll if signals.contains(&pc) || reloaded.contains(&pc) => [at + 2, at + 2],
            Site::Poll => [at - 8, at + 2],
            Site::Return => {
                let s = result_start(at).ok_or(LoadError::Fixup)?;
                [s - 1, s - 1]
            }
        };
        if !needed.iter().all(|&n| is_local(n)) {
            return Err(LoadError::Fixup);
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
    verify::maps(Target::LinuxPpc64le, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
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
            // The landing follows the three-word status test of a
            // mapped poll in the same operation.
            let ret = pc.checked_sub(12).ok_or(LoadError::Resume)?;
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
        if !local(start + 12, Some(point.landing))
            || !local(point.return_pc + 16, Some(point.landing))
            || !local(point.return_pc + 8, None)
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
                || resumes.get(i).is_some_and(|r| r.pc < pos + 16)
            {
                return Err(LoadError::Resume);
            }
        }
    }
    Ok(Verified {
        target: Target::LinuxPpc64le,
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
            LINUX_PPC64LE,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            1,
            1,
            64,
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
        let mut text = LINK.to_vec();
        text.extend([
            reserve(64),
            d_form(10, 1, 9, 0), // CMPLDI r9,0
            UNLESS_NE,
            B, // to the arity tail
            d_form(14, 9, 0, 1),
        ]);
        text.extend(RETURN);
        text
    }

    #[test]
    fn accepts_the_skeleton_subset() {
        let bytes = object(&body(), &[[28, 0, 32]], &[[1, 0, 32]]);
        let v = verify(&bytes).unwrap();
        assert_eq!(v.target, Target::LinuxPpc64le);
        assert_eq!(v.metadata.arity, 0..=0);
        assert_eq!(v.metadata.frame.size, 64);
        assert!(matches!(v.patches[..], [(28, Destination::Local(32))]));
    }

    /// A body whose Before state for operation 1 leaves for T1 through
    /// a frame exit naming HOMES restored homes.
    fn exiting(homes: u32) -> Vec<u32> {
        let mut text = body()[..9].to_vec();
        text.push(reserve(64));
        text.extend(DEOPT);
        text.push(d_form(14, 3, 0, homes));
        text.extend(FAR_LINK);
        text.push(FAR_ADDIS);
        text.extend(FAR_BRANCH);
        text.push(0x4e800020);
        text
    }

    #[test]
    fn frame_exits_restore_the_t1_frame() {
        let fixups = [[28, 0, 32], [64, EXIT_BEFORE, 1]];
        let bytes = object(&exiting(3), &fixups, &[[1, 0, 36]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(
            v.patches[1],
            (64, Destination::Resume(1, Phase::Before, Some(24)))
        ));
        // More homes than the body has, and a missing deoptimization count.
        assert!(verify(&object(&exiting(4), &fixups, &[[1, 0, 36]])).is_err());
        let mut uncounted = exiting(3);
        uncounted[11] = d_form(14, 14, 14, 2);
        assert!(verify(&object(&uncounted, &fixups, &[[1, 0, 36]])).is_err());
        // The exit belongs to a state that precedes the entire sequence.
        assert!(verify(&object(&exiting(3), &fixups, &[[1, 0, 40]])).is_err());
        assert!(verify(&object(&exiting(3), &fixups, &[[2, 0, 36]])).is_err());
        // A specialized exit needs only the count and the far branch.
        let mut specialized = exiting(3);
        specialized.remove(13);
        let bytes = object(&specialized, &[[28, 0, 32], [60, 4, 1]], &[[1, 0, 36]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(v.patches[1], (60, Destination::Resume(1, Phase::Before, None))));
        assert!(verify(&object(&exiting(3), &[[28, 0, 32], [64, 4, 1]], &[[1, 0, 36]])).is_err());
    }

    #[test]
    fn leaves_load_roots_into_allocatable_registers() {
        // BCL; MFLR r4; ADDIS r4,r4,0; LD r4,0(r4) keeps a symbol in an
        // allocated register.
        let mut text = body()[..9].to_vec();
        text.extend([BCL_NEXT, 0x7c8802a6, d_form(15, 4, 4, 0), ld(4, 4, 0), 0x4e800020]);
        let bytes = object(&text, &[[28, 0, 32], [44, 2, 7]], &[[1, 0, 32]]);
        let v = verify(&bytes).unwrap();
        assert!(matches!(v.patches[1], (44, Destination::Symbol(7))));
        // r12 is the scratch, outside the register bank.
        text[9..13].copy_from_slice(&[BCL_NEXT, 0x7d8802a6, d_form(15, 12, 12, 0), ld(12, 12, 0)]);
        assert!(verify(&object(&text, &[[28, 0, 32], [44, 2, 7]], &[[1, 0, 32]])).is_err());
    }

    /// A counter for operation zero ahead of the body.
    fn counted() -> Vec<u32> {
        let mut text = body()[..9].to_vec();
        text.extend(FAR_LINK);
        text.extend([
            FAR_ADDIS, 0x39ce0000, 0x81ee0000, 0x2c0fffff, 0x4182000c, 0x39ef0001, 0x91ee0000,
        ]);
        text.push(0x4e800020);
        text
    }

    #[test]
    fn entry_counters_precede_every_state() {
        let end = 4 * (counted().len() as u32 - 1);
        let fixups = [[28, 0, end], [44, PROFILE_ENTRY, 0]];
        let states = [[1, 0, end]];
        let bytes = object(&counted(), &fixups, &states);
        let v = verify(&bytes).unwrap();
        assert!(matches!(
            v.patches[1],
            (44, Destination::Profile { kind: PROFILE_ENTRY, operation: 0 })
        ));
        // Only operation zero, before the first state, and only the
        // unsampled shape for an unsampled kind.
        let other = [[28, 0, end], [44, PROFILE_ENTRY, 1]];
        assert!(verify(&object(&counted(), &other, &states)).is_err());
        assert!(verify(&object(&counted(), &fixups, &[[1, 0, 36]])).is_err());
        let branch = [[28, 0, end], [44, PROFILE_BRANCH, 0]];
        assert!(verify(&object(&counted(), &branch, &states)).is_err());
        // A sample call needs a sampled site in front of it.
        let sample = [[28, 0, end], [44, PROFILE_SAMPLE, end]];
        assert!(verify(&object(&counted(), &sample, &states)).is_err());
    }

    #[test]
    fn sampled_profile_sites_call_their_stub() {
        let mut text = body()[..9].to_vec();
        text.extend(FAR_LINK);
        text.extend([
            FAR_ADDIS, 0x39ce0000, 0x81ee0000, 0x2c0fffff, 0x4182001c, 0x39ef0001, 0x91ee0000,
            0x800e0004, 0x7c0f0040, 0x41800008, BL,
        ]);
        text.push(0x4e800020);
        let stub = 4 * (text.len() as u32 - 1);
        let fixups = [[28, 0, stub], [44, PROFILE_BRANCH, 1], [84, PROFILE_SAMPLE, stub]];
        let states = [[1, 0, 36]];
        let bytes = object(&text, &fixups, &states);
        let v = verify(&bytes).unwrap();
        assert!(matches!(
            v.patches[1],
            (44, Destination::Profile { kind: PROFILE_BRANCH, operation: 1 })
        ));
        // The saturation skip of an unsampled site, a missing stub call
        // and a site for another operation.
        let mut bad = text.clone();
        bad[15] = 0x4182000c;
        assert!(verify(&object(&bad, &fixups, &states)).is_err());
        assert!(verify(&object(&text, &fixups[..2], &states)).is_err());
        assert!(verify(&object(&text, &fixups, &[[2, 0, 36]])).is_err());
    }

    /// A checkpoint for operation 1 whose transfer and skips reach the
    /// landing at the final return.
    fn checkpointed() -> Vec<u32> {
        let mut text = body()[..9].to_vec();
        text.extend([
            ld(12, 30, EXEC_CHECKPOINT),
            cmpdi(12, 0),
            UNLESS_EQ,
            B,
            mr(3, 30),
            mr(4, 31),
            BCL_NEXT,
            0x7ca802a6,
            d_form(14, 5, 5, 0),
            MTCTR_R12,
            BCTRL,
            d_form(10, 1, 3, 1),
            UNLESS_EQ,
            B,
            UNLESS_LO,
            B,
            0x7c6903a6,
            0x4e800420,
        ]);
        text.push(0x4e800020);
        text
    }

    #[test]
    fn checkpoints_land_beyond_their_branch() {
        let back = 36 + CHECKPOINT_RETURN;
        let landing = back + CHECKPOINT_LANDING;
        let fixups = [
            [28, 0, landing],
            [48, 0, landing],
            [68, 7, back],
            [back + 8, 0, landing],
            [back + 16, 0, landing],
        ];
        let calls = [0x8000_0000 | back];
        let states = [[1, 0, 36]];
        let bytes = mapped(&checkpointed(), &fixups, &calls, &states);
        let v = verify(&bytes).unwrap();
        let point = &v.metadata.checkpoints[0];
        assert_eq!(
            (point.operation, point.phase, point.return_pc, point.landing),
            (1, Phase::Before, back, landing)
        );
        // Each skip must reach the landing, the state must start the
        // block, and an after-call checkpoint needs a packet state.
        for (at, field, value) in [(1, 2, landing - 4), (4, 2, landing - 4), (2, 1, 8)] {
            let mut bad = fixups;
            bad[at][field] = value;
            assert!(verify(&mapped(&checkpointed(), &bad, &calls, &states)).is_err());
        }
        assert!(verify(&mapped(&checkpointed(), &fixups, &calls, &[[1, 0, 40]])).is_err());
        // Another execution field.
        let mut bad = checkpointed();
        bad[9] = ld(12, 30, EXEC_CHECKPOINT + 8);
        assert!(verify(&mapped(&bad, &fixups, &calls, &states)).is_err());
    }

    #[test]
    fn rejects_shapes_outside_the_subset() {
        let text = body();
        // Misaligned target, a non-branch site and an unknown kind.
        for fix in [[28, 0, 30], [24, 0, 32], [28, 2, 32]] {
            assert!(verify(&object(&text, &[fix], &[[1, 0, 32]])).is_err());
        }
        // A wrong frame size, a changed link and a filled branch field.
        for (at, insn) in [(4, reserve(48)), (3, 0x3be1ffe0), (7, B | 8)] {
            let mut bad = text.clone();
            bad[at] = insn;
            assert!(verify(&object(&bad, &[[28, 0, 32]], &[[1, 0, 32]])).is_err());
        }
        // Only known phases, at aligned and ordered PCs.
        assert!(verify(&object(&text, &[[28, 0, 32]], &[[1, 5, 32]])).is_err());
        assert!(verify(&object(&text, &[[28, 0, 32]], &[[1, 0, 30]])).is_err());
    }

    #[test]
    fn decodes_constants_and_home_accesses() {
        assert_eq!(constant(&[d_form(14, 14, 0, 5)], 14), Some((5, 1)));
        // LIS r14,0x3fff; ORI r14,r14,0xffff.
        assert_eq!(
            constant(&[0x3dc03fff, 0x61ceffff], 14),
            Some((0x3fff_ffff, 2))
        );
        // LIS, ORI, SLDI 32, ORIS, ORI.
        assert_eq!(
            constant(
                &[0x3c601234, 0x60635678, 0x786307c6, 0x64639abc, 0x6063def0],
                3
            ),
            Some((0x1234_5678_9abc_def0, 5))
        );
        // LI r3,-2.
        assert_eq!(constant(&[0x3860fffe], 3), Some((u64::MAX - 1, 1)));
        // STD r3,-8(r31) is home 0; STD r3,-264(r31) is home 32.
        assert_eq!(home_store(&[0xf87ffff8], 3), Some(1));
        assert_eq!(home_access(&[0xf87ffef8], 40, false, 3), Some(32));
        assert_eq!(home_store(&[0xf87ffff8], 0), None);
        assert_eq!(home_access(&[0xe95ffff8], 1, true, 10), Some(0));
    }
}
