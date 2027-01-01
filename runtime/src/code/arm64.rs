// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux AArch64 bootstrap transport. The Lisp encoder resolves local branches.
//! The window owns named linkage, revocation and executable publication.
use super::*;
use crate::verify::{Frame, Location, Map, Site, Target, maps};
use std::collections::{BTreeMap, BTreeSet};

/// Replay a nonfinite operation with fresh sticky flags. EGCL_ENTER
/// masks hardware exceptions. FPSR distinguishes invalid arithmetic
/// from quiet NaN propagation and overflow from an infinite input.
#[cfg(target_os = "linux")]
pub(super) fn calculate(mask: u32, op: usize, a: u64, b: u64, double: bool) -> Result<u64, u32> {
    macro_rules! binary {
        ($instruction:literal, $width:literal) => {{
            let result: u64;
            let flags: u64;
            // SAFETY: no call or poll can intervene between clearing FPSR
            // and restoring it. FPCR and the host signal handlers are untouched.
            unsafe {
                std::arch::asm!(
                    "mrs {saved}, fpsr",
                    "msr fpsr, xzr",
                    concat!($instruction, " {x:", $width, "}, {x:", $width, "}, {y:", $width, "}"),
                    "mrs {flags}, fpsr",
                    "msr fpsr, {saved}",
                    saved = out(reg) _, flags = out(reg) flags,
                    x = inout(vreg) a => result, y = in(vreg) b,
                    options(nostack, preserves_flags),
                );
            }
            // Map IOC, DZC, OFC to the Lisp mask bits 1, 4, 8.
            let fault = ((flags & 1) | ((flags & 6) << 1)) as u32 & mask;
            if fault == 0 { Ok(result) } else { Err(fault) }
        }};
    }
    match (op, double) {
        (0, true) => binary!("fadd", "d"),
        (1, true) => binary!("fsub", "d"),
        (2, true) => binary!("fdiv", "d"),
        (5, true) => binary!("fmul", "d"),
        (0, false) => binary!("fadd", "s"),
        (1, false) => binary!("fsub", "s"),
        (2, false) => binary!("fdiv", "s"),
        (5, false) => binary!("fmul", "s"),
        _ => unreachable!(),
    }
}

// macOS traps reads of CTR_EL0, so the system cleans and invalidates.
#[cfg(target_os = "macos")]
pub(super) unsafe fn sync_text(begin: *mut u8, end: *mut u8) {
    unsafe extern "C" {
        fn sys_icache_invalidate(start: *mut u8, len: usize);
    }
    unsafe { sys_icache_invalidate(begin, end.addr() - begin.addr()) };
    unsafe { std::arch::asm!("isb") };
}

// Clean writes to the point of unification, then invalidate each
// instruction line and synchronize this thread.
//
// Other threads may be running Lisp on other cores. They need no ISB of
// their own, because code installation keeps three rules:
// - Text is written only while its pages are not executable, and this
//   runs before they become executable and before any entry that
//   reaches them is published. No core can have fetched the old bytes.
// - Executable text is never changed in place. Polls and revocation
//   change data words instead.
// - Text addresses are never reused. The code window only grows.
// DC CVAU and IC IVAU apply to every core in the Inner Shareable domain.
// Code that breaks a rule, for example by patching a call site that
// another thread may be executing, must also synchronize every other
// core: membarrier(MEMBARRIER_CMD_PRIVATE_EXPEDITED_SYNC_CORE), or a
// stopped world whose threads resume through the kernel.
#[cfg(not(target_os = "macos"))]
pub(super) unsafe fn sync_text(begin: *mut u8, end: *mut u8) {
    use std::arch::asm;
    let ctr: usize;
    unsafe {
        asm!("mrs {}, ctr_el0", out(reg) ctr);
        // IDC: data is coherent with instruction fetch at the point of
        // unification, so no clean is needed. The DSB still completes the
        // writes before the instruction side can see them.
        if ctr & CTR_IDC == 0 {
            let dline = 4usize << ((ctr >> 16) & 15);
            for p in ((begin.addr() & !(dline - 1))..end.addr()).step_by(dline) {
                asm!("dc cvau, {}", in(reg) p);
            }
        }
        asm!("dsb ish");
        // DIC: instruction caches need no invalidation. The ISB still
        // discards instructions this thread has already fetched.
        if ctr & CTR_DIC == 0 {
            let iline = 4usize << (ctr & 15);
            for p in ((begin.addr() & !(iline - 1))..end.addr()).step_by(iline) {
                asm!("ic ivau, {}", in(reg) p);
            }
            asm!("dsb ish");
        }
        asm!("isb");
    }
}

// CTR_EL0 bits that make each half of the maintenance unnecessary.
#[cfg(not(target_os = "macos"))]
const CTR_IDC: usize = 1 << 28;
#[cfg(not(target_os = "macos"))]
const CTR_DIC: usize = 1 << 29;

fn words(bytes: &[u8]) -> Result<Vec<u32>, LoadError> {
    if !bytes.len().is_multiple_of(4) {
        return Err(LoadError::Format);
    }
    Ok(crate::object::words(bytes))
}

const fn helper_load(offset: u32) -> u32 {
    0xf9400389 | ((offset / 8) << 10) // LDR X9,[X28,#offset]
}

// Verify a BLR X9 poll independently of its map. The disabled branch
// must skip both halves of the same register-to-root transfer.
fn poll_sequence(before: &[u32], after: &[u32], homes: u32, revocable: bool) -> bool {
    let [prefix @ .., 0xaa1c03e0, 0xaa1d03e1, 0x10000042] = before else {
        return false;
    };
    let [0xaa0003e8, transfer, reloads @ ..] = after else {
        return false;
    };
    if transfer & 0xff00001f != 0xb5000008 {
        return false;
    }
    let mut regs = Target::LinuxArm64.root_mask();
    let mut slots = 0u32;
    for (n, &store) in prefix.iter().rev().enumerate() {
        if store == 0xb40000e9 + ((n as u32) << 6) {
            return prefix[..prefix.len() - n - 1].ends_with(&[helper_load(EXEC_POLL)])
                && reloads.len() >= n
                // Enabled and disabled paths join after the last reload.
                // The ordinary relocation pass checks LDR, CBZ and the
                // matching kind-2 record at this exact ADRP.
                && (!revocable || reloads[n..].starts_with(&[0x90000009, 0xf9400129]))
                && prefix[prefix.len() - n..]
                    .iter()
                    .zip(reloads)
                    .all(|(&save, &load)| load == save | 0x00400000);
        }
        let reg = 1 << (store & 31);
        let offset = 512 - ((store >> 12) & 511);
        if store & 0xffe00fe0 != 0xf80003a0
            || regs & reg == 0
            || offset > homes * 8
            || !offset.is_multiple_of(8)
        {
            return false;
        }
        let slot = 1 << (offset / 8 - 1);
        if slots & slot != 0 {
            return false;
        }
        regs &= !reg;
        slots |= slot;
    }
    false
}

