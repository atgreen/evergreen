// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A z/Architecture decoder for egcl --disassemble listings. It covers
//! the instruction formats the s390x emitters produce and prints any
//! other instruction as .insn with its bytes, never guessing.

/// One decoded instruction: its text and, for a relative branch or
/// address, the target offset from the start of the code.
pub struct Insn {
    pub len: usize,
    pub text: String,
    pub target: Option<i64>,
}

/// A code offset as +hhhh or -hhhh, matching the listing's offsets.
fn target_text(to: i64) -> String {
    if to < 0 {
        format!("-{:04x}", -to)
    } else {
        format!("+{to:04x}")
    }
}

fn r(n: u8) -> String {
    format!("%r{n}")
}

fn f(n: u8) -> String {
    format!("%f{n}")
}

/// D(X,B) with the index and base omitted when zero.
fn address(disp: i32, index: u8, base: u8) -> String {
    match (index, base) {
        (0, 0) => format!("{disp}"),
        (0, b) => format!("{disp}({})", r(b)),
        (x, b) => format!("{disp}({},{})", r(x), r(b)),
    }
}

fn disp20(b: &[u8]) -> i32 {
    let low = (u32::from(b[2] & 0xf) << 8) | u32::from(b[3]);
    let high = u32::from(b[4]);
    (((high << 12) | low) << 12) as i32 >> 12
}

fn rr(op: u8) -> Option<&'static str> {
    Some(match op {
        0x05 => "balr",
        0x07 => "bcr",
        0x0d => "basr",
        0x18 => "lr",
        0x28 => "ldr",
        0x38 => "ler",
        _ => return None,
    })
}

/// Register-register extended forms, with the register file of each operand.
fn rre(op: u16) -> Option<(&'static str, bool, bool)> {
    Some(match op {
        0xb902 => ("ltgr", false, false),
        0xb903 => ("lcgr", false, false),
        0xb904 => ("lgr", false, false),
        0xb908 => ("agr", false, false),
        0xb909 => ("sgr", false, false),
        0xb90a => ("algr", false, false),
        0xb90b => ("slgr", false, false),
        0xb90c => ("msgr", false, false),
        0xb986 => ("mlgr", false, false),
        0xb913 => ("lcgfr", false, false),
        0xb914 => ("lgfr", false, false),
        0xb916 => ("llgfr", false, false),
        0xb920 => ("cgr", false, false),
        0xb930 => ("cgfr", false, false),
        0xb921 => ("clgr", false, false),
        0xb980 => ("ngr", false, false),
        0xb981 => ("ogr", false, false),
        0xb982 => ("xgr", false, false),
        0xb302 => ("ltebr", true, true),
        0xb30a => ("aebr", true, true),
        0xb30b => ("sebr", true, true),
        0xb317 => ("meebr", true, true),
        0xb31a => ("adbr", true, true),
        0xb31b => ("sdbr", true, true),
        0xb31c => ("mdbr", true, true),
        0xb3c1 => ("ldgr", true, false),
        0xb3cd => ("lgdr", false, true),
        _ => return None,
    })
}

/// RI forms by first byte and low opcode nibble. The flag marks a
/// signed immediate; the others are bit masks printed in hex.
fn ri(op: u8, low: u8) -> Option<(&'static str, bool)> {
    Some(match (op, low) {
        (0xa5, 0x0) => ("iihh", false),
        (0xa5, 0x1) => ("iihl", false),
        (0xa5, 0x2) => ("iilh", false),
        (0xa5, 0x3) => ("iill", false),
        (0xa5, 0x4) => ("nihh", false),
        (0xa5, 0x5) => ("nihl", false),
        (0xa5, 0x6) => ("nilh", false),
        (0xa5, 0x7) => ("nill", false),
        (0xa5, 0x8) => ("oihh", false),
        (0xa5, 0x9) => ("oihl", false),
        (0xa5, 0xa) => ("oilh", false),
        (0xa5, 0xb) => ("oill", false),
        (0xa5, 0xc) => ("llihh", false),
        (0xa5, 0xd) => ("llihl", false),
        (0xa5, 0xe) => ("llilh", false),
        (0xa5, 0xf) => ("llill", false),
        (0xa7, 0x0) => ("tmlh", false),
        (0xa7, 0x1) => ("tmll", false),
        (0xa7, 0x2) => ("tmhh", false),
        (0xa7, 0x3) => ("tmhl", false),
        (0xa7, 0x8) => ("lhi", true),
        (0xa7, 0x9) => ("lghi", true),
        (0xa7, 0xa) => ("ahi", true),
        (0xa7, 0xb) => ("aghi", true),
        (0xa7, 0xc) => ("mhi", true),
        (0xa7, 0xd) => ("mghi", true),
        (0xa7, 0xe) => ("chi", true),
        (0xa7, 0xf) => ("cghi", true),
        _ => return None,
    })
}

