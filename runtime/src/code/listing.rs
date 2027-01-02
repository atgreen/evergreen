// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Listings of installed code: the `egcl --disassemble` option and
//! CL:DISASSEMBLE (mode 29, query 14) both print through here.
//!
//! Adapted from Evergreen c0926876 format_native_listing. Use verified
//! maps instead of recognizing deoptimization stubs from opcode patterns.
use crate::object::Metadata;
use std::collections::BTreeMap;
use std::fmt::Write;

/// The column where comments after an instruction start.
const COMMENT_COLUMN: usize = 44;

/// The installed bytes of `name` at their run-time address, annotated
/// with polls, returns, resumes and OSR entries from `meta`.
#[cfg(target_arch = "x86_64")]
pub fn x86_64(bytes: &[u8], meta: &Metadata, name: &str, tier: &str) -> String {
    use iced_x86::{Decoder, DecoderOptions, Formatter, NasmFormatter, OpKind};
    let base = bytes.as_ptr() as u64;
    let mut notes = BTreeMap::<u32, Vec<String>>::new();
    for (index, &pc) in meta.polls.iter().enumerate() {
        let note = match meta.poll_masks.get(index) {
            Some(mask) => format!("poll roots={mask:#x}"),
            None => "poll".into(),
        };
        notes.entry(pc).or_default().push(note);
    }
    for (index, &pc) in meta.returns.iter().enumerate() {
        let note = match meta.return_masks.get(index) {
            Some(mask) => format!("return roots={mask:#x}"),
            None => "return".into(),
        };
        notes.entry(pc).or_default().push(note);
    }
    for point in meta.resume_points() {
        let row = notes.entry(point.pc).or_default();
        row.push(format!("resume {:?} {}", point.phase, point.operation));
        if let Some(reg) = point.primary_register {
            row.push(format!(
                "primary={:?}",
                iced_x86::Register::RAX + u32::from(reg)
            ));
        }
    }
    for point in &meta.osr_entries {
        notes
            .entry(point.pc)
            .or_default()
            .push(format!("OSR {}", point.operation));
    }
    let mut decoder = Decoder::with_ip(64, bytes, base, DecoderOptions::NONE);
    let mut formatter = NasmFormatter::new();
    let mut line = String::new();
    let mut output = String::new();
    let _ = writeln!(output, "; {name} {tier} x86-64 ({} bytes)", bytes.len());
    while decoder.can_decode() {
        let insn = decoder.decode();
        let offset = (insn.ip() - base) as u32;
        let mut tags = notes.remove(&offset).unwrap_or_default();
        line.clear();
        if insn.is_invalid() {
            for byte in &bytes[offset as usize..decoder.position()] {
                let _ = writeln!(output, "  db 0x{byte:02x}");
            }
            continue;
        }
        formatter.format(&insn, &mut line);
        if insn.op0_kind() == OpKind::NearBranch64
            && let Some(target) = insn.near_branch_target().checked_sub(base)
            && target < bytes.len() as u64
        {
            tags.push(format!("-> +{target:04x}"));
        }
        let start = output.len();
        let _ = write!(output, "  +{offset:04x}:  {line}");
        if !tags.is_empty() {
            // Line comments up in one column, past all but the longest
            // instructions, which keep two spaces before theirs.
            let width = output.len() - start;
            let pad = COMMENT_COLUMN.saturating_sub(width).max(2);
            let _ = write!(output, "{:pad$}; {}", "", tags.join(", "));
        }
        output.push('\n');
    }
    output
}

/// The same listing from the z/Architecture decoder in listing_s390x.rs.
pub fn s390x(bytes: &[u8], meta: &Metadata, name: &str, tier: &str) -> String {
    let mut notes = annotations(meta, "%r");
    let mut output = String::new();
    let _ = writeln!(output, "; {name} {tier} s390x ({} bytes)", bytes.len());
    let mut offset = 0;
    while offset < bytes.len() {
        let mut tags = notes.remove(&(offset as u32)).unwrap_or_default();
        let Some(insn) = super::listing_s390x::decode(bytes, offset) else {
            for byte in &bytes[offset..] {
                let _ = writeln!(output, "  .byte 0x{byte:02x}");
            }
            break;
        };
        if let Some(target) = insn.target
            && (0..bytes.len() as i64).contains(&target)
        {
            tags.push(format!("-> +{target:04x}"));
        }
        let start = output.len();
        let _ = write!(output, "  +{offset:04x}:  {}", insn.text);
        if !tags.is_empty() {
            let width = output.len() - start;
            let pad = COMMENT_COLUMN.saturating_sub(width).max(2);
            let _ = write!(output, "{:pad$}; {}", "", tags.join(", "));
        }
        output.push('\n');
        offset += insn.len;
    }
    output
}

fn annotations(meta: &Metadata, register: &str) -> BTreeMap<u32, Vec<String>> {
    let mut notes = BTreeMap::<u32, Vec<String>>::new();
    for (index, &pc) in meta.polls.iter().enumerate() {
        let note = match meta.poll_masks.get(index) {
            Some(mask) => format!("poll roots={mask:#x}"),
            None => "poll".into(),
        };
        notes.entry(pc).or_default().push(note);
    }
    for (index, &pc) in meta.returns.iter().enumerate() {
        let note = match meta.return_masks.get(index) {
            Some(mask) => format!("return roots={mask:#x}"),
            None => "return".into(),
        };
        notes.entry(pc).or_default().push(note);
    }
    for point in meta.resume_points() {
        let row = notes.entry(point.pc).or_default();
        row.push(format!("resume {:?} {}", point.phase, point.operation));
        if let Some(reg) = point.primary_register {
            row.push(format!("primary={register}{reg}"));
        }
    }
    for point in &meta.osr_entries {
        notes.entry(point.pc).or_default().push(format!("OSR {}", point.operation));
    }
    notes
}

/// The package library decodes each .inst with the CLI's Lisp decoder.
/// Copy the installed words before returning to Lisp so no code pointer
/// escapes the window. Keep unknown encodings printable as raw words.
#[cfg(target_arch = "aarch64")]
pub fn aarch64(bytes: &[u8], meta: &Metadata, name: &str, tier: &str) -> String {
    let mut notes = annotations(meta, "x");
    let mut output = format!("; {name} {tier} arm64 ({} bytes)\n", bytes.len());
    for (index, chunk) in bytes.chunks_exact(4).enumerate() {
        let offset = 4 * index;
        let word = u32::from_le_bytes(chunk.try_into().unwrap());
        let _ = write!(output, "  +{offset:04x}:  .inst 0x{word:08x}");
        if let Some(tags) = notes.remove(&(offset as u32)) {
            let _ = write!(output, "    ; {}", tags.join(", "));
        }
        output.push('\n');
    }
    output
}

/// One function body as the code section stores it, after the prefix
/// of the envelope. PCs in the maps count from the start of the text.
#[cfg(target_family = "wasm")]
pub fn wasm64(bytes: &[u8], meta: &Metadata, name: &str, tier: &str) -> String {
    super::listing_wasm::listing(
        bytes,
        crate::object::wasm64::PREFIX,
        annotations(meta, "local "),
        name,
        tier,
    )
}
