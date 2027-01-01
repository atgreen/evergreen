// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Relocation-free ELF64 for the running target. All addresses are final.
//! The NOBITS text section describes the mapping without copying code.

use super::{Source, frame};
use crate::object::{Metadata, Phase};

#[derive(Default)]
pub(super) struct Bytes(Vec<u8>);
impl Bytes {
    pub fn put(&mut self, data: &[u8]) {
        self.0.extend_from_slice(data);
    }
    pub fn u32(&mut self, n: u32) {
        self.put(&n.to_ne_bytes());
    }
    pub fn addr(&mut self, n: usize) {
        self.put(&n.to_ne_bytes());
    }
    pub fn len(&self) -> usize {
        self.0.len()
    }
    fn string(&mut self, s: &str) -> u32 {
        let pos = self.len() as u32;
        self.put(s.as_bytes());
        self.put(&[0]);
        pos
    }
    pub fn close(&mut self, start: usize) {
        let size = (self.len() - start - 4) as u32;
        self.0[start..start + 4].copy_from_slice(&size.to_ne_bytes());
    }
    fn align(&mut self) {
        self.0.resize(self.len().next_multiple_of(8), 0);
    }
    pub fn uleb(&mut self, mut n: usize) {
        while n >= 128 {
            self.0.push(n as u8 | 128);
            n >>= 7;
        }
        self.0.push(n as u8);
    }
    fn sleb(&mut self, mut n: i64) {
        while !(-64..64).contains(&n) {
            self.0.push(n as u8 | 128);
            n >>= 7;
        }
        self.0.push(n as u8 & 127);
    }
}

// DWARF 5 abbreviations. Each entry ends with a zero attribute/form pair.
const ABBREV: &[u8] = &[
    // CU: language, name, stmt_list, low_pc, high_pc
    1, 0x11, 1, 0x13, 5, 3, 8, 0x10, 0x17, 0x11, 1, 0x12, 1, 0, 0,
    // base_type: name, encoding, byte_size
    2, 0x24, 0, 3, 8, 0x3e, 11, 0x0b, 11, 0, 0,
    // subprogram: name, linkage_name, low_pc, high_pc, frame_base, external
    3, 0x2e, 1, 3, 8, 0x6e, 8, 0x11, 1, 0x12, 1, 0x40, 0x18, 0x3f, 0x19, 0, 0,
    // formal_parameter and variable: name, type, location
    4, 5, 0, 3, 8, 0x49, 0x13, 2, 0x17, 0, 0, 5, 0x34, 0, 3, 8, 0x49, 0x13, 2, 0x17, 0, 0,
    // lexical_block: low_pc, high_pc
    6, 0x0b, 1, 0x11, 1, 0x12, 1, 0, 0, 0,
];

#[derive(Default)]
pub(super) struct Object {
    strings: Bytes,
    symbols: Bytes,
    info: Bytes,
    loc: Bytes,
    line: Bytes,
    frames: Bytes,
    first: usize,
    end: usize,
    word: u32,
}

impl Object {
    fn start(&mut self, pc: usize, file: &str) {
        self.first = pc;
        self.strings.string("");
        self.symbols.put(&[0; 24]);
        self.info.u32(0);
        self.info.put(&5u16.to_ne_bytes());
        self.info.put(&[1, 8]); // DW_UT_compile, address size
        self.info.u32(0);
        self.info.put(&[1]);
        self.info.put(&0xe702u16.to_ne_bytes());
        self.info.string(file);
        self.info.u32(0);
        self.info.addr(pc);
        self.info.addr(0); // high_pc patched at finish
        self.word = self.info.len() as u32;
        self.info.put(&[2]);
        self.info.string("egcl_word");
        self.info.put(&[7, 8]);
        self.loc.u32(0);
        self.loc.put(&5u16.to_ne_bytes());
        self.loc.put(&[8, 0]);
        self.loc.u32(0);
        let line = &mut self.line;
        line.u32(0);
        line.put(&5u16.to_ne_bytes());
        line.put(&[8, 0]);
        line.u32(0);
        // min instruction length, max ops, default is_stmt, line base,
        // line range, opcode base and standard opcode operand counts.
        line.put(&[1, 1, 1, 0, 1, 13, 0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1]);
        line.put(&[1, 1, 8, 1]); // directory 0, DW_LNCT_path / DW_FORM_string
        line.string(".");
        line.put(&[1, 1, 8, 1]);
        line.string(file);
        line.close(8);
        frame::cie(&mut self.frames);
    }

