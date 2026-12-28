// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! WebAssembly bodies in the EGC1 envelope. The text holds the least and
//! greatest argument counts as 32-bit words, then one function body as
//! the code section stores it. Every PC is an offset in the text.
//!
//! The engine validates the instructions, so this checks what it cannot
//! see: the frame, the maps, and that each fixup names a five-octet LEB128
//! field that is still zero.
use super::{Destination, LoadError, Metadata, Phase, Reader, Resume, ResumeKeys, Verified};
use crate::{
    abi::*,
    verify::{Frame, Target},
};

/// An unfilled field.
pub(crate) const FIELD: [u8; 5] = [0x80, 0x80, 0x80, 0x80, 0];
/// Text before the function body.
pub(crate) const PREFIX: usize = 8;

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut r = Reader(bytes);
    if r.word()? != OBJECT_MAGIC {
        return Err(LoadError::Format);
    }
    let target = r.word()?;
    let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
    Target::Wasm64.check_versions(target, versions).map_err(LoadError::Abi)?;
    let definition = r.word()?;
    let revision = r.word()?;
    let size = r.word()?;
    let layout = r.word()?;
    let homes = layout & 0xffff;
    let ranged = layout & 0x8000_0000 != 0;
    let width = (layout >> 16) & 0x7fff;
    let incoming_words = if ranged { 0 } else { width };
    let rest_start = if ranged { width.checked_sub(1) } else { None };
    let len = r.word()?;
    let fixes = r.word()?;
    let calls = r.word()?;
    let states = r.word()?;
    if definition == 0
        || revision == 0
        || homes > HOME_LIMIT
        || states == 0
        || size != ((homes + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT)
        || (len as usize) <= PREFIX
        || fixes >> 31 != 0
        || calls >> 31 != 0
        || states >> 31 != 0
    {
        return Err(LoadError::Format);
    }
    let required =
        12 * u64::from(fixes) + 4 * u64::from(calls) + 12 * u64::from(states) + u64::from(len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - len as usize..];
    let mut prefix = Reader(text);
    let (min, max) = (prefix.word()?, prefix.word()?);
    // The walker finds a frame's extent from these.
    let valid = match (ranged, rest_start) {
        (true, Some(start)) => min <= start && start < homes && max == COUNT_LIMIT - 1,
        (true, None) => min < max && max < homes,
        (false, _) => {
            let stacked = if max > STACK_ARGUMENT_LIMIT { 1 } else { max.saturating_sub(6) };
            min == max && max <= homes && incoming_words == stacked
        }
    };
    if !valid {
        return Err(LoadError::Format);
    }
    let mut patches = Vec::new();
    let mut end = PREFIX as u32;
    for _ in 0..fixes {
        let (pos, kind, value) = r.record(false)?;
        if pos < end || text.get(pos as usize..pos as usize + 5) != Some(&FIELD) {
            return Err(LoadError::Fixup);
        }
        end = pos + 5;
        // An I64.CONST, or the offset of an aligned I64.LOAD.
        let before = &text[..pos as usize];
        let load = before.ends_with(&[0x29, 3]);
        patches.push((
            pos,
            match kind {
                3 if before.ends_with(&[0x42]) && value < len => Destination::Local(value),
                1 | FUNCTION_SLOT if load => Destination::Slot(value),
                2 if load => Destination::Symbol(value),
                9 if load => Destination::String(value),
                10 if load => Destination::Literal(value),
                _ => return Err(LoadError::Fixup),
            },
        ));
    }
    let (mut returns, mut polls) = (Vec::new(), Vec::new());
    let mut last = PREFIX as u32;
    for _ in 0..calls {
        let row = r.word()?;
        let pc = row & 0x7fff_ffff;
        if pc <= last || pc >= len {
            return Err(LoadError::Format);
        }
        last = pc;
        if row == pc { &mut returns } else { &mut polls }.push(pc);
    }
    // Every signalled return PC must be mapped. The start of the code
    // only names the body, for a heat sample.
    for (_, dest) in &patches {
        if let Destination::Local(pc) = dest
            && *pc != PREFIX as u32
            && returns.binary_search(pc).is_err()
            && polls.binary_search(pc).is_err()
        {
            return Err(LoadError::Fixup);
        }
    }
    let mut resumes = Vec::new();
    let mut keys = ResumeKeys::new(states);
    let mut last = 0;
    for _ in 0..states {
        let (operation, phase, pc) = r.record(false)?;
        let phase = match phase {
            0 => Phase::Before,
            1 => Phase::AfterCall,
            2 => Phase::AfterPoll,
            _ => return Err(LoadError::Resume),
        };
        if operation == 0 || pc < last || pc >= len || !keys.insert(operation, phase) {
            return Err(LoadError::Resume);
        }
        last = pc;
        resumes.push(Resume {
            operation,
            phase,
            pc,
            primary_register: None,
            packet: false,
            direct_bind: false,
            live_results: false,
            direct_call: None,
            #[cfg(target_arch = "aarch64")]
            slot: None,
        });
    }
    let tagged = homes * WORD;
    Ok(Verified {
        target: Target::Wasm64,
        text,
        patches,
        metadata: Metadata {
            inline_polls: Vec::new(),
            osr_sources: Vec::new(),
            osr_entries: Vec::new(),
            checkpoints: Vec::new(),
            definition,
            revision,
            arity: min..=max,
            rest_start,
            frame: Frame {
                tagged_end: tagged,
                scalar_end: tagged + u32::from(ranged) * WORD,
                control_end: tagged + u32::from(ranged) * WORD,
                outgoing_bytes: 0,
                size,
                incoming_words,
            },
            returns,
            return_masks: Vec::new(),
            polls,
            poll_masks: Vec::new(),
            resumes,
        },
    })
}