/// RI relative forms: BRC, BRAS, BRCT and BRCTG.
fn ri_relative(low: u8) -> Option<&'static str> {
    Some(match low {
        0x4 => "brc",
        0x5 => "bras",
        0x6 => "brct",
        0x7 => "brctg",
        _ => return None,
    })
}

/// RIL forms by first byte and low opcode nibble. The flag marks a
/// relative operand (halfwords from the instruction start).
fn ril(op: u8, low: u8) -> Option<(&'static str, bool)> {
    Some(match (op, low) {
        (0xc0, 0x0) => ("larl", true),
        (0xc0, 0x1) => ("lgfi", false),
        (0xc0, 0x4) => ("brcl", true),
        (0xc0, 0x5) => ("brasl", true),
        (0xc0, 0x6) => ("xihf", false),
        (0xc0, 0x7) => ("xilf", false),
        (0xc0, 0x8) => ("iihf", false),
        (0xc0, 0x9) => ("iilf", false),
        (0xc0, 0xa) => ("nihf", false),
        (0xc0, 0xb) => ("nilf", false),
        (0xc0, 0xc) => ("oihf", false),
        (0xc0, 0xd) => ("oilf", false),
        (0xc0, 0xe) => ("llihf", false),
        (0xc0, 0xf) => ("llilf", false),
        (0xc2, 0x0) => ("msgfi", false),
        (0xc2, 0x1) => ("msfi", false),
        (0xc2, 0x4) => ("slgfi", false),
        (0xc2, 0x5) => ("slfi", false),
        (0xc2, 0x8) => ("agfi", false),
        (0xc2, 0x9) => ("afi", false),
        (0xc2, 0xa) => ("algfi", false),
        (0xc2, 0xb) => ("alfi", false),
        (0xc2, 0xc) => ("cgfi", false),
        (0xc2, 0xd) => ("cfi", false),
        (0xc2, 0xe) => ("clgfi", false),
        (0xc2, 0xf) => ("clfi", false),
        (0xc4, 0x2) => ("llhrl", true),
        (0xc4, 0x4) => ("lghrl", true),
        (0xc4, 0x8) => ("lgrl", true),
        (0xc4, 0xb) => ("stgrl", true),
        (0xc4, 0xc) => ("lgfrl", true),
        (0xc4, 0xd) => ("lrl", true),
        (0xc4, 0xe) => ("llgfrl", true),
        (0xc4, 0xf) => ("strl", true),
        (0xc6, 0x0) => ("exrl", true),
        (0xc6, 0x8) => ("cgrl", true),
        (0xc6, 0xa) => ("clgrl", true),
        (0xc6, 0xc) => ("cgfrl", true),
        (0xc6, 0xd) => ("crl", true),
        _ => return None,
    })
}

fn rx(op: u8) -> Option<&'static str> {
    Some(match op {
        0x41 => "la",
        0x42 => "stc",
        0x43 => "ic",
        0x50 => "st",
        0x54 => "n",
        0x55 => "cl",
        0x56 => "o",
        0x58 => "l",
        0x59 => "c",
        0x5a => "a",
        0x5b => "s",
        _ => return None,
    })
}

/// RXY forms (first byte E3) by their last byte.
fn rxy(op: u8) -> Option<&'static str> {
    Some(match op {
        0x02 => "ltg",
        0x04 => "lg",
        0x08 => "ag",
        0x09 => "sg",
        0x0c => "msg",
        0x12 => "lt",
        0x14 => "lgf",
        0x16 => "llgf",
        0x1f => "lrvh",
        0x20 => "cg",
        0x21 => "clg",
        0x24 => "stg",
        0x50 => "sty",
        0x58 => "ly",
        0x71 => "lay",
        0x72 => "stcy",
        0x80 => "ng",
        0x81 => "og",
        0x82 => "xg",
        0x90 => "llgc",
        0x91 => "llgh",
        _ => return None,
    })
}

/// RSY forms (first byte EB) by their last byte.
fn rsy(op: u8) -> Option<&'static str> {
    Some(match op {
        0x04 => "lmg",
        0x0a => "srag",
        0x0b => "slag",
        0x0c => "srlg",
        0x0d => "sllg",
        0x24 => "stmg",
        _ => return None,
    })
}