    fn symbol(&mut self, name: &str, pc: usize, size: usize) {
        self.symbols.u32(self.strings.string(name));
        self.symbols.put(&[0x12, 0]); // GLOBAL FUNC
        self.symbols.put(&1u16.to_ne_bytes());
        self.symbols.addr(pc);
        self.symbols.addr(size);
    }

    fn variable(
        &mut self,
        tag: u8,
        name: &str,
        slot: u32,
        scope: std::ops::Range<usize>,
        frames: &[std::ops::Range<usize>],
    ) {
        if scope.is_empty() {
            return;
        }
        self.info.put(&[tag]);
        self.info.string(name);
        self.info.u32(self.word);
        self.info.u32(self.loc.len() as u32);
        let mut expr = Bytes::default();
        expr.put(&[0x91]); // DW_OP_fbreg
        expr.sleb(-8 * (i64::from(slot) + 1));
        for frame in frames {
            let begin = scope.start.max(frame.start);
            let end = scope.end.min(frame.end);
            if begin >= end {
                continue;
            }
            self.loc.put(&[8]); // DW_LLE_start_length
            self.loc.addr(begin);
            self.loc.uleb(end - begin);
            self.loc.uleb(expr.len());
            self.loc.put(&expr.0);
        }
        self.loc.put(&[0]);
    }

    pub fn function(
        &mut self,
        code: &[u8],
        linkage: &str,
        name: Option<&str>,
        m: &Metadata,
        source: Option<&Source>,
    ) {
        let pc = code.as_ptr().addr();
        let end = pc + code.len();
        if self.first == 0 {
            self.start(pc, source.map_or("<egcl>", |s| &s.file));
        }
        self.end = end;
        self.symbol(linkage, pc, code.len());
        let alias = name.filter(|s| !s.contains('\0') && !s.is_empty());
        if let Some(s) = alias {
            self.symbol(s, pc, code.len());
        }
        self.info.put(&[3]);
        self.info.string(alias.unwrap_or(linkage));
        self.info.string(linkage);
        self.info.addr(pc);
        self.info.addr(end);
        self.info.put(&[1, 0x50 + frame::FP]); // DW_OP_regN
        let frames = frame::fde(&mut self.frames, code);
        let limit = frames.last().map_or(pc, |r| r.end);
        let before = || m.resume_points().filter(|r| r.phase == Phase::Before);
        let start = before().map(|r| pc + r.pc as usize).min().unwrap_or(limit);
        for i in 0..(*m.arity.start()).min(m.frame.tagged_end / 8) {
            let fallback = format!("arg{i}");
            let name = source
                .and_then(|s| s.args.get(i as usize))
                .unwrap_or(&fallback);
            self.variable(4, name, i, start..limit, &frames);
        }
        if let Some(src) = source {
            // Finish-lexicals can insert operations out of ID order. Resolve
            // against the verified Before map, skipping eliminated operations.
            let positions: std::collections::BTreeMap<_, _> = before()
                .map(|r| (r.operation, pc + r.pc as usize))
                .collect();
            let at = |op: u32| positions.range(op..).next().map_or(limit, |(_, p)| *p);
            // Emit outer scopes first. All bindings introduced by one LET
            // share a lexical block. Sibling DWARF ranges must not overlap.
            let mut scopes = Vec::new();
            for (name, home, lo, hi) in &src.locals {
                let (a, b) = (at(*lo), at(*hi).min(limit));
                if *home < m.frame.tagged_end / 8 && a < b {
                    scopes.push((a, std::cmp::Reverse(b), name, *home));
                }
            }
            scopes.sort_by_key(|s| (s.0, s.1));
            let mut stack = Vec::new();
            for (a, std::cmp::Reverse(b), name, home) in scopes {
                while stack.last().is_some_and(|&(_, hi)| hi <= a) {
                    stack.pop();
                    self.info.put(&[0]);
                }
                if stack.last().is_some_and(|&(_, hi)| hi < b) {
                    continue;
                }
                if stack.last() != Some(&(a, b)) {
                    self.info.put(&[6]);
                    self.info.addr(a);
                    self.info.addr(b);
                    stack.push((a, b));
                }
                self.variable(5, name, home, a..b, &frames);
            }
            for _ in stack {
                self.info.put(&[0]);
            }
            let mut rows: Vec<_> = src
                .lines
                .iter()
                .map(|&(op, line, col)| (at(op), line, col))
                .collect();
            rows.sort_by_key(|r| r.0);
            let (mut last, mut number) = (0, 1);
            for (addr, line, column) in rows {
                if addr == last || addr >= limit {
                    continue;
                }
                if last == 0 {
                    self.line.put(&[0, 9, 2]); // set_address
                    self.line.addr(addr);
                    self.line.put(&[4, 0, 10]); // set_file 0, prologue_end
                } else {
                    self.line.put(&[2]);
                    self.line.uleb(addr - last);
                }
                self.line.put(&[3]);
                self.line.sleb(i64::from(line) - number);
                self.line.put(&[5]);
                self.line.uleb(column as usize);
                self.line.put(&[1]);
                last = addr;
                number = i64::from(line);
            }
            if last != 0 {
                self.line.put(&[2]);
                self.line.uleb(limit - last);
                self.line.put(&[0, 1, 1]); // end_sequence
            }
        }
        self.info.put(&[0]);
    }