// Move the three results and count to the C ABI without losing X0-X2.
const CAPTURE: [u32; 7] = [
    0xaa0203e4,
    0xaa0603e3,
    0xaa0103e2,
    0xaa0003e1,
    0xaa1c03e0,
    helper_load(EXEC_CAPTURE),
    0xd63f0120,
];

struct Unit {
    definition: u32,
    revision: u32,
    arity: u32,
    minimum: Option<u32>,
    has_rest: bool,
    homes: u32,
}

const SAMPLE_WORDS: usize = 10;

// Decode sampling sites independently of the relocation records.
// All use a forward BL to a private noncollecting leaf.
fn sample_kind(code: &[u32]) -> Option<u32> {
    let [
        0x90000011,
        0x91000231,
        source,
        0x29402e2a,
        0x3100054a,
        0x540000a2,
        0xb900022a,
        0x6b0b015f,
        0x54000043,
        call,
        ..,
    ] = code
    else {
        return None;
    };
    if call >> 25 != 0x4a {
        return None;
    }
    let stub = code.get(9 + (call & 0x1ffffff) as usize..)?;
    let seed = 0xb940022b | ((PROFILE_SEED / 4) << 10);
    match *source {
        0x5280026c if stub.first() == Some(&0xf84150f0) => Some(19), // LDUR version from X7
        0x5280028c if stub.first() == Some(&0x92400c30) => Some(20), // AND low tag of X1
        0x2a0f03ec if stub.first() == Some(&seed) => Some(17),
        0x2a1f03ec
            if stub.starts_with(&[
                0xf100081f, 0x1a8c358c, 0xf100201f, 0x1a8c358c, 0xf100801f, 0x1a8c358c, seed,
            ]) =>
        {
            Some(18)
        }
        _ => None,
    }
}

fn frame_size(total: u32, ranged: bool) -> u32 {
    (8 * (total + u32::from(ranged))).next_multiple_of(16)
}

// LDUR/STUR X7,[X29,#-8*(home+1)]. Only canonical Lisp homes can
// publish a captured function or supply an indirect call target.
fn callable_home(op: u32, load: bool, homes: u32) -> bool {
    let opcode = if load { 0xf84003a7 } else { 0xf80003a7 };
    let offset = 512 - ((op >> 12) & 511);
    op & !0x1ff000 == opcode && offset.is_multiple_of(8) && offset <= homes * 8
}

fn computed_call(code: &[u32], call: usize, homes: u32) -> bool {
    // A callable goes straight to the entry load. Every other tag
    // takes the symbol path, which must rejoin this exact call.
    let [.., load, 0x92400ce9, 0xf1000d3f, miss, 0xf84050e9] = &code[..call] else {
        return false;
    };
    let slow = call - 2 + ((miss >> 5) & 0x7ffff) as usize;
    let Some(resolver) = code.get(slow..slow + 13) else {
        return false;
    };
    let error = |site: usize, opcode: u32, offset| {
        let branch = resolver[site];
        let dest = slow + site + ((branch >> 5) & 0x7ffff) as usize;
        branch & 0xff00001f == opcode
            && code.get(dest..).is_some_and(|tail| {
                tail.starts_with(&[helper_load(offset), 0xf9000389 | ((EXEC_PENDING / 8) << 10)])
            })
    };
    callable_home(*load, true, homes)
        && miss & 0xff00001f == 0x54000001
        && resolver[..2] == [0xf9401388, 0xeb0800ff] // NIL
        && error(2, 0x54000000, EXEC_UNDEFINED_FUNCTION)
        && resolver[3] == 0xf1001d3f // heap tag
        && error(4, 0x54000001, EXEC_TYPE_ERROR)
        && resolver[5..7] == [0xb85f90e9, 0x7100093f] // symbol layout
        && error(7, 0x54000001, EXEC_TYPE_ERROR)
        && resolver[8] == 0xf84010e7 // linkage address
        && error(9, 0xb4000007, EXEC_UNDEFINED_FUNCTION)
        && resolver[10] == 0xf94000e7 // current callable
        && error(11, 0xb4000007, EXEC_UNDEFINED_FUNCTION)
        && resolver[12] == 0x14000000 | ((call as u32).wrapping_sub(slow as u32 + 13) & 0x03ffffff)
}

fn resize_sp(size: u32) -> u32 {
    0xd10003bf | (size << 10)
}

fn ranged_resize(size: u32) -> [u32; 3] {
    [0xf94003e9, resize_sp(size), 0xf90003e9]
}