/// Decode the instruction at OFFSET. The length comes from the two high
/// bits of the first byte, so decoding never desynchronizes.
pub fn decode(code: &[u8], offset: usize) -> Option<Insn> {
    let b = code.get(offset..)?;
    let len = match b.first()? >> 6 {
        0 => 2,
        1 | 2 => 4,
        _ => 6,
    };
    let b = b.get(..len)?;
    let (r1, r2) = (b[1] >> 4, b[1] & 0xf);
    let here = offset as i64;
    let mut target = None;
    let text = match len {
        2 => match rr(b[0]) {
            Some("bcr") if r1 == 15 => format!("br {}", r(r2)),
            Some("bcr") => format!("bcr {r1},{}", r(r2)),
            Some(m @ ("ldr" | "ler")) => format!("{m} {},{}", f(r1), f(r2)),
            Some(m) => format!("{m} {},{}", r(r1), r(r2)),
            None => return unknown(b),
        },
        4 => {
            let op16 = u16::from_be_bytes([b[0], b[1]]);
            let imm = i16::from_be_bytes([b[2], b[3]]);
            if let Some((m, f1, f2)) = rre(op16) {
                let (a, c) = (b[3] >> 4, b[3] & 0xf);
                let reg = |fp, n| if fp { f(n) } else { r(n) };
                if m == "ltebr" || m == "aebr" || m == "sebr" || m == "meebr" {
                    format!("{m} {},{}", f(a), f(c))
                } else {
                    format!("{m} {},{}", reg(f1, a), reg(f2, c))
                }
            } else if b[0] == 0xa7
                && let Some(m) = ri_relative(r2)
            {
                let to = here + 2 * i64::from(imm);
                target = Some(to);
                format!("{m} {r1},{}", target_text(to))
            } else if let Some((m, signed)) = ri(b[0], r2) {
                if signed {
                    format!("{m} {},{imm}", r(r1))
                } else {
                    format!("{m} {},0x{:x}", r(r1), imm as u16)
                }
            } else if matches!(b[0], 0x91 | 0x95) {
                let m = if b[0] == 0x91 { "tm" } else { "cli" };
                let disp = (i32::from(b[2] & 0xf) << 8) | i32::from(b[3]);
                format!("{m} {},{}", address(disp, 0, b[2] >> 4), b[1])
            } else if matches!(b[0], 0x60 | 0x68) {
                let m = if b[0] == 0x60 { "std" } else { "ld" };
                let disp = (i32::from(b[2] & 0xf) << 8) | i32::from(b[3]);
                format!("{m} {},{}", f(r1), address(disp, r2, b[2] >> 4))
            } else if let Some(m) = rx(b[0]) {
                let disp = (i32::from(b[2] & 0xf) << 8) | i32::from(b[3]);
                format!("{m} {},{}", r(r1), address(disp, r2, b[2] >> 4))
            } else {
                return unknown(b);
            }
        }
        _ => {
            let low = r2;
            if let Some((m, relative)) = ril(b[0], low) {
                let imm = i32::from_be_bytes([b[2], b[3], b[4], b[5]]);
                if relative {
                    let to = here + 2 * i64::from(imm);
                    target = Some(to);
                    match m {
                        "brcl" if r1 == 15 => format!("jg {}", target_text(to)),
                        "brcl" => format!("brcl {r1},{}", target_text(to)),
                        _ => format!("{m} {},{}", r(r1), target_text(to)),
                    }
                } else if matches!(
                    m,
                    "lgfi" | "msgfi" | "msfi" | "agfi" | "afi" | "cgfi" | "cfi"
                ) {
                    format!("{m} {},{imm}", r(r1))
                } else {
                    format!("{m} {},0x{:x}", r(r1), imm as u32)
                }
            } else if b[0] == 0xe3
                && let Some(m) = rxy(b[5])
            {
                format!("{m} {},{}", r(r1), address(disp20(b), r2, b[2] >> 4))
            } else if b[0] == 0xeb
                && let Some(m) = rsy(b[5])
            {
                format!(
                    "{m} {},{},{}",
                    r(r1),
                    r(r2),
                    address(disp20(b), 0, b[2] >> 4)
                )
            } else if b[0] == 0xeb && matches!(b[5], 0x6a | 0x7a) {
                // ASI and AGSI: add a signed byte to storage.
                let m = if b[5] == 0x6a { "asi" } else { "agsi" };
                format!("{m} {},{}", address(disp20(b), 0, b[2] >> 4), b[1] as i8)
            } else if b[0] == 0xe5 && matches!(b[1], 0x44 | 0x48 | 0x4c | 0x54 | 0x58 | 0x5c) {
                let m = match b[1] {
                    0x44 => "mvhhi",
                    0x48 => "mvghi",
                    0x4c => "mvhi",
                    0x54 => "chhsi",
                    0x58 => "cghsi",
                    _ => "chsi",
                };
                let disp = (i32::from(b[2] & 0xf) << 8) | i32::from(b[3]);
                let imm = i16::from_be_bytes([b[4], b[5]]);
                format!("{m} {},{imm}", address(disp, 0, b[2] >> 4))
            } else if b[0] == 0xed && matches!(b[5], 0x10 | 0x11) {
                // The operand address is the mask of data classes.
                let m = if b[5] == 0x10 { "tceb" } else { "tcdb" };
                let classes = (u16::from(b[2] & 0xf) << 8) | u16::from(b[3]);
                format!("{m} {},0x{classes:x}", f(r1))
            } else if b[0] == 0xec && b[5] == 0x55 {
                format!("risbg {},{},{},{},{}", r(r1), r(r2), b[2], b[3], b[4])
            } else {
                return unknown(b);
            }
        }
    };
    Some(Insn { len, text, target })
}

