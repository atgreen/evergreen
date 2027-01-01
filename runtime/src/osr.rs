// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Verify the no-safepoint import sequence independently from the allocator.
use crate::{
    abi::*,
    object::{Destination, LoadError, Phase, Resume},
};

#[derive(Debug, PartialEq)]
pub struct Entry {
    pub operation: u32,
    pub pc: u32,
    pub depth: u32,
    pub homes: u32,
    pub imports: usize,
}

fn word(bytes: &[u8]) -> u32 {
    u32::from_le_bytes(bytes[..4].try_into().unwrap())
}

pub(super) fn source(operation: u32, pc: u32, homes: u32, text: &[u8]) -> Result<Entry, LoadError> {
    let Some([0x41, 0xbb, a, b, c, d, ..]) = text.get(pc as usize + 49..) else {
        return Err(LoadError::Resume);
    };
    Ok(Entry {
        operation,
        pc,
        homes,
        depth: u32::from_le_bytes([*a, *b, *c, *d]),
        imports: 0,
    })
}

pub(super) fn target(
    operation: u32,
    pc: u32,
    total: u32,
    ranged: bool,
    text: &[u8],
    patches: &[(u32, Destination)],
    states: &[Resume],
) -> Option<Entry> {
    let header = text.get(pc as usize..pc as usize + 11)?;
    let homes = word(&header[1..]);
    let depth = word(&header[7..]);
    if homes > total || header[0] != 0xb8 || header[5..7] != [0x41, 0xbb] {
        return None;
    }
    let mut at = pc as usize + 11;
    at += crate::object::frame_adjustment(text.get(at..)?, ranged, total)?;
    if text.get(at..at + 2)? != [0x31, 0xc0] {
        return None;
    }
    at += 2;
    let slot = |at: usize| -> Option<u32> {
        let disp = word(text.get(at + 3..at + 7)?).wrapping_neg();
        if !disp.is_multiple_of(WORD) {
            return None;
        }
        (disp / WORD).checked_sub(1)
    };
    let store = |at: usize| -> Option<u32> {
        if text.get(at..at + 3)? != [0x48, 0x89, 0x85] {
            return None;
        }
        slot(at)
    };
    for i in homes..total {
        if store(at)? != i {
            return None;
        }
        at += 7;
    }
    let mut written = std::collections::HashSet::new();
    let mut sources = std::collections::HashSet::new();
    while *text.get(at)? != 0xe9 {
        let &[rex, 0x8b, mode] = text.get(at..at + 3)? else {
            return None;
        };
        let src = slot(at)?;
        if !matches!(rex, 0x48 | 0x4c)
            || mode & 0xc7 != 0x85
            || src >= homes
            || !sources.insert(src)
        {
            return None;
        }
        let reg = ((mode >> 3) & 7) | ((rex & 4) << 1);
        at += 7;
        let dst = if reg == 0 {
            let spill = store(at)?;
            if spill < homes || spill >= total {
                return None;
            }
            at += 7;
            16 + spill
        } else {
            if X64_ROOT_MASK & (1 << reg) == 0 {
                return None;
            }
            u32::from(reg)
        };
        if !written.insert(dst) {
            return None;
        }
    }
    let landing = states
        .iter()
        .find(|s| s.operation == operation && s.phase == Phase::Before)?
        .pc;
    let mut local = patches
        .iter()
        .filter(|(p, _)| *p >= pc && *p <= at as u32 + 1);
    if !matches!(local.next(),Some((pos,Destination::Local(t))) if *pos==at as u32+1 && *t==landing && landing<pc)
        || local.next().is_some()
    {
        return None;
    }
    Some(Entry {
        operation,
        pc,
        depth,
        homes,
        imports: written.len(),
    })
}