// Derive the required maps independently from the emitted call sequences.
// Offsets in .egcl are relative to the whole unit, PCs in Metadata to one body.
impl Unit {
    fn check_entry(&self, code: &[u32], total: u32) -> Option<usize> {
        let store = |slot: u32, reg: u32| 0xf80003a0 | ((512 - 8 * (slot + 1)) << 12) | reg;
        let cmp = |count: u32| 0xf10000df | count << 10;
        let mut init = code.get(3..)?;
        let mut skips = Vec::new();
        let positional = if let Some(min) = self.minimum {
            let max = self.arity - 1;
            let [low, lo, high, hi, tail @ ..] = init else {
                return None;
            };
            // Both forward branches must reach the same arity failure.
            let failure = 4 + ((lo >> 5) & 0x7ffff) as usize;
            let (bound, branch) = if self.has_rest {
                (0xd340fcc9 | COUNT_LIMIT.trailing_zeros() << 16, 0xb5000009)
            } else {
                (cmp(max), 0x54000008)
            };
            if *low != cmp(min)
                || lo & 0xff00001f != 0x54000003
                || *high != bound
                || hi & 0xff00001f != branch
                || failure != 6 + ((hi >> 5) & 0x7ffff) as usize
                || !code.get(failure..)?.starts_with(&[
                    helper_load(EXEC_ARITY_ERROR),
                    0xf9000389 | ((EXEC_PENDING / 8) << 10),
                ])
            {
                return None;
            }
            init = tail.strip_prefix(&[0xf90003e6, 0x8b0600c9, store(max, 9)])?;
            for i in min..total {
                if i != max {
                    init = init.strip_prefix(&[store(i, 31)])?;
                }
            }
            max
        } else {
            init = init.strip_prefix(&[cmp(self.arity)])?;
            if init.first()? & 0xff00001f != 0x54000001 {
                return None;
            }
            init = &init[1..];
            self.arity
        };
        for i in 0..positional {
            if self.minimum.is_some_and(|min| i >= min) {
                init = init.strip_prefix(&[cmp(i)])?;
                skips.push(init);
                init = init.get(1..)?;
            }
            let src = if i < 6 {
                i
            } else {
                if self.has_rest {
                    if i == 6 {
                        // X10 addresses the first overflow word, either on
                        // the caller stack or in the packed argument vector.
                        init = init.strip_prefix(&[
                            0x910043aa,
                            cmp(STACK_ARGUMENT_LIMIT),
                            0x54000069,
                            0xf940014a,
                            0x9100254a,
                        ])?;
                    }
                    init = init.strip_prefix(&[0xf9400149 | ((i - 6) << 10)])?;
                } else {
                    init = init.strip_prefix(&[0xf94003a9 | ((i - 4) << 10)])?;
                }
                9
            };
            init = init.strip_prefix(&[store(i, src)])?;
        }
        for branch in skips {
            let delta = (branch.len() - init.len()) as u32;
            if branch[0] != 0x54000000 | delta << 5 {
                return None;
            }
        }
        if self.has_rest && self.arity < self.homes {
            // Optional closure environment spill precedes the rest helper,
            // which is free to overwrite the callable register.
            let env = 0xf84000e9 | ((ENVIRONMENT_OFFSET - CALLABLE_TAG) << 12);
            init = init
                .strip_prefix(&[env, store(self.arity, 9)])
                .unwrap_or(init);
        }
        if self.has_rest {
            init = init.strip_prefix(&[
                0xd100c3ff,
                0xa90007e0,
                0xa9010fe2,
                0xa90217e4,
                0x910003e1,
                0x910043a2,
                0xaa0603e3,
                0xd2800004 | (positional << 5),
                0xaa1c03e0,
                helper_load(EXEC_SAVE_REST),
                0xd63f0120,
                0x9100c3ff,
            ])?;
            if init.first()? & 0xff00001f != 0xb5000000 {
                return None;
            }
        }
        if self.minimum.is_none() {
            for i in positional..total {
                init = init.strip_prefix(&[store(i, 31)])?;
            }
        }
        Some(code.len() - init.len())
    }

