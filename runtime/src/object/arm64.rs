// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux AArch64 template subset in the EGC1 envelope. The text holds
//! little-endian A64 words. A fixup names a whole instruction word whose
//! immediate field is still zero. Anything outside the accepted subset
//! is rejected, never guessed.
use super::{
    Destination, Header, LoadError, Phase, Resume, Verified, fixup,
    risc::{self, Fixups, Isa},
    words,
};
use crate::{
    abi::*,
    osr::Entry,
    verify::{Site, Target},
};
use std::collections::HashSet;
use std::ops::RangeInclusive;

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

struct Arm64 {
    code: Vec<u32>,
    size: u32,
}

impl Arm64 {
    /// MOVZ X16,#(SIZE/16); SUB SP,X29,X16,UXTX #4.
    fn restore(&self) -> [u32; 2] {
        [movz(16, self.size / 16), RESTORE]
    }

    /// The word after the status test of the call that returns to word
    /// AT. The test may follow a stack restore.
    fn status_end(&self, at: usize) -> Option<usize> {
        let code = &self.code;
        let cleanup = if code.get(at..at + 2) == Some(&self.restore()) {
            2
        } else {
            0
        };
        (code.get(at + cleanup) == Some(&0xb5000008)).then_some(at + cleanup + 1)
    }

    /// The entry's argument counts and the fields of its count branches.
    /// The walker relies on the exact link sequence and frame size. Both
    /// precede the full count check and any access to incoming words.
    fn entry(&self, h: &Header) -> Result<(RangeInclusive<u32>, Vec<u32>), LoadError> {
        let code = &self.code;
        if code.get(..4) != Some(&[LINK[0], LINK[1], movz(16, h.size / 16), RESERVE]) {
            return Err(LoadError::Format);
        }
        let count = |value: u64| u32::try_from(value).map_err(|_| LoadError::Format);
        if h.ranged {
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
            let arity = h.ranged_arity(count(min)?, count(max)?)?;
            Ok((arity, vec![4 * low as u32, 4 * high as u32]))
        } else {
            let (arity, n) = count_compare(&code[4..]).ok_or(LoadError::Format)?;
            if code.get(4 + n) != Some(&0x54000001) {
                return Err(LoadError::Format);
            }
            Ok((h.fixed_arity(count(arity)?)?, vec![4 * (4 + n) as u32]))
        }
    }
}

impl Isa for Arm64 {
    const TARGET: Target = Target::LinuxArm64;
    const ALIGN: u32 = 4;
    // MOVZ X16 holds SIZE/16.
    const FRAME_LIMIT: u32 = 16 << 16;
    // CBNZ X0 to the transfer exit.
    const POLL_STATUS: u32 = 0;
    const POLL_LANDING: u32 = 4;
    // ADRP; ADD X16; BR X16.
    const EXIT_TAIL: u32 = 12;
    const CHECKPOINT_RETURN: u32 = CHECKPOINT_RETURN;
    // CBZ X16, then B.EQ transfer and B.LO landing.
    const CHECKPOINT_SKIP: u32 = 4;
    const CHECKPOINT_TRANSFER: u32 = 4;
    const CHECKPOINT_CONTINUE: u32 = 8;

    fn exit_span(ranged: bool) -> u32 {
        4 * exit_span(ranged) as u32
    }

    fn result_start(&self, ret: u32) -> Option<u32> {
        self.status_end(ret as usize / 4).map(|at| 4 * at as u32)
    }

    fn forwards(&self, start: u32) -> bool {
        let at = start as usize / 4;
        self.code.get(at..at + RETURN.len()) == Some(&RETURN)
    }

    // The poll's CBZ over a disabled poll, if any, and its status CBNZ.
    fn poll_branches(&self, ret: u32) -> [u32; 2] {
        if poll_skip(self.code[ret as usize / 4 - 5]) {
            [ret - 20, ret]
        } else {
            [ret, ret]
        }
    }

    fn symbol_dispatch(&self, patches: &[(u32, Destination)], start: u32, call: u32) -> Option<()> {
        symbol_dispatch(&self.code, patches, start, call, self.size)
    }

