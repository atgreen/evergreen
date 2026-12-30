// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Unicode character names for CHAR-NAME and NAME-CHAR (lisp/strings.lisp),
//! through EGCL-PRIM:FOREIGN-OPERATION 21. Names are SBCL's: the UCD name
//! with spaces as underscores, NO-BREAK_SPACE or LINE_SEPARATOR, and Hangul
//! syllables named by rule. unicode/names.bin comes from the UCD's
//! UnicodeData.txt through unicode/gen-names.py.
//!
//! | op | argument | result                                    |
//! |----|----------|-------------------------------------------|
//! | 0  | code     | the character's Unicode name, or NIL      |
//! | 1  | string   | the code its Unicode name names, or NIL   |
use super::{ConsSpace, Execution, PackedString, allocation_result};
use std::collections::HashMap;
use std::sync::OnceLock;

static NAMES: &[u8] = include_bytes!("unicode/names.bin");

struct Table {
    words: Vec<&'static str>,
    codes: Vec<u32>,
    starts: Vec<u32>,
    refs: &'static [u8],
}

fn u32_at(at: usize) -> u32 {
    u32::from_le_bytes(NAMES[at..at + 4].try_into().unwrap())
}

fn table() -> &'static Table {
    static TABLE: OnceLock<Table> = OnceLock::new();
    TABLE.get_or_init(|| {
        assert_eq!(&NAMES[..4], b"EGUN");
        assert_eq!(u32_at(4), 1);
        let (word_count, name_count) = (u32_at(8) as usize, u32_at(12) as usize);
        let offsets = 16;
        let bytes = offsets + 4 * (word_count + 1);
        let end = bytes + u32_at(offsets + 4 * word_count) as usize;
        let words = (0..word_count)
            .map(|i| {
                let (a, b) = (u32_at(offsets + 4 * i) as usize, u32_at(offsets + 4 * i + 4) as usize);
                std::str::from_utf8(&NAMES[bytes + a..bytes + b]).unwrap()
            })
            .collect();
        let entries = end.next_multiple_of(4);
        let codes = (0..name_count).map(|i| u32_at(entries + 8 * i)).collect();
        let mut starts: Vec<u32> = (0..name_count).map(|i| u32_at(entries + 8 * i + 4)).collect();
        starts.push(u32_at(entries + 8 * name_count));
        let refs = &NAMES[entries + 8 * name_count + 4..];
        Table { words, codes, starts, refs }
    })
}

const HANGUL_BASE: u32 = 0xAC00;
const HANGUL_COUNT: u32 = 11172;
const LEADS: [&str; 19] = ["G", "GG", "N", "D", "DD", "R", "M", "B", "BB", "S", "SS", "", "J", "JJ", "C", "K", "T", "P", "H"];
const VOWELS: [&str; 21] = [
    "A", "AE", "YA", "YAE", "EO", "E", "YEO", "YE", "O", "WA", "WAE", "OE", "YO", "U", "WEO", "WE", "WI",
    "YU", "EU", "YI", "I",
];
const TAILS: [&str; 28] = [
    "", "G", "GG", "GS", "N", "NJ", "NH", "D", "L", "LG", "LM", "LB", "LS", "LT", "LP", "LH", "M", "B",
    "BS", "S", "SS", "NG", "J", "C", "K", "T", "P", "H",
];

/// The Unicode name of CODE, words joined by underscores.
pub(crate) fn name(code: u32) -> Option<String> {
    if (HANGUL_BASE..HANGUL_BASE + HANGUL_COUNT).contains(&code) {
        let s = code - HANGUL_BASE;
        let (l, v, t) = (s / 588, s % 588 / 28, s % 28);
        return Some(format!("HANGUL_SYLLABLE_{}{}{}", LEADS[l as usize], VOWELS[v as usize], TAILS[t as usize]));
    }
    let t = table();
    let i = t.codes.binary_search(&code).ok()?;
    let words = (t.starts[i]..t.starts[i + 1]).map(|r| {
        let r = r as usize;
        t.words[u16::from_le_bytes([t.refs[2 * r], t.refs[2 * r + 1]]) as usize]
    });
    Some(words.collect::<Vec<_>>().join("_"))
}

/// The code TEXT names, ignoring case. As in SBCL, a space does not
/// stand for an underscore.
pub(crate) fn code(text: &str) -> Option<u32> {
    let key = text.to_ascii_uppercase();
    if let Some(syllable) = key.strip_prefix("HANGUL_SYLLABLE_") {
        let found = (0..HANGUL_COUNT).find(|&s| {
            let (l, v, t) = (s / 588, s % 588 / 28, s % 28);
            [LEADS[l as usize], VOWELS[v as usize], TAILS[t as usize]].concat() == syllable
        });
        return found.map(|s| HANGUL_BASE + s);
    }
    static INDEX: OnceLock<HashMap<String, u32>> = OnceLock::new();
    let index = INDEX.get_or_init(|| {
        let t = table();
        t.codes.iter().filter_map(|&c| Some((name(c)?, c))).collect()
    });
    index.get(&key).copied()
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    let fixnum = |v: usize| crate::data::fixnum_value(v).map(|n| n as isize);
    match *args {
        [op, value] if fixnum(op) == Some(0) => {
            let Some(c) = fixnum(value).and_then(|c| u32::try_from(c).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            match name(c) {
                Some(text) => allocation_result(exec, heap.string(&text), heap.objects.due()),
                None => exec.nil,
            }
        }
        [op, value] if fixnum(op) == Some(1) => {
            let text = heap
                .string_value(value)
                .or_else(|| literals.iter().find(|s| s.tagged() == value).map(PackedString::text));
            let Some(text) = text else {
                exec.pending = exec.type_error;
                return 0;
            };
            match code(&text) {
                Some(c) => (c as usize) << 1,
                None => exec.nil,
            }
        }
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_match_sbcl() {
        assert_eq!(name(0xA0).as_deref(), Some("NO-BREAK_SPACE"));
        assert_eq!(name(0x2028).as_deref(), Some("LINE_SEPARATOR"));
        assert_eq!(name(0x61).as_deref(), Some("LATIN_SMALL_LETTER_A"));
        assert_eq!(name(0x1F600).as_deref(), Some("GRINNING_FACE"));
        assert_eq!(name(0xAC00).as_deref(), Some("HANGUL_SYLLABLE_GA"));
        assert_eq!(name(0xD7A3).as_deref(), Some("HANGUL_SYLLABLE_HIH"));
        assert_eq!(name(0x4E00), None);
        assert_eq!(name(0xE000), None);
        assert_eq!(code("No-break_space"), Some(0xA0));
        assert_eq!(code("latin_small_letter_a"), Some(0x61));
        assert_eq!(code("latin small letter a"), None);
        assert_eq!(code("Paragraph_Separator"), Some(0x2029));
        assert_eq!(code("hangul_syllable_ga"), Some(0xAC00));
        assert_eq!(code("NO SUCH NAME"), None);
    }
}