    fn metadata(
        &self,
        code: &[u32],
        base: u32,
        total: u32,
        records: &[u32],
        exits: &mut BTreeMap<(u32, u32), i64>,
    ) -> Result<Metadata, LoadError> {
        if total < self.homes || total > 32 {
            return Err(LoadError::Bounds);
        }
        let ranged = self.minimum.is_some();
        let size = frame_size(total, ranged);
        if !code.starts_with(&[0xa9bf7bfd, 0x910003fd, 0xd10003ff | size << 10])
            || !code.ends_with(&[0x910003bf, 0xa8c17bfd, 0xd65f03c0])
        {
            return Err(LoadError::Format);
        }
        let entry_end = self.check_entry(code, total).ok_or(LoadError::Format)?;
        let scalar_end = if ranged { size } else { total * 8 };
        let mut sites = Vec::new();
        let mut required = Vec::new();
        let revocable = records.chunks_exact(3).any(|r| r[1] == 2);
        let mut recovery = records.chunks_exact(3).filter(|r| matches!(r[1], 21..=24));
        // Every distinct exit key must have exactly one canonical landing.
        // Several optimized copies may branch to that same continuation.
        if base != 0 {
            for r in recovery.by_ref() {
                let pc = r[0] as i64;
                if pc % 4 != 0
                    || pc < base as i64 + 4 * entry_end as i64
                    || pc >= base as i64 + 4 * code.len() as i64
                    || exits.remove(&(r[1], r[2])) != Some(pc)
                {
                    return Err(LoadError::Resume);
                }
            }
        }
        let mut managed_call = None;
        for (i, &insn) in code.iter().enumerate() {
            let pc = i as u32 * 4;
            if insn >> 26 == 5 {
                let target = i as i64 + ((insn << 6) as i32 >> 6) as i64;
                if target < 0 {
                    return Err(LoadError::Resume);
                }
                if target >= code.len() as i64 {
                    let r = recovery.next().ok_or(LoadError::Resume)?;
                    let size = frame_size(self.homes, ranged);
                    let resized = if ranged {
                        code[..i].ends_with(&ranged_resize(size))
                    } else {
                        code[..i].ends_with(&[resize_sp(size)])
                    };
                    if r[0] != pc
                        || (r[1] == 21) != (r[2] == 0)
                        || !resized
                        || exits
                            .insert((r[1], r[2]), target * 4)
                            .is_some_and(|old| old != target * 4)
                    {
                        return Err(LoadError::Resume);
                    }
                }
            }
            if insn == 0x90000011 {
                let kind = sample_kind(&code[i..]).ok_or(LoadError::Fixup)?;
                if kind == 19 && !code[..i].ends_with(&[0x90000009, 0xf9400127]) {
                    return Err(LoadError::Fixup);
                }
                required.push((pc + base, kind));
            }
            if insn == 0x90000010 {
                if i == 0 || !code[i + 1..].starts_with(&[0x91000210, 0xd61f0200]) {
                    return Err(LoadError::Resume);
                }
                required.push((pc + base, 10));
            }
            if insn == 0x90000009 {
                let kind = match code.get(i + 1) {
                    Some(0xf9400120) => 16, // LDR X0,[X9] from pinned symbol roots

                    Some(0xf9400127)
                        if code[i + 2..].starts_with(&[0x90000009, 0xf9400129, 0xeb0900ff]) =>
                    {
                        8
                    }
                    Some(0xf9400127)
                        if code
                            .get(i + 2)
                            .is_some_and(|&op| callable_home(op, false, self.homes)) =>
                    {
                        FUNCTION_SLOT
                    }
                    Some(0xf9400127) => {
                        // X7 holds the resolved callable throughout sampling.
                        let mut entry = i + 2;
                        if sample_kind(&code[entry..]) == Some(19) {
                            entry += SAMPLE_WORDS;
                        }
                        if !code[entry..].starts_with(&[0xf84050e9, 0xd63f0120]) {
                            return Err(LoadError::Fixup);
                        }
                        managed_call = Some(entry + 1);
                        1
                    }
                    Some(0xf9400129)
                        if code[i + 2..].starts_with(&[0xeb0900ff])
                            && code[..i].ends_with(&[0x90000009, 0xf9400127]) =>
                    {
                        9
                    }
                    Some(0xf9400129)
                        if base == 0
                            && code
                                .get(i + 2)
                                .is_some_and(|op| op & 0xff00001f == 0xb4000009) =>
                    {
                        2
                    }
                    _ => return Err(LoadError::Fixup),
                };
                required.push((pc + base, kind));
            }
            if insn != 0xd63f0120 {
                continue;
            }
            let before = &code[..i];
            let (site, kind) = if managed_call == Some(i) || computed_call(code, i, self.homes) {
                // A transfer must escape before either result consumer runs.
                let Some((&status, mut after)) = code[i + 1..].split_first() else {
                    return Err(LoadError::Format);
                };
                if status & 0xff00001f != 0xb5000008 {
                    return Err(LoadError::Format);
                }
                if after
                    .first()
                    .is_some_and(|op| op & 0xffc003ff == 0x910003ff || *op == resize_sp(size))
                {
                    after = &after[1..]; // reclaim stack arguments
                }
                (
                    Site::Return,
                    if after.starts_with(&CAPTURE) { 5 } else { 3 },
                )
            } else if poll_sequence(before, &code[i + 1..], self.homes, revocable) {
                (Site::Poll, 4)
            } else if before.ends_with(&[
                helper_load(EXEC_CHECKPOINT),
                0xb4000129,
                0xaa1c03e0,
                0xaa1d03e1,
                0x10000042,
            ]) {
                (Site::Poll, 15)
            } else if before.ends_with(&[0xaa1c03e0, helper_load(EXEC_CONTROL)]) {
                // Control records use the native frame pointer as owner.
                let [.., 0xaa1d03e1, action, _, _] = before else {
                    return Err(LoadError::Format);
                };
                if action & !0x1fffe0 != 0xd2800002
                    || !(CTRL_CATCH..=CTRL_END_PROGV).contains(&((action >> 5) & 0xffff))
                {
                    return Err(LoadError::Format);
                }
                if revocable && ((action >> 5) & 0xffff) == CTRL_UNWIND {
                    for (index, row) in code[i + 1..].chunks_exact(3).enumerate() {
                        let [number, 0xeb09001f, branch] = row else {
                            break;
                        };
                        if arm_depth(*number).is_none() || branch & 0xff00001f != 0x54000000 {
                            break;
                        }
                        let at = (i + 3 + 3 * index) as i64;
                        let dest = at + (((branch << 8) as i32 >> 13) as i64);
                        if !usize::try_from(dest)
                            .ok()
                            .and_then(|pc| code.get(pc..))
                            .is_some_and(|tail| {
                                matches!(tail, [0x90000009, 0xf9400129, skip, ..]
                                if skip & 0xff00001f == 0xb4000009)
                            })
                        {
                            return Err(LoadError::Resume);
                        }
                    }
                }
                continue;
            } else if i < entry_end || code[..=i].ends_with(&CAPTURE) {
                continue;
            } else if [
                EXEC_PREPARE,
                EXEC_RESTORE,
                EXEC_INSTANCE,
                EXEC_SYMBOL_CELL,
                EXEC_INSTALL_CODE,
                EXEC_PROCESS_ENV,
                EXEC_STORE_SLOT,
                EXEC_PEEK_PRIMARY,
                EXEC_POP_VALUE,
                EXEC_PACK,
                EXEC_EXTEND_VALUES,
                EXEC_COMBINE,
            ]
            .into_iter()
            .any(|offset| before.ends_with(&[0xaa1c03e0, helper_load(offset)]))
            {
                continue; // packet and allocation helpers cannot poll
            } else if before.ends_with(&[0xf9403389]) {
                continue; // noncollecting arithmetic helper
            } else {
                return Err(LoadError::Format);
            };
            required.push((base + pc + 4, kind));
            sites.push((pc + 4, site));
        }
        if recovery.next().is_some() {
            return Err(LoadError::Resume);
        }
        if !required.into_iter().eq(records
            .chunks_exact(3)
            .filter(|r| !matches!(r[1], 6 | 13 | 14 | 21..=24))
            .map(|r| (r[0], if matches!(r[1], 11 | 12) { 10 } else { r[1] })))
        {
            return Err(LoadError::Fixup);
        }
        let frame = Frame {
            tagged_end: total * 8,
            scalar_end,
            control_end: scalar_end,
            outgoing_bytes: 0,
            size,
            incoming_words: if ranged {
                0
            } else {
                self.arity.saturating_sub(6)
            },
        };
        let live: Vec<_> = (1..=total)
            .map(|n| (Location::Stack(-8 * n as i32), MAP_TAGGED))
            .collect();
        let entries: Vec<_> = sites
            .iter()
            .map(|&(pc, site)| Map {
                pc,
                site,
                live: &live,
            })
            .collect();
        maps(
            Target::LinuxArm64,
            frame,
            code.len() as u32 * 4,
            &sites,
            &entries,
        )
        .map_err(LoadError::Abi)?;
        let pcs = |kind| {
            sites
                .iter()
                .filter_map(|&(pc, s)| (kind == s).then_some(pc))
                .collect()
        };
        Ok(Metadata {
            inline_polls: Vec::new(),
            osr_sources: vec![],
            osr_entries: vec![],
            definition: self.definition,
            revision: self.revision,
            arity: self.minimum.unwrap_or(self.arity)..=if self.has_rest {
                COUNT_LIMIT - 1
            } else {
                self.arity - u32::from(ranged)
            },
            frame,
            polls: pcs(Site::Poll),
            returns: pcs(Site::Return),
            return_masks: vec![],
            poll_masks: vec![],
            rest_start: self.has_rest.then(|| self.arity - 1),
            checkpoints: vec![],
            resumes: resume_points(code, records)?,
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            saved_resumes: None,
        })
    }
}