fn unknown(b: &[u8]) -> Option<Insn> {
    let hex: String = b.iter().map(|x| format!("{x:02x}")).collect();
    Some(Insn {
        len: b.len(),
        text: format!(".insn 0x{hex}"),
        target: None,
    })
}

#[cfg(test)]
mod tests {
    use super::decode;

    fn text(bytes: &[u8]) -> String {
        let insn = decode(bytes, 0).unwrap();
        assert_eq!(insn.len, bytes.len());
        insn.text
    }

    #[test]
    fn decodes_the_link_prologue_and_epilogue() {
        assert_eq!(text(&[0xa7, 0xfb, 0xff, 0xf0]), "aghi %r15,-16");
        assert_eq!(
            text(&[0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24]),
            "stg %r11,0(%r15)"
        );
        assert_eq!(text(&[0xb9, 0x04, 0x00, 0xbf]), "lgr %r11,%r15");
        assert_eq!(text(&[0xc2, 0xf8, 0xff, 0xff, 0xff, 0xe0]), "agfi %r15,-32");
        assert_eq!(text(&[0x07, 0xfe]), "br %r14");
        assert_eq!(
            text(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x04]),
            "lg %r2,-8(%r11)"
        );
    }

    #[test]
    fn resolves_relative_targets() {
        let code = [0, 0, 0xc0, 0x74, 0, 0, 0, 3];
        let insn = decode(&code, 2).unwrap();
        assert_eq!(insn.text, "brcl 7,+0008");
        assert_eq!(insn.target, Some(8));
        let jump = decode(&[0xc0, 0xf4, 0xff, 0xff, 0xff, 0xff], 0).unwrap();
        assert_eq!((jump.text.as_str(), jump.target), ("jg -0002", Some(-2)));
        assert_eq!(text(&[0xa7, 0x74, 0x00, 0x04]), "brc 7,+0008");
    }

    #[test]
    fn decodes_float_and_bit_field_forms() {
        assert_eq!(text(&[0xb3, 0xc1, 0x00, 0x02]), "ldgr %f0,%r2");
        assert_eq!(text(&[0xb3, 0xcd, 0x00, 0x20]), "lgdr %r2,%f0");
        assert_eq!(text(&[0xb3, 0x0a, 0x00, 0x02]), "aebr %f0,%f2");
        assert_eq!(text(&[0xb3, 0x1c, 0x00, 0x24]), "mdbr %f2,%f4");
        assert_eq!(text(&[0x68, 0x28, 0x30, 0x09]), "ld %f2,9(%r8,%r3)");
        assert_eq!(text(&[0x60, 0x18, 0x50, 0x09]), "std %f1,9(%r8,%r5)");
        assert_eq!(text(&[0xed, 0x10, 0x00, 0x3f, 0x00, 0x11]), "tcdb %f1,0x3f");
        assert_eq!(
            text(&[0xec, 0x08, 61, 0x80 | 63, 0, 0x55]),
            "risbg %r0,%r8,61,191,0"
        );
        assert_eq!(
            text(&[0xe5, 0x58, 0xd0, 0x10, 0x00, 0x00]),
            "cghsi 16(%r13),0"
        );
    }

    #[test]
    fn never_guesses_unknown_instructions() {
        assert_eq!(text(&[0xb2, 0x22, 0x00, 0x10]), ".insn 0xb2220010");
        assert!(decode(&[0xc0], 0).is_none());
    }
}