/// Fill a field with a window offset, which never needs its top bits.
pub(crate) fn fill(target: usize, bytes: &mut [u8]) -> Result<(), LoadError> {
    let field = bytes.get_mut(..5).filter(|b| **b == FIELD).ok_or(LoadError::Fixup)?;
    if target >= 1 << 32 {
        return Err(LoadError::Fixup);
    }
    for (i, byte) in field.iter_mut().enumerate() {
        *byte |= (target >> (7 * i)) as u8 & 0x7f;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A body with one argument and two homes that calls slot 5.
    fn object(change: impl Fn(&mut Vec<u32>, &mut Vec<u8>)) -> Vec<u8> {
        let mut text = [[1u8, 0, 0, 0], [1, 0, 0, 0]].concat();
        text.extend([0, 0x23, 0, 0x29, 3]);
        text.extend(FIELD);
        text.extend([0x23, 0, 0x42]);
        text.extend(FIELD);
        text.extend([0x7c, 0x0b]);
        let mut words = vec![
            OBJECT_MAGIC, WASM64, ABI_VERSION, TAG_VERSION, CALL_VERSION, MAP_VERSION,
            PRIMITIVE_VERSION, 1, 1, 16, 2, text.len() as u32, 2, 1, 1,
            13, 1, 5, 21, 3, 26, 26, 1, 0, 9,
        ];
        change(&mut words, &mut text);
        words.iter().flat_map(|w| w.to_le_bytes()).chain(text).collect()
    }

    #[test]
    fn accepts_a_mapped_call() {
        let bytes = object(|_, _| ());
        let v = verify(&bytes).unwrap();
        assert_eq!(v.metadata.arity, 1..=1);
        assert_eq!(v.metadata.returns, [26]);
        assert!(matches!(v.patches[..], [(13, Destination::Slot(5)), (21, Destination::Local(26))]));
    }

    #[test]
    fn rejects_what_the_engine_cannot_see() {
        for (at, value) in [
            (9, 32),          // a frame that does not match the homes
            (10, 0x10002),    // stack arguments that the count excludes
            (15, 12),         // a fixup beside its field
            (16, 7),          // an unknown kind
            (20, 25),         // a return PC with no map
            (21, 27),         // the map moved, so the PC has none
            (24, 28),         // a state beyond the text
        ] {
            assert!(verify(&object(|w, _| w[at] = value)).is_err(), "word {at}");
        }
        assert!(verify(&object(|_, t| t[4] = 2)).is_err());
        assert!(verify(&object(|_, t| t[13] = 0x81)).is_err());
    }

    #[test]
    fn fields_hold_any_window_offset() {
        for n in [0, 1, 127, 128, 0x3ff_ffff, 0xffff_ffff] {
            let mut bytes = FIELD;
            fill(n, &mut bytes).unwrap();
            let value = bytes.iter().rev().fold(0, |v, b| v << 7 | usize::from(b & 0x7f));
            assert_eq!(value, n);
        }
        assert!(fill(1 << 32, &mut FIELD.clone()).is_err());
        assert!(fill(1, &mut [0; 5]).is_err());
    }
}
