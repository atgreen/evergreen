// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A WebAssembly decoder for CL:DISASSEMBLE listings. It reads one
//! function body as the code section stores it: the local declarations,
//! then instructions up to the END that closes the function. It knows
//! the instructions of WebAssembly 1.0, the sign extensions, the
//! saturating conversions, the bulk memory operations and tail calls.
//! Anything else is listed as octets.
use std::collections::BTreeMap;
use std::fmt::Write;

/// The column where comments after an instruction start.
const COMMENT_COLUMN: usize = 44;

struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl Reader<'_> {
    fn byte(&mut self) -> Option<u8> {
        let byte = *self.bytes.get(self.at)?;
        self.at += 1;
        Some(byte)
    }

    /// An unsigned LEB128 number. A field the linker filled is padded
    /// to five octets, so redundant continuation octets are accepted.
    fn unsigned(&mut self) -> Option<u64> {
        let mut value = 0u64;
        for shift in (0..70).step_by(7) {
            let byte = self.byte()?;
            if shift < 64 {
                value |= u64::from(byte & 0x7f) << shift;
            }
            if byte < 0x80 {
                return Some(value);
            }
        }
        None
    }

    fn signed(&mut self) -> Option<i64> {
        let mut value = 0i64;
        for shift in (0..70).step_by(7) {
            let byte = self.byte()?;
            if shift < 64 {
                value |= i64::from(byte & 0x7f) << shift;
            }
            if byte < 0x80 {
                if shift < 57 && byte & 0x40 != 0 {
                    value |= -1i64 << (shift + 7);
                }
                return Some(value);
            }
        }
        None
    }

    fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
        let bytes = self.bytes.get(self.at..self.at + N)?.try_into().ok()?;
        self.at += N;
        Some(bytes)
    }
}

fn value_type(code: u8) -> Option<&'static str> {
    Some(match code {
        0x7f => "i32",
        0x7e => "i64",
        0x7d => "f32",
        0x7c => "f64",
        0x7b => "v128",
        0x70 => "funcref",
        0x6f => "externref",
        _ => return None,
    })
}

const MEMORY: [&str; 23] = [
    "i32.load", "i64.load", "f32.load", "f64.load", "i32.load8_s", "i32.load8_u", "i32.load16_s",
    "i32.load16_u", "i64.load8_s", "i64.load8_u", "i64.load16_s", "i64.load16_u", "i64.load32_s",
    "i64.load32_u", "i32.store", "i64.store", "f32.store", "f64.store", "i32.store8", "i32.store16",
    "i64.store8", "i64.store16", "i64.store32",
];

/// Instructions 0x45 to 0xc4, which have no immediate operands.
const NUMERIC: [&str; 128] = [
    "i32.eqz", "i32.eq", "i32.ne", "i32.lt_s", "i32.lt_u", "i32.gt_s", "i32.gt_u", "i32.le_s",
    "i32.le_u", "i32.ge_s", "i32.ge_u",
    "i64.eqz", "i64.eq", "i64.ne", "i64.lt_s", "i64.lt_u", "i64.gt_s", "i64.gt_u", "i64.le_s",
    "i64.le_u", "i64.ge_s", "i64.ge_u",
    "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le", "f32.ge",
    "f64.eq", "f64.ne", "f64.lt", "f64.gt", "f64.le", "f64.ge",
    "i32.clz", "i32.ctz", "i32.popcnt", "i32.add", "i32.sub", "i32.mul", "i32.div_s", "i32.div_u",
    "i32.rem_s", "i32.rem_u", "i32.and", "i32.or", "i32.xor", "i32.shl", "i32.shr_s", "i32.shr_u",
    "i32.rotl", "i32.rotr",
    "i64.clz", "i64.ctz", "i64.popcnt", "i64.add", "i64.sub", "i64.mul", "i64.div_s", "i64.div_u",
    "i64.rem_s", "i64.rem_u", "i64.and", "i64.or", "i64.xor", "i64.shl", "i64.shr_s", "i64.shr_u",
    "i64.rotl", "i64.rotr",
    "f32.abs", "f32.neg", "f32.ceil", "f32.floor", "f32.trunc", "f32.nearest", "f32.sqrt",
    "f32.add", "f32.sub", "f32.mul", "f32.div", "f32.min", "f32.max", "f32.copysign",
    "f64.abs", "f64.neg", "f64.ceil", "f64.floor", "f64.trunc", "f64.nearest", "f64.sqrt",
    "f64.add", "f64.sub", "f64.mul", "f64.div", "f64.min", "f64.max", "f64.copysign",
    "i32.wrap_i64", "i32.trunc_f32_s", "i32.trunc_f32_u", "i32.trunc_f64_s", "i32.trunc_f64_u",
    "i64.extend_i32_s", "i64.extend_i32_u", "i64.trunc_f32_s", "i64.trunc_f32_u",
    "i64.trunc_f64_s", "i64.trunc_f64_u",
    "f32.convert_i32_s", "f32.convert_i32_u", "f32.convert_i64_s", "f32.convert_i64_u",
    "f32.demote_f64",
    "f64.convert_i32_s", "f64.convert_i32_u", "f64.convert_i64_s", "f64.convert_i64_u",
    "f64.promote_f32",
    "i32.reinterpret_f32", "i64.reinterpret_f64", "f32.reinterpret_i32", "f64.reinterpret_i64",
    "i32.extend8_s", "i32.extend16_s", "i64.extend8_s", "i64.extend16_s", "i64.extend32_s",
];

