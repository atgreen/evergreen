// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux AArch64 template subset in the EGC1 envelope. The text holds
//! little-endian A64 words. A fixup names a whole instruction word whose
//! immediate field is still zero. Anything outside the accepted subset
//! is rejected, never guessed.
use super::{Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Target},
};

/// STP X29,X30,[SP,#-16]!; MOV X29,SP.
const LINK: [u32; 2] = [0xa9bf7bfd, 0x910003fd];
/// SUB SP,SP,X16,UXTX #4 after MOVZ X16,#(SIZE/16).
const RESERVE: u32 = 0xcb3073ff;
/// B.NE with a zero immediate, the arity branch.
const BRANCH_NE: u32 = 0x54000001;

fn word(text: &[u8], pc: usize) -> Option<u32> {
    let bytes = text.get(pc..pc.checked_add(4)?)?;
    Some(u32::from_le_bytes(bytes.try_into().unwrap()))
}

/// MOVZ Xd,#imm16 with no shift.
fn movz(rd: u32, imm: u32) -> u32 {
    0xd2800000 | (imm << 5) | rd
}

/// B, B.cond, CBZ or CBNZ whose PC-relative field is zero.
pub(crate) fn relative_branch(insn: u32) -> bool {
    insn == 0x14000000
        || (insn & 0xff00_0010 == 0x5400_0000 && insn & 0x0f < 14 && insn & 0x00ff_ffe0 == 0)
        || (insn & 0xfe00_0000 == 0xb400_0000 && insn & 0x00ff_ffe0 == 0 && insn & 31 != 31)
}

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut r = Reader(bytes);
    if r.word()? != OBJECT_MAGIC {
        return Err(LoadError::Format);
    }
    let target = r.word()?;
    let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
    Target::LinuxArm64
        .check_versions(target, versions)
        .map_err(LoadError::Abi)?;
    let definition = r.word()?;
    let revision = r.word()?;
    let size = r.word()?;
    let layout = r.word()?;
    let homes = layout & 0xffff;
    // Optional and rest entries arrive with their templates.
    if layout & 0x8000_0000 != 0 {
        return Err(LoadError::Format);
    }
    let incoming_words = (layout >> 16) & 0x7fff;
    let storage = homes * WORD;
    let len = r.word()?;
    let fixes = r.word()?;
    let calls = r.word()?;
    let states = r.word()?;
    if definition == 0
        || revision == 0
        || homes > HOME_LIMIT
        || incoming_words > STACK_ARGUMENT_LIMIT - 6
        || (incoming_words != 0 && incoming_words + 6 > homes)
        || states == 0
        || size != storage.next_multiple_of(ALIGNMENT)
        || !len.is_multiple_of(4)
        // Call and poll maps arrive with the first call template.
        || calls != 0
    {
        return Err(LoadError::Format);
    }
    let required = 12 * u64::from(fixes) + 12 * u64::from(states) + u64::from(len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - len as usize..];
    // The walker relies on the exact link sequence and frame size. Both
    // precede the full count check and any access to incoming words.
    if word(text, 0) != Some(LINK[0])
        || word(text, 4) != Some(LINK[1])
        || word(text, 8) != Some(movz(16, size / 16))
        || word(text, 12) != Some(RESERVE)
    {
        return Err(LoadError::Format);
    }
    let insn = word(text, 16).ok_or(LoadError::Format)?;
    let (arity, branch) = if insn & 0xffc0_03ff == 0xf100_00df {
        // CMP X6,#arity
        ((insn >> 10) & 0xfff, 20)
    } else if insn & 0xffe0_001f == 0xd280_0010 && word(text, 20) == Some(0xeb1000df) {
        // MOVZ X16,#arity; CMP X6,X16
        ((insn >> 5) & 0xffff, 24)
    } else {
        return Err(LoadError::Format);
    };
    if word(text, branch) != Some(BRANCH_NE)
        || arity > homes
        || arity > STACK_ARGUMENT_LIMIT
        || arity.saturating_sub(6) != incoming_words
    {
        return Err(LoadError::Format);
    }
    let mut patches = Vec::new();
    let mut end = 0;
    for _ in 0..fixes {
        let pos = r.word()?;
        let kind = r.word()?;
        let value = r.word()?;
        if pos < end || !pos.is_multiple_of(4) || pos.checked_add(4).is_none_or(|p| p > len) {
            return Err(LoadError::Fixup);
        }
        end = pos + 4;
        let insn = word(text, pos as usize).ok_or(LoadError::Fixup)?;
        let destination = match kind {
            0 if value < len && value.is_multiple_of(4) && relative_branch(insn) => {
                Destination::Local(value)
            }
            _ => return Err(LoadError::Fixup),
        };
        patches.push((pos, destination));
    }
    if !patches.iter().any(|&(pos, _)| pos as usize == branch) {
        return Err(LoadError::Fixup);
    }
    let frame = Frame {
        tagged_end: homes * WORD,
        scalar_end: storage,
        control_end: storage,
        size,
        outgoing_bytes: 0,
        incoming_words,
    };
    verify::maps(Target::LinuxArm64, frame, len, &[], &[]).map_err(LoadError::Abi)?;
    let mut resumes = Vec::new();
    let mut prev: Option<(u32, u32)> = None;
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        if kind != 0
            || pc >= len
            || !pc.is_multiple_of(4)
            || prev.is_some_and(|(op, p)| pc < p || op == operation)
        {
            return Err(LoadError::Resume);
        }
        resumes.push(Resume {
            operation,
            phase: Phase::Before,
            pc,
            primary_register: None,
            packet: false,
            #[cfg(target_arch = "aarch64")]
            slot: None,
            direct_call: None,
            direct_bind: false,
            live_results: false,
        });
        prev = Some((operation, pc));
    }
    Ok(Verified {
        target: Target::LinuxArm64,
        metadata: Metadata {
            osr_sources: Vec::new(),
            osr_entries: Vec::new(),
            checkpoints: Vec::new(),
            definition,
            revision,
            arity: arity..=arity,
            rest_start: None,
            frame,
            returns: Vec::new(),
            return_masks: vec![],
            polls: Vec::new(),
            resumes,
        },
        text,
        patches,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn object(text: &[u32], fixups: &[[u32; 3]], states: &[[u32; 3]]) -> Vec<u8> {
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
            0,
            states.len() as u32,
        ];
        for w in header
            .iter()
            .chain(fixups.iter().flatten())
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
            BRANCH_NE,  // to the arity tail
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
        // Only Before states, at aligned and ordered PCs.
        assert!(verify(&object(&text, &[[20, 0, 28]], &[[1, 1, 24]])).is_err());
        assert!(verify(&object(&text, &[[20, 0, 28]], &[[1, 0, 26]])).is_err());
    }
}