// Only trusted T1 templates carry operation sites. Derive the parent's
// call PC and count from its verified sequence, never from the inline unit.
fn resume_points(code: &[u32], records: &[u32]) -> Result<Vec<crate::object::Resume>, LoadError> {
    let mut points = vec![];
    let mut ids = BTreeSet::new();
    let load = |op: u32, r: u32| op & !0x1ff000 == 0xf84003a0 | r;
    for (i, r) in records
        .chunks_exact(3)
        .enumerate()
        .filter(|(_, r)| r[1] == 6)
    {
        let pc = r[0];
        if !pc.is_multiple_of(4) || !ids.insert(r[2]) {
            return Err(LoadError::Resume);
        }
        let ops = code.get(pc as usize / 4..).ok_or(LoadError::Resume)?;
        let mut packet = false;
        let mut direct_call = None;
        let following = &records[(i + 1) * 3..];
        let arithmetic = if let [a, b, tail @ ..] = ops {
            let tail = if sample_kind(tail) == Some(20) {
                if !following.starts_with(&[pc + 8, 20, r[2]]) {
                    return Err(LoadError::Resume);
                }
                &tail[SAMPLE_WORDS..]
            } else {
                tail
            };
            load(*a, 1)
                && load(*b, 2)
                && matches!(
                    tail,
                    [
                        0xaa1c03e0,
                        0xd2800003 | 0xd2800023,
                        0xf9403389,
                        0xd63f0120,
                        ..
                    ]
                )
        } else {
            false
        };
        if !arithmetic {
            let [slot, 1, _, tail @ ..] = following else {
                return Err(LoadError::Resume);
            };
            let (tail, span) = match tail {
                [sample, 19, id, rest @ ..]
                    if *id == r[2] && slot.checked_add(8) == Some(*sample) =>
                {
                    (rest, 16 + SAMPLE_WORDS as u32 * 4)
                }
                _ => (tail, 16),
            };
            let [ret, kind @ (3 | 5), _, ..] = tail else {
                return Err(LoadError::Resume);
            };
            if slot.checked_add(span) != Some(*ret) || *slot <= pc {
                return Err(LoadError::Resume);
            }
            let count = code[*slot as usize / 4 - 1];
            if count & !0x1fffe0 != 0xd2800006 {
                return Err(LoadError::Resume);
            }
            let argc = (count >> 5) & 0xffff;
            packet = *kind == 5;
            // The inline path admits register arguments only.
            if argc > 6 {
                return Err(LoadError::Resume);
            }
            let skip = if packet { 5 } else { 0 };
            if *slot - pc != (skip + argc + 1) * 4
                || (packet
                    && (!ops.starts_with(&[
                        0xd2800001,
                        0xaa1c03e0,
                        helper_load(EXEC_PREPARE),
                        0xd63f0120,
                    ]) || ops[4] & 0xff00001f != 0xb5000000))
                || !(0..argc).all(|n| load(ops[(skip + n) as usize], n))
            {
                return Err(LoadError::Resume);
            }
            direct_call = Some((ret - 4, argc));
        }
        points.push(crate::object::Resume {
            operation: r[2],
            primary_register: None,
            pc,
            phase: Phase::Before,
            slot: direct_call.map(|_| records[(i + 1) * 3 + 2]),
            packet,
            direct_bind: false,
            live_results: false,
            direct_call,
        });
    }
    Ok(points)
}

fn inline_targets(
    frames: &[&Body],
    code: &[u32],
    records: &[u32],
) -> Result<std::collections::BTreeMap<u32, usize>, LoadError> {
    let mut targets = std::collections::BTreeMap::new();
    let mut depth = 0;
    let mut next = None;
    let mut guards = vec![];
    let mut pending_slot = None;
    for r in records.chunks_exact(3) {
        let (pc, kind, op) = (r[0], r[1], r[2]);
        if next.is_some_and(|p| p != pc || !matches!(kind, 10..=12)) {
            return Err(LoadError::Resume);
        }
        if kind == 8 && pending_slot.replace(op).is_some() {
            return Err(LoadError::Resume);
        }
        if kind == 9 {
            if frames
                .get(guards.len() + 1)
                .is_none_or(|b| b.metadata.definition != op)
            {
                return Err(LoadError::Resume);
            }
            if pending_slot.is_none()
                || code
                    .get(pc as usize / 4 + 3)
                    .is_none_or(|op| op & 0xff00001f != 0x54000000)
            {
                return Err(LoadError::Resume);
            }
        }
        if !(10..=12).contains(&kind) {
            continue;
        }
        let body = frames.get(depth).ok_or(LoadError::Resume)?;
        let m = &body.metadata;
        let point = m
            .resumes
            .iter()
            .find(|p| p.operation == op)
            .ok_or(LoadError::Resume)?;
        let i = pc as usize / 4;
        let size = m.frame.size;
        let target = if kind == 12 {
            // A guard miss resumes the guarded lookup. Every parent
            // in subsequent chains must refer to that exact call site.
            if let Some(slot) = pending_slot.take() {
                if depth != guards.len() || point.slot != Some(slot) {
                    return Err(LoadError::Resume);
                }
                guards.push(op);
            } else if point.direct_call.is_some() {
                return Err(LoadError::Resume);
            }
            if code[i - 1] != 0xd10003bf | size << 10 {
                return Err(LoadError::Resume);
            }
            depth = 0;
            next = None;
            point.pc
        } else {
            if guards.get(depth) != Some(&op) {
                return Err(LoadError::Resume);
            }
            let (call, argc) = point.direct_call.ok_or(LoadError::Resume)?;
            depth += 1;
            let child = frames.get(depth).ok_or(LoadError::Resume)?;
            let stride = size + 16;
            if !child.metadata.arity.contains(&argc)
                || point.packet != (kind == 11)
                || code[i - 1] != 0x10000089
                || !code[i + 3..].starts_with(&[
                    0xa9007bbd | ((128 - stride / 8) << 15),
                    0xd10003bd | stride << 10,
                ])
            {
                return Err(LoadError::Resume);
            }
            next = Some(pc + 24);
            call
        };
        targets.insert(pc, body.start + target as usize);
    }
    if next.is_some()
        || pending_slot.is_some()
        || (!frames.is_empty() && (guards.len() + 1 != frames.len() || targets.is_empty()))
    {
        return Err(LoadError::Resume);
    }
    Ok(targets)
}