const SATURATING: [&str; 8] = [
    "i32.trunc_sat_f32_s", "i32.trunc_sat_f32_u", "i32.trunc_sat_f64_s", "i32.trunc_sat_f64_u",
    "i64.trunc_sat_f32_s", "i64.trunc_sat_f32_u", "i64.trunc_sat_f64_s", "i64.trunc_sat_f64_u",
];

/// How an instruction changes the nesting of blocks.
#[derive(Clone, Copy, PartialEq)]
enum Nesting {
    Same,
    /// BLOCK, LOOP or IF. True for a loop.
    Open(bool),
    Else,
    End,
}

struct Line {
    offset: usize,
    depth: usize,
    text: String,
    /// The blocks that the instruction can branch to, innermost last,
    /// and the label numbers it names.
    targets: Vec<Option<usize>>,
}

struct Block {
    looping: bool,
    start: usize,
    end: Option<usize>,
}

/// One instruction at the reader's position: its text, its effect on
/// nesting and the labels it branches to.
fn instruction(r: &mut Reader) -> Option<(String, Nesting, Vec<u64>)> {
    let opcode = r.byte()?;
    let mut labels = Vec::new();
    let mut nesting = Nesting::Same;
    let text = match opcode {
        0x00 => "unreachable".into(),
        0x01 => "nop".into(),
        0x02..=0x04 => {
            let name = ["block", "loop", "if"][usize::from(opcode - 2)];
            nesting = Nesting::Open(opcode == 3);
            match *r.bytes.get(r.at)? {
                0x40 => {
                    r.at += 1;
                    name.into()
                }
                code if value_type(code).is_some() => {
                    r.at += 1;
                    format!("{name} (result {})", value_type(code)?)
                }
                _ => format!("{name} (type {})", r.signed()?),
            }
        }
        0x05 => {
            nesting = Nesting::Else;
            "else".into()
        }
        0x0b => {
            nesting = Nesting::End;
            "end".into()
        }
        0x0c | 0x0d => {
            let label = r.unsigned()?;
            labels.push(label);
            format!("{} {label}", if opcode == 0x0c { "br" } else { "br_if" })
        }
        0x0e => {
            let count = r.unsigned()?;
            let mut text = String::from("br_table");
            // The default label follows the table.
            for _ in 0..=count {
                let label = r.unsigned()?;
                labels.push(label);
                let _ = write!(text, " {label}");
            }
            text
        }
        0x0f => "return".into(),
        0x10 => format!("call {}", r.unsigned()?),
        0x12 => format!("return_call {}", r.unsigned()?),
        0x11 | 0x13 => {
            let (kind, table) = (r.unsigned()?, r.unsigned()?);
            let name = if opcode == 0x11 { "call_indirect" } else { "return_call_indirect" };
            if table == 0 {
                format!("{name} (type {kind})")
            } else {
                format!("{name} {table} (type {kind})")
            }
        }
        0x1a => "drop".into(),
        0x1b => "select".into(),
        0x20..=0x24 => {
            let name = ["local.get", "local.set", "local.tee", "global.get", "global.set"]
                [usize::from(opcode - 0x20)];
            format!("{name} {}", r.unsigned()?)
        }
        0x28..=0x3e => {
            let name = MEMORY[usize::from(opcode - 0x28)];
            // Bit 6 of the alignment says that a memory index follows.
            let align = r.unsigned()?;
            if align & 0x40 != 0 {
                r.unsigned()?;
            }
            let offset = r.unsigned()?;
            let mut text = String::from(name);
            if offset != 0 {
                let _ = write!(text, " offset={offset}");
            }
            let _ = write!(text, " align={}", 1u64 << (align & 0x3f).min(63));
            text
        }
        0x3f | 0x40 => {
            r.unsigned()?;
            if opcode == 0x3f { "memory.size" } else { "memory.grow" }.into()
        }
        0x41 => format!("i32.const {}", r.signed()?),
        0x42 => format!("i64.const {}", r.signed()?),
        0x43 => format!("f32.const {:?}", f32::from_le_bytes(r.take()?)),
        0x44 => format!("f64.const {:?}", f64::from_le_bytes(r.take()?)),
        0x45..=0xc4 => NUMERIC[usize::from(opcode - 0x45)].into(),
        0xfc => match r.unsigned()? {
            code @ 0..=7 => SATURATING[code as usize].into(),
            8 => {
                let data = r.unsigned()?;
                r.unsigned()?;
                format!("memory.init {data}")
            }
            9 => format!("data.drop {}", r.unsigned()?),
            10 => {
                r.unsigned()?;
                r.unsigned()?;
                "memory.copy".into()
            }
            11 => {
                r.unsigned()?;
                "memory.fill".into()
            }
            _ => return None,
        },
        _ => return None,
    };
    Some((text, nesting, labels))
}

