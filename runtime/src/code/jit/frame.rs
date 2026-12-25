// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! DWARF register numbers and frame transitions for the T1 templates.
//! A linked Lisp frame has caller FP at FP+0 and return PC at FP+8.

use super::elf::Bytes;

#[cfg(target_arch = "x86_64")]
const TARGET: (u16, u8, u8, u8) = (62, 6, 7, 16);
#[cfg(target_arch = "aarch64")]
const TARGET: (u16, u8, u8, u8) = (183, 29, 31, 30);
#[cfg(target_arch = "powerpc64")]
const TARGET: (u16, u8, u8, u8) = (21, 31, 1, 65);
#[cfg(target_arch = "s390x")]
const TARGET: (u16, u8, u8, u8) = (22, 11, 15, 14);
pub(super) const MACHINE: u16 = TARGET.0;
pub(super) const FP: u8 = TARGET.1;
const SP: u8 = TARGET.2;
const RA: u8 = TARGET.3;
const ENTRY: u8 = if cfg!(target_arch = "x86_64") { 8 } else { 0 };

fn finish(b: &mut Bytes, start: usize) {
    while !b.len().is_multiple_of(8) {
        b.put(&[0]);
    }
    b.close(start);
}

pub(super) fn cie(b: &mut Bytes) {
    b.u32(0);
    b.u32(u32::MAX);
    b.put(&[4, 0, 8, 0, 1, 0x78, RA]); // version 4, alignment factors 1 and -8
    b.put(&[0x0c, SP, ENTRY]);
    if ENTRY == 8 {
        b.put(&[0x80 + RA, 1]);
    } else {
        b.put(&[8, RA]);
    }
    b.put(&[8, FP]);
    finish(b, 0);
}

// Return the disjoint PC ranges where FP still denotes this activation.
pub(super) fn fde(b: &mut Bytes, code: &[u8]) -> Vec<std::ops::Range<usize>> {
    let start = b.len();
    b.u32(0);
    b.u32(0);
    b.addr(code.as_ptr().addr());
    b.addr(code.len());
    let mut last = 0;
    let mut row = |at: usize, rules: &[u8]| {
        let delta = at - last;
        if delta < 64 {
            b.put(&[0x40 + delta as u8]);
        } else {
            b.put(&[4]);
            b.u32(delta as u32);
        }
        last = at;
        b.put(rules);
    };
    let mut ranges = Vec::new();
    let mut begin = 0;
    let mut epilogue =
        |row: &mut dyn FnMut(usize, &[u8]), limit: usize, after: usize, rules: &[u8]| {
            let pc = code.as_ptr().addr();
            ranges.push(pc + begin..pc + limit);
            row(limit, rules);
            // On s390x AGHI restores SP between restoring FP and BR.
            #[cfg(target_arch = "s390x")]
            row(limit + 4, &[0x0e, 0]);
            if after < code.len() {
                row(after, &[11]);
            }
            begin = after;
        };
    // Detect returns on instruction boundaries. Restore the framed state
    // after each return for alternative paths and out-of-line stubs.
    #[cfg(target_arch = "x86_64")]
    {
        use iced_x86::{Decoder, DecoderOptions, Mnemonic, Register};
        let mut linked = false;
        let mut instructions = Decoder::new(64, code, DecoderOptions::NONE)
            .into_iter()
            .peekable();
        while let Some(ins) = instructions.next() {
            let at = ins.ip() as usize;
            let next = ins.next_ip() as usize;
            if !linked && code[at..].starts_with(&[0x55, 0x48, 0x89, 0xe5]) {
                row(at + 1, &[0x0e, 16, 0x80 + FP, 2]);
                row(at + 4, &[0x0d, FP]);
                linked = true;
            } else if linked
                && (ins.mnemonic() == Mnemonic::Leave
                    || ins.mnemonic() == Mnemonic::Pop && ins.op0_register() == Register::RBP)
            {
                // Both RET and the indirect tail JMP run with the caller's FP.
                let after = instructions
                    .peek()
                    .map_or(code.len(), |i| i.next_ip() as usize);
                epilogue(&mut row, next, after, &[10, 0x0c, SP, 8, 0xc0 + FP]);
            }
        }
    }
    #[cfg(target_arch = "aarch64")]
    if code.starts_with(&0xa9bf7bfdu32.to_ne_bytes()) && code.len() >= 8 {
        row(4, &[0x0e, 16, 0x80 + FP, 2, 0x80 + RA, 1]);
        row(8, &[0x0d, FP]);
        for (i, ins) in code.chunks_exact(4).enumerate() {
            if ins == 0xa8c17bfdu32.to_ne_bytes() {
                let limit = i * 4 + 4;
                epilogue(
                    &mut row,
                    limit,
                    limit + 4,
                    &[10, 0x0c, SP, 0, 0xc0 + FP, 0xc0 + RA],
                );
            }
        }
    }
    #[cfg(target_arch = "powerpc64")]
    if code.starts_with(&0x7c0802a6u32.to_ne_bytes()) && code.len() >= 16 {
        row(8, &[0x80 + FP, 2]);
        row(12, &[5, RA, 1]); // extended offset for LR (column 65)
        row(16, &[0x0c, FP, 16]);
        for (i, ins) in code.chunks_exact(4).enumerate() {
            if i >= 4 && ins == 0x4e800020u32.to_ne_bytes() {
                let limit = i * 4;
                epilogue(
                    &mut row,
                    limit,
                    limit + 4,
                    &[10, 0x0c, SP, 0, 0xc0 + FP, 6, RA],
                );
            }
        }
    }
    #[cfg(target_arch = "s390x")]
    if code.starts_with(&[0xa7, 0xfb, 0xff, 0xf0]) && code.len() >= 20 {
        row(4, &[0x0e, 16]);
        row(10, &[0x80 + FP, 2]);
        row(16, &[0x80 + RA, 1]);
        row(20, &[0x0d, FP]);
        let mut at = 20;
        while at + 2 <= code.len() {
            if code[at..].starts_with(&[0xa7, 0xfb, 0, 16, 7, 0xfe]) {
                epilogue(&mut row, at, at + 6, &[10, 0x0d, SP, 0xc0 + FP, 0xc0 + RA]);
            }
            at += match code[at] >> 6 {
                0 => 2,
                3 => 6,
                _ => 4,
            };
        }
    }
    finish(b, start);
    ranges
}