    fn result(
        &self,
        _: u32,
        start: u32,
        pc: u32,
        homes: u32,
    ) -> Option<(bool, Option<(u32, u32)>)> {
        let result = self.code.get(start as usize / 4..pc as usize / 4)?;
        let packet = result == CAPTURE;
        (packet || home_store(result, homes) == Some(result.len())).then_some((packet, None))
    }

    fn osr_source(&self, operation: u32, pc: u32, homes: u32) -> Result<Entry, LoadError> {
        osr_source(operation, pc, homes, &self.code)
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
        osr_target(operation, pc, total, ranged, &self.code, patches, states)
    }
}

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut envelope = risc::envelope::<Arm64>(bytes)?;
    let isa = Arm64 {
        code: words(envelope.text),
        size: envelope.header.size,
    };
    let (arity, arity_fields) = isa.entry(&envelope.header)?;
    let Header {
        homes, ranged, len, ..
    } = envelope.header;
    let code = &isa.code;
    let mut fx = Fixups::default();
    for _ in 0..envelope.fixes {
        let (pos, kind, value, expected) = fx.next(&mut envelope.r, len, 4)?;
        let at = pos as usize / 4;
        let insn = code[at];
        let local = value < len && value.is_multiple_of(4);
        let destination = match kind {
            fixup::LOCAL if local && relative_branch(insn) => Destination::Local(value),
            // Assigned leaves load a root into an allocatable register.
            fixup::SYMBOL | fixup::STRING | fixup::LITERAL
                if insn & 31 != 0
                    && ARM64_ROOT_MASK & (1 << (insn & 31)) != 0
                    && root_load(code, at, insn & 31) =>
            {
                super::root(kind, value)
            }
            // Roots load into X0 and go straight to a home.
            fixup::SYMBOL | fixup::STRING | fixup::LITERAL | FUNCTION_SLOT
                if root_load(code, at, 0) && home_store(&code[at + 2..], homes).is_some() =>
            {
                super::root(kind, value)
            }
            // A named call loads the callable from its slot into X7 and
            // calls the entry it holds.
            fixup::CALL_SLOT
                if root_load(code, at, 7)
                    && code.get(at + 2..at + 4) == Some(&CALL)
                    && isa.status_end(at + 4).is_some() =>
            {
                fx.sites.push((pos + 16, Site::Return));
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
                    fx.required = Some((pos + 4, PROFILE_INVOKE));
                    call += PROFILE_SITE;
                }
                if code.get(call..call + 2) != Some(&CALL) || isa.status_end(call + 2).is_none() {
                    return Err(LoadError::Fixup);
                }
                fx.sites.push((4 * (call + 2) as u32, Site::Return));
                fx.symbol_calls.push((value, pos + 4));
                Destination::Local(value)
            }
            // poll and runtime_error receive the exact mapped return
            // address. Both can enter nested Lisp and trigger collection.
            // Assigned T2 saves register roots after the CBZ and reloads
            // the helper directly before the arguments.
            fixup::POLL_RETURN
                if adr(insn, 2)
                    && value == pos + 8
                    && at >= 4
                    && code[at - 2..at] == POLL_ARGS
                    && (code[at - 3] == ldr(16, 28, EXEC_POLL)
                        || code[at - 3] == ldr(16, 28, EXEC_RUNTIME_ERROR)
                        || (code[at - 4] == ldr(16, 28, EXEC_POLL) && poll_skip(code[at - 3])))
                    && code.get(at + 1) == Some(&BLR_X16)
                    && code.get(at + 2) == Some(&0xb5000000) =>
            {
                fx.sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            // A sampled call profiles the loaded callable, then calls it.
            PROFILE_SLOT
                if root_load(code, at, 7)
                    && code.get(at + 2) == Some(&0x90000010)
                    && profile_site(&code[at + 3..], true)
                    && code.get(at + 2 + PROFILE_SITE..at + 4 + PROFILE_SITE) == Some(&CALL)
                    && isa.status_end(at + 4 + PROFILE_SITE).is_some() =>
            {
                fx.sites
                    .push((4 * (at + 4 + PROFILE_SITE) as u32, Site::Return));
                fx.required = Some((pos + 8, PROFILE_CALL));
                Destination::Slot(value)
            }
            PROFILE_ENTRY | PROFILE_BACKEDGE | PROFILE_CALL | PROFILE_BRANCH | PROFILE_TAGS
            | PROFILE_LAYOUT | PROFILE_TRIPS | PROFILE_INVOKE
                if insn == 0x90000010 =>
            {
                let shaped = |sampled| profile_site(&code[at + 1..], sampled);
                fx.profile(pos, kind, value, shaped, 40)?
            }
            PROFILE_SAMPLE if local && insn == 0x94000000 => Destination::Local(value),
            // A checkpoint probe passes the exact mapped return.
            fixup::CHECKPOINT_BEFORE | fixup::CHECKPOINT_AFTER_CALL
                if adr(insn, 2) && value == pos + 8 && checkpoint_block(code, at) =>
            {
                fx.checkpoint(kind, value, CHECKPOINT_LANDING)
            }
            // Specialized exits restore canonical homes, count the
            // deoptimization and resume the pinned T1 body.
            fixup::DEOPT
                if at >= 3
                    && code[at - 3..at] == DEOPT
                    && insn == 0x90000010
                    && code.get(at + 1..at + 3) == Some(&FAR_BRANCH) =>
            {
                Destination::Resume(value, Phase::Before, None)
            }
            // An inline guard loads the callee's slot into X9 and the
            // pinned expected callable into X16, then compares them.
            fixup::GUARD_SLOT if root_load(code, at, 9) && root_load(code, at + 2, 16) => {
                fx.required = Some((pos + 8, fixup::GUARD_EXPECTED));
                Destination::Slot(value)
            }
            fixup::GUARD_EXPECTED
                if expected
                    && root_load(code, at, 16)
                    && code.get(at + 2) == Some(&0xeb10013f)
                    && code.get(at + 3) == Some(&0x54000001) =>
            {
                fx.expected(value)?
            }
            // Assigned frame exits restore the T1 frame and resume the
            // pinned T1 body.
            EXIT_BEFORE | EXIT_AFTER_CALL | EXIT_AFTER_POLL => {
                let extent = exit_extent(code, at, ranged, homes)?;
                Destination::Resume(value, risc::exit_phase(kind), Some(extent))
            }
            _ => return Err(LoadError::Fixup),
        };
        fx.patches.push((pos, destination));
    }
    risc::finish(&isa, envelope, arity, &arity_fields, fx)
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
    fn rejects_what_the_shared_checks_reject() {
        let text = body();
        let check = |fixups: &[[u32; 3]], states: &[[u32; 3]]| {
            verify(&object(&text, fixups, states)).map(|_| ())
        };
        let arity = [20, 0, 28];
        // The arity branch needs its local fixup, and fixups are ordered.
        assert!(matches!(check(&[], &[[1, 0, 24]]), Err(LoadError::Fixup)));
        assert!(matches!(
            check(&[arity, arity], &[[1, 0, 24]]),
            Err(LoadError::Fixup)
        ));
        // States have distinct keys. An AfterPoll landing needs a mapped
        // poll, an AfterCall landing a call and a loop header its
        // checkpoint.
        for state in [[1, 0, 28], [1, 2, 28], [1, 1, 28], [1, 3, 24]] {
            assert!(matches!(
                check(&[arity], &[[1, 0, 24], state]),
                Err(LoadError::Resume)
            ));
        }
        // No states, a missing identity and a trailing byte.
        assert!(matches!(check(&[arity], &[]), Err(LoadError::Format)));
        let mut bytes = object(&text, &[arity], &[[1, 0, 24]]);
        bytes[28..32].fill(0);
        assert!(matches!(verify(&bytes), Err(LoadError::Format)));
        let mut bytes = object(&text, &[arity], &[[1, 0, 24]]);
        bytes.push(0);
        assert!(matches!(verify(&bytes), Err(LoadError::Bounds)));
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