    pub fn finish(mut self) -> Option<Box<[u8]>> {
        if self.first == 0 {
            return None;
        }
        self.info.put(&[0]);
        let high = self.word as usize - 8;
        self.info.0[high..high + 8].copy_from_slice(&self.end.to_ne_bytes());
        self.info.close(0);
        self.line.close(0);
        self.loc.close(0);
        let mut out = Bytes::default();
        let mut headers = Bytes::default();
        headers.put(&[0; 64]);
        out.put(b"\x7fELF");
        out.put(&[
            2,
            if cfg!(target_endian = "big") { 2 } else { 1 },
            1,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
        ]);
        out.put(&2u16.to_ne_bytes()); // ET_EXEC
        out.put(&frame::MACHINE.to_ne_bytes());
        out.u32(1);
        out.addr(0);
        out.addr(0);
        out.addr(0);
        out.u32(if cfg!(target_arch = "powerpc64") {
            2
        } else {
            0
        });
        for n in [64u16, 0, 0, 64, 9, 8] {
            out.put(&n.to_ne_bytes());
        }
        let names = [
            ".text",
            ".symtab",
            ".debug_abbrev",
            ".debug_info",
            ".debug_line",
            ".debug_loclists",
            ".debug_frame",
            ".strtab",
        ]
        .map(|s| self.strings.string(s));
        for (i, data) in [
            &[][..],
            &self.symbols.0,
            ABBREV,
            &self.info.0,
            &self.line.0,
            &self.loc.0,
            &self.frames.0,
            &self.strings.0,
        ]
        .iter()
        .enumerate()
        {
            out.align();
            headers.u32(names[i]);
            headers.u32(match i {
                0 => 8,
                1 => 2,
                7 => 3,
                _ => 1,
            });
            headers.addr(if i == 0 { 6 } else { 0 });
            headers.addr(if i == 0 { self.first } else { 0 });
            headers.addr(out.len());
            headers.addr(if i == 0 {
                self.end - self.first
            } else {
                data.len()
            });
            headers.u32(if i == 1 { 8 } else { 0 });
            headers.u32(usize::from(i == 1) as u32);
            headers.addr(if i == 1 || i == 6 { 8 } else { 1 });
            headers.addr(if i == 1 { 24 } else { 0 });
            out.put(data);
        }
        out.align();
        let shoff = out.len();
        out.0[40..48].copy_from_slice(&shoff.to_ne_bytes());
        out.put(&headers.0);
        Some(out.0.into_boxed_slice())
    }
}