/// The function body in `bytes[prefix..]`, one instruction to a line.
/// Offsets count from the start of `bytes`, as the PCs in `notes` do.
pub fn listing(
    bytes: &[u8],
    prefix: usize,
    mut notes: BTreeMap<u32, Vec<String>>,
    name: &str,
    tier: &str,
) -> String {
    let mut output = format!(
        "; {name} {tier} wasm64 ({} bytes)\n",
        bytes.len().saturating_sub(prefix)
    );
    let mut r = Reader { bytes, at: prefix.min(bytes.len()) };
    let mut lines = Vec::new();
    let mut blocks: Vec<Block> = Vec::new();
    let mut open: Vec<usize> = Vec::new();
    let mut complete = false;
    // Locals come in runs of one type. Parameters are numbered first.
    let declared = (|| {
        let mut text = Vec::new();
        for _ in 0..r.unsigned()? {
            let count = r.unsigned()?;
            let kind = value_type(r.byte()?)?;
            text.push(if count == 1 { kind.to_string() } else { format!("{count} {kind}") });
        }
        Some(text)
    })();
    if let Some(locals) = &declared {
        if !locals.is_empty() {
            lines.push(Line {
                offset: prefix,
                depth: 0,
                text: format!("(local {})", locals.join(", ")),
                targets: Vec::new(),
            });
        }
        while r.at < bytes.len() {
            let offset = r.at;
            let Some((text, nesting, labels)) = instruction(&mut r) else {
                r.at = offset;
                break;
            };
            // The function itself is the outermost block, at depth 1.
            let depth = match nesting {
                Nesting::Else | Nesting::End => open.len(),
                _ => open.len() + 1,
            };
            let targets = labels
                .iter()
                .map(|&label| {
                    usize::try_from(label)
                        .ok()
                        .and_then(|n| open.len().checked_sub(n + 1))
                        .map(|i| open[i])
                })
                .collect();
            match nesting {
                Nesting::Open(looping) => {
                    open.push(blocks.len());
                    blocks.push(Block { looping, start: offset, end: None });
                }
                Nesting::End => match open.pop() {
                    Some(block) => blocks[block].end = Some(offset),
                    None => complete = true,
                },
                _ => {}
            }
            lines.push(Line { offset, depth, text, targets });
            if complete {
                break;
            }
        }
    }
    let mut next = lines.iter().map(|line| line.offset).skip(1).chain([r.at]);
    for line in &lines {
        let end = next.next().unwrap_or(r.at);
        // A PC can name an octet inside an instruction, such as the
        // number a call site stores.
        let mut tags: Vec<String> = line
            .targets
            .iter()
            .map(|target| match target.map(|block| &blocks[block]) {
                Some(Block { looping: true, start, .. }) => format!("-> +{start:04x}"),
                Some(Block { end: Some(end), .. }) => format!("-> +{end:04x}"),
                Some(_) => "-> ?".into(),
                None => "-> return".into(),
            })
            .collect();
        let inside: Vec<u32> = notes
            .range(line.offset as u32..end as u32)
            .map(|(&pc, _)| pc)
            .collect();
        for pc in inside {
            tags.extend(notes.remove(&pc).unwrap_or_default());
        }
        let start = output.len();
        let indent = 2 * line.depth;
        let _ = write!(output, "  +{:04x}:  {:indent$}{}", line.offset, "", line.text);
        if !tags.is_empty() {
            let width = output.len() - start;
            let pad = COMMENT_COLUMN.saturating_sub(width).max(2);
            let _ = write!(output, "{:pad$}; {}", "", tags.join(", "));
        }
        output.push('\n');
    }
    if !complete {
        for (i, byte) in bytes[r.at..].iter().enumerate() {
            let _ = writeln!(output, "  +{:04x}:  .byte 0x{byte:02x}", r.at + i);
        }
    }
    output
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_blocks_branches_and_padded_fields() {
        let body = [
            0xaa, 0xbb, // prefix
            0x01, 0x02, 0x7e, // two i64 locals
            0x02, 0x40, // block
            0x03, 0x7e, // loop (result i64)
            0x20, 0x00, // local.get 0
            0x42, 0x7c, // i64.const -4
            0x7c, // i64.add
            0x22, 0x81, 0x80, 0x80, 0x80, 0x00, // local.tee 1, padded
            0x50, // i64.eqz
            0x0d, 0x01, // br_if 1
            0x0c, 0x00, // br 0
            0x0b, // end
            0x1a, // drop
            0x0b, // end
            0x20, 0x01, // local.get 1
            0x29, 0x03, 0x10, // i64.load offset=16 align=8
            0x0c, 0x00, // br 0: out of the function
            0x0b, // end
        ];
        let notes = BTreeMap::from([(16u32, vec!["poll".to_string()])]);
        let text = listing(&body, 2, notes, "F", "T1");
        let expected = "\
; F T1 wasm64 (34 bytes)
  +0002:  (local 2 i64)
  +0005:    block
  +0007:      loop (result i64)
  +0009:        local.get 0
  +000b:        i64.const -4
  +000d:        i64.add
  +000e:        local.tee 1                 ; poll
  +0014:        i64.eqz
  +0015:        br_if 1                     ; -> +001b
  +0017:        br 0                        ; -> +0007
  +0019:      end
  +001a:      drop
  +001b:    end
  +001c:    local.get 1
  +001e:    i64.load offset=16 align=8
  +0021:    br 0                            ; -> return
  +0023:  end
";
        assert_eq!(text, expected);
    }

    #[test]
    fn lists_what_it_cannot_decode_as_octets() {
        let text = listing(&[0x00, 0x01, 0xfb, 0x07], 0, BTreeMap::new(), "F", "T2");
        assert_eq!(
            text,
            "; F T2 wasm64 (4 bytes)\n  +0001:    nop\n  +0002:  .byte 0xfb\n  +0003:  .byte 0x07\n"
        );
    }
}