impl Window {
    /// Canonical entry installed alongside an Arm OSR target.
    pub fn arm64_osr_baseline(&self, target: usize) -> Option<usize> {
        self.bodies.get(target)?.osr_baseline
    }

    /// Install one trusted compiler unit and its optional canonical fallback.
    /// This validates transport and maps, not arbitrary native instructions.
    pub fn install_arm64(&mut self, text: &[u8], section: &[u8]) -> Result<usize, LoadError> {
        self.install_arm64_path(text, section, &[])
    }

    /// Original T1 bodies, outermost first, are pinned by this window.
    pub fn install_arm64_path(
        &mut self,
        text: &[u8],
        section: &[u8],
        originals: &[usize],
    ) -> Result<usize, LoadError> {
        self.install_arm64_unit(text, section, originals, None)
    }

    /// Resolve an initial self reference to the paired canonical body.
    /// The slot must be empty until both bodies have been published.
    pub fn install_arm64_recursive(
        &mut self,
        text: &[u8],
        section: &[u8],
        slot: u32,
    ) -> Result<usize, LoadError> {
        if self.slot(slot)?.load(Ordering::Acquire) != 0 {
            return Err(LoadError::Fixup);
        }
        self.install_arm64_unit(text, section, &[], Some(slot))
    }

    fn install_arm64_unit(
        &mut self,
        text: &[u8],
        section: &[u8],
        originals: &[usize],
        initial: Option<u32>,
    ) -> Result<usize, LoadError> {
        let table = words(section)?;
        let &[
            OBJECT_MAGIC,
            target,
            a,
            b,
            c,
            d,
            e,
            definition,
            revision,
            signature,
            homes,
            ref records @ ..,
        ] = table.as_slice()
        else {
            return Err(LoadError::Format);
        };
        Target::LinuxArm64
            .check_versions(target, [a, b, c, d, e])
            .map_err(LoadError::Abi)?;
        // Fixed entries keep their old encoding. Ranged entries reserve
        // the last argument home for the tagged actual count.
        let arity = signature & 0xffff;
        let has_rest = signature >> 31 != 0;
        let minimum = ((signature >> 16) & 0x7fff).checked_sub(1);
        if definition == 0
            || (has_rest && minimum.is_none())
            || minimum
                .is_some_and(|min| min + u32::from(!has_rest) >= arity || !originals.is_empty())
            || revision == 0
            || arity > homes
            || homes > 32
            || !records.len().is_multiple_of(3)
        {
            return Err(LoadError::Format);
        }
        let start = self.next;
        let granule = protection_granule();
        let size = text
            .len()
            .checked_next_multiple_of(granule)
            .filter(|&n| n != 0 && n <= WINDOW - start)
            .ok_or(LoadError::Bounds)?;
        let mut code = words(text)?;
        let unit = Unit {
            definition,
            revision,
            arity,
            minimum,
            has_rest,
            homes,
        };
        let mut parts = vec![];
        let mut rest = records;
        let mut frames = vec![];
        let mut identities = BTreeSet::new();
        let mut budget = 0;
        for &id in originals {
            let body = self.bodies.get(id).ok_or(LoadError::Resume)?;
            let m = &body.metadata;
            let [layout, 7, identity, tail @ ..] = rest else {
                return Err(LoadError::Resume);
            };
            if body.specialized
                || m.definition != *identity
                || m.revision != 1
                || !identities.insert(*identity)
                || m.arity.start() != m.arity.end()
                || *m.arity.start() > 6
                || layout >> 16 != *m.arity.start()
                || (layout & 0xffff) * 8 != m.frame.tagged_end
            {
                return Err(LoadError::Resume);
            }
            budget += m.frame.size / 8 + 2;
            frames.push(body);
            rest = tail;
        }
        if let Some(root) = frames.first()
            && (frames.len() < 2
                || budget != homes
                || root.metadata.definition != definition
                || revision != 1
                || !root.metadata.arity.contains(&arity))
        {
            return Err(LoadError::Resume);
        }
        let mut slots = BTreeSet::new();
        let mut guard_slots = Vec::new();
        let mut guard_slot = None;
        let mut revocable = false;
        let mut new_sites = Vec::new();
        let mut sampled = BTreeSet::new();
        let mut exits = BTreeMap::new();
        while !rest.is_empty() {
            let (header, tail) = rest.split_at(3);
            let base = header[0] as usize;
            if header[1] != 0
                || !base.is_multiple_of(4)
                || (base == 0) != parts.is_empty()
                || parts.len() >= 2
                || (base != 0 && header[2] != homes)
            {
                return Err(LoadError::Format);
            }
            let count = tail.chunks_exact(3).take_while(|r| r[1] != 0).count();
            let (sites, next) = tail.split_at(count * 3);
            let end = next.first().map_or(text.len(), |&pc| pc as usize);
            let body = code.get(base / 4..end / 4).ok_or(LoadError::Bounds)?;
            // Inline sites and original T1 entries use unit-relative PCs.
            // OSR is local to paired bodies and cannot mix with inline sites.
            if (base != 0 || !next.is_empty())
                && sites.chunks_exact(3).any(|r| (6..=12).contains(&r[1]))
            {
                return Err(LoadError::Resume);
            }
            let mut meta = unit.metadata(body, header[0], header[2], sites, &mut exits)?;
            arm_osr(&mut meta, body, header[0], homes, header[2], sites)?;
            let targets = inline_targets(&frames, body, sites)?;
            if !frames.is_empty()
                && (!next.is_empty() || sites.chunks_exact(3).any(|r| matches!(r[1], 2 | 6)))
            {
                return Err(LoadError::Resume);
            }
            parts.push((base, end - base, meta));
            for r in sites.chunks_exact(3) {
                if matches!(r[1], 2..=5) && r[2] != 0 {
                    return Err(LoadError::Format);
                }
                let offset = match r[1] {
                    1 | 8 | FUNCTION_SLOT => {
                        let slot = self.slot(r[2])?;
                        if slot.load(Ordering::Acquire) == 0 && initial != Some(r[2]) {
                            return Err(LoadError::Undefined(r[2]));
                        }
                        if r[1] == 8 {
                            guard_slot = Some(r[2]);
                        }
                        slots.insert(r[2]);
                        r[2] as usize * 8
                    }
                    9 => {
                        let index = frames
                            .iter()
                            .position(|b| b.metadata.definition == r[2])
                            .ok_or(LoadError::Resume)?;
                        guard_slots.push((
                            guard_slot.take().ok_or(LoadError::Fixup)?,
                            Some(originals[index]),
                        ));
                        start + size + 8 * index
                    }
                    10..=12 => targets[&r[0]],
                    16 => self.symbol_offset(r[2])?,
                    17..=20 => {
                        // Only standalone T1 units can use the RW suffix
                        // for profiles. Paired bodies use it for guards.
                        if base != 0
                            || !next.is_empty()
                            || !frames.is_empty()
                            || r[2] == 0
                            || !sampled.insert((r[1], r[2]))
                        {
                            return Err(LoadError::Fixup);
                        }
                        let site = profile::Site {
                            definition,
                            revision,
                            operation: r[2],
                            kind: match r[1] {
                                17 => PROFILE_BRANCH,
                                18 => PROFILE_TRIPS,
                                19 => PROFILE_CALL,
                                20 => PROFILE_TAGS,
                                _ => unreachable!(),
                            },
                        };
                        self.profile_offset(site, start + size, &mut new_sites)?
                    }
                    2 => {
                        revocable = true;
                        start + size
                    }
                    _ => continue,
                };
                // ADRP uses signed 4 KiB page deltas even on larger kernels.
                // The entire window lies within its +/-4 GiB reach.
                let pc = r[0] as usize;
                let delta = ((offset >> 12) as i64 - ((start + pc) >> 12) as i64) as u32;
                code[pc / 4] |= ((delta & 3) << 29) | (((delta >> 2) & 0x7ffff) << 5);
                let low = offset as u32 & 4095;
                code[pc / 4 + 1] |= (if matches!(r[1], 10..=12 | 17..=20) {
                    low
                } else {
                    low >> 3
                }) << 10;
            }
            rest = next;
        }
        if !exits.is_empty() {
            return Err(LoadError::Resume);
        }
        let profile_bytes =
            (new_sites.len() * size_of::<profile::Counts>()).next_multiple_of(granule);
        let extent = size
            + profile_bytes
            + if revocable || !frames.is_empty() {
                granule
            } else {
                0
            };
        if parts.is_empty() || extent > WINDOW - start || (revocable && parts.len() != 2) {
            return Err(LoadError::Bounds);
        }
        let entries = &parts[0].2.osr_entries;
        let sources = parts.get(1).map_or(&[][..], |p| p.2.osr_sources.as_slice());
        if entries.len() != sources.len()
            || entries.iter().any(|e| {
                !sources
                    .iter()
                    .any(|s| s.operation == e.operation && s.depth == e.depth)
            })
        {
            return Err(LoadError::Resume);
        }
        let osr = !entries.is_empty();
        if initial.is_some_and(|slot| !osr || !slots.contains(&slot)) {
            return Err(LoadError::Fixup);
        }
        self.protect(start, extent, RW)?;
        unsafe { self.initialize_profiles(&new_sites) };
        let entry = unsafe { self.base.as_ptr().add(start) };
        for (i, &id) in originals.iter().enumerate() {
            unsafe {
                entry
                    .add(size)
                    .cast::<usize>()
                    .add(i)
                    .write(self.callable(id)?);
            }
        }
        // No entry can be observed until after cache maintenance (see sync_text).
        unsafe {
            entry
                .cast::<u32>()
                .copy_from_nonoverlapping(code.as_ptr(), code.len());
            sync_text(entry, entry.add(text.len()));
        }
        if let Err(err) = self.protect(start, size, RX) {
            self.protect(start, extent, NONE)?;
            return Err(err);
        }
        let id = self.bodies.len();
        let revocation = revocable.then(|| {
            for slot in slots {
                guard_slots.push((slot, None));
                self.dependents.entry(slot).or_default().push(id);
            }
            let word = unsafe { NonNull::new_unchecked(entry.add(size).cast::<AtomicUsize>()) };
            unsafe {
                word.as_ptr().write(AtomicUsize::new(0));
            }
            (word, entry.addr() + parts[1].0)
        });
        let baseline = originals
            .first()
            .copied()
            .or_else(|| (parts.len() == 2).then_some(id + 1));
        for (offset, len, metadata) in parts {
            let callable = Box::new(Callable {
                header: header(CALLABLE_LAYOUT, 4).unwrap(),
                entry: AtomicUsize::new(entry.addr() + offset),
                environment: 0,
                version: (u64::from(definition) << 32) | u64::from(revision),
            });
            self.push_body(Body {
                name: None,
                counter: None,
                start: start + offset,
                len,
                osr_baseline: (osr && offset == 0).then_some(id + 1),
                precompiled_t2: false,
                specialized: baseline.is_some() && offset == 0,
                version: publication::Version::new(
                    baseline.filter(|_| offset == 0),
                    std::mem::take(&mut guard_slots),
                ),
                revocation: if offset == 0 { revocation } else { None },
                callable,
                metadata,
            });
        }
        if let Some(slot) = initial {
            // This is the first binding. Subsequent redefinitions must
            // revoke the optimized version through the usual dependency.
            publication::bump(&self.epochs[slot as usize]);
            self.slot(slot)?
                .store(self.callable(id + 1)?, Ordering::Release);
        }
        self.profiles.extend(new_sites);
        self.next += extent;
        Ok(id)
    }
}

// The encoder resolves intra-unit branches. Decode the import path
// before making the pair executable. No helper or poll may interrupt it.
fn arm_import(
    code: &[u32],
    pc: u32,
    header: u32,
    homes: u32,
    total: u32,
    ranged: bool,
) -> Option<(u32, usize)> {
    let mut at = pc as usize / 4;
    let depth = arm_depth(*code.get(at)?)?;
    let size = frame_size(total, ranged);
    at += 1;
    if ranged {
        if !code.get(at..)?.starts_with(&ranged_resize(size)) {
            return None;
        }
        at += 3;
    } else {
        if *code.get(at)? != 0xd10003bf | (size << 10) {
            return None;
        }
        at += 1;
    }
    let store = |slot: u32, reg: u32| 0xf80003a0 | ((512 - 8 * (slot + 1)) << 12) | reg;
    for i in homes..total {
        if *code.get(at)? != store(i, 31) {
            return None;
        }
        at += 1;
    }
    let mut sources = BTreeSet::new();
    let mut dests = BTreeSet::new();
    loop {
        let op = *code.get(at)?;
        if op >> 26 == 5 {
            let delta = ((op << 6) as i32 >> 6) as i64;
            if header >= pc || at as i64 + delta != i64::from(header / 4) {
                return None;
            }
            return Some((depth, dests.len()));
        }
        let reg = op & 31;
        let home = (0..homes).find(|&i| op == store(i, reg) | (1 << 22))?;
        if !sources.insert(home) {
            return None;
        }
        at += 1;
        let dst = if reg == 0 {
            let write = *code.get(at)?;
            at += 1;
            32 + (homes..total).find(|&i| write == store(i, 0))?
        } else if ARM64_ROOT_MASK & (1 << reg) != 0 {
            reg
        } else {
            return None;
        };
        if !dests.insert(dst) {
            return None;
        }
    }
}

fn arm_depth(op: u32) -> Option<u32> {
    (op & !0x1fffe0 == 0xd2800009).then_some((op >> 5) & 0xffff)
}

fn arm_osr(
    meta: &mut Metadata,
    code: &[u32],
    base: u32,
    homes: u32,
    total: u32,
    records: &[u32],
) -> Result<(), LoadError> {
    use crate::osr::Entry;
    let mut headers = std::collections::BTreeMap::new();
    let mut seen = BTreeSet::new();
    for r in records.chunks_exact(3).filter(|r| matches!(r[1], 13..=15)) {
        let operation = r[2];
        let pc = r[0]
            .checked_sub(base)
            .filter(|p| p % 4 == 0 && (*p as usize / 4) < code.len())
            .ok_or(LoadError::Resume)?;
        match r[1] {
            13 if base == 0 && seen.insert(operation) => {
                headers.insert(operation, pc);
            }
            14 if base == 0 => {
                let header = headers.remove(&operation).ok_or(LoadError::Resume)?;
                let (depth, imports) = arm_import(
                    code,
                    pc,
                    header,
                    homes,
                    total,
                    meta.arity.start() != meta.arity.end(),
                )
                .ok_or(LoadError::Resume)?;
                meta.osr_entries.push(Entry {
                    operation,
                    pc,
                    depth,
                    homes,
                    imports,
                });
            }
            15 if base != 0 && seen.insert(operation) => {
                let [0xb4000080, 0xf100041f, branch, 0xd61f0000, marker, ..] =
                    &code[pc as usize / 4..]
                else {
                    return Err(LoadError::Resume);
                };
                if branch & 0xff00001f != 0x54000000 {
                    return Err(LoadError::Resume);
                }
                let depth = arm_depth(*marker).ok_or(LoadError::Resume)?;
                if operation == 0 {
                    if depth != 0 || !meta.checkpoints.is_empty() {
                        return Err(LoadError::Resume);
                    }
                } else {
                    if meta.checkpoints.first().is_none_or(|p| p.operation != 0) {
                        return Err(LoadError::Resume);
                    }
                    meta.osr_sources.push(Entry {
                        operation,
                        pc,
                        depth,
                        homes,
                        imports: 0,
                    });
                }
                meta.checkpoints.push(crate::object::Checkpoint {
                    operation,
                    phase: Phase::Before,
                    return_pc: pc,
                    landing: pc + 16,
                });
            }
            _ => return Err(LoadError::Resume),
        }
    }
    if !headers.is_empty() {
        return Err(LoadError::Resume);
    }
    Ok(())
}

#[cfg(all(test, not(target_os = "macos")))]
#[test]
fn rewritten_text_runs_its_new_instructions() {
    // MOVZ X0,#value; RET. A stale instruction cache line would return
    // the previous value after the rewrite.
    let body = |value: u32| [0xd2800000 | (value << 5), 0xd65f03c0];
    unsafe {
        let page = mmap(std::ptr::null_mut(), PAGE, RW, PRIVATE_ANONYMOUS, -1, 0);
        assert_ne!(page, libc::MAP_FAILED.cast());
        for value in [1, 2, 3] {
            assert_eq!(mprotect(page, PAGE, RW), 0);
            page.cast::<[u32; 2]>().write(body(value));
            sync_text(page, page.add(8));
            assert_eq!(mprotect(page, PAGE, RX), 0);
            let f: extern "C" fn() -> u64 = std::mem::transmute(page);
            assert_eq!(f(), u64::from(value));
        }
        assert_eq!(munmap(page, PAGE), 0);
    }
}
