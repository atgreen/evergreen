//! Linux s390x template subset. The EGC1 envelope stays little-endian.
//! The text holds big-endian z/Architecture instructions. A fixup names
//! the 32-bit immediate of a RIL instruction, two bytes after its start.
//! Anything outside the accepted subset is rejected, never guessed.
use super::{Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::HashSet;

/// AGHI R15,-16; STG R11,0(R15); STG R14,8(R15); LGR R11,R15.
const LINK: [u8; 20] = [
    0xa7, 0xfb, 0xff, 0xf0, 0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24, 0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x24,
    0xb9, 0x04, 0x00, 0xbf,
];

/// BRCL with any condition mask. Its immediate starts at byte 2.
fn relative_branch(text: &[u8], pos: usize) -> bool {
    matches!(text.get(pos.wrapping_sub(2)..pos), Some([0xc0, m]) if m & 0x0f == 4 && m >> 4 != 0)
}

/// LGRL R2 from a pinned root, then STG R2 to a home below FP.
fn root_load(text: &[u8], pos: usize) -> bool {
    text.get(pos.wrapping_sub(2)..pos) == Some(&[0xc4, 0x28])
        && matches!(text.get(pos + 4..pos + 10), Some([0xe3, 0x20, b, _, _, 0x24]) if b >> 4 == 0xb)
}

/// After LARL R4,return: AGHI R15,-160; BASR R14,R1. The mapped return
/// is the next instruction, AGHI R15,160, followed by the status test
/// LTGR R2,R2 and BRCL 7 to the transfer exit.
const POLL_CALL: [u8; 6] = [0xa7, 0xfb, 0xff, 0x60, 0x0d, 0xe1];
const POLL_STATUS: [u8; 10] = [0xa7, 0xfb, 0x00, 0xa0, 0xb9, 0x02, 0x00, 0x22, 0xc0, 0x74];
/// From the mapped return to the AfterPoll landing.
const POLL_LANDING: u32 = 14;

pub(super) fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    let mut r = Reader(bytes);
    if r.word()? != OBJECT_MAGIC {
        return Err(LoadError::Format);
    }
    let target = r.word()?;
    let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
    Target::LinuxS390x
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
        || !len.is_multiple_of(2)
    {
        return Err(LoadError::Format);
    }
    let required =
        12 * u64::from(fixes) + 4 * u64::from(calls) + 12 * u64::from(states) + u64::from(len);
    if required != r.0.len() as u64 {
        return Err(LoadError::Bounds);
    }
    let text = &bytes[bytes.len() - len as usize..];
    // The walker relies on the exact link sequence and frame size. Both
    // precede the full count check and any access to incoming words.
    if !text.starts_with(&LINK)
        || text.get(20..22) != Some(&[0xc2, 0xf8])
        || text.get(22..26) != Some((-(size as i32)).to_be_bytes().as_slice())
    {
        return Err(LoadError::Format);
    }
    let arity = match text.get(26..) {
        Some([0xa7, 0x0f, a, b, 0xc0, 0x74, ..]) => {
            u32::try_from(i16::from_be_bytes([*a, *b])).map_err(|_| LoadError::Format)?
        }
        Some([0xc2, 0x0c, a, b, c, d, 0xc0, 0x74, ..]) => u32::from_be_bytes([*a, *b, *c, *d]),
        _ => return Err(LoadError::Format),
    };
    if arity > homes || arity > STACK_ARGUMENT_LIMIT || arity.saturating_sub(6) != incoming_words {
        return Err(LoadError::Format);
    }
    let mut patches = Vec::new();
    let mut sites = Vec::new();
    let mut end = 0;
    for _ in 0..fixes {
        let pos = r.word()?;
        let kind = r.word()?;
        let value = r.word()?;
        if pos < end || pos.checked_add(4).is_none_or(|p| p > len) {
            return Err(LoadError::Fixup);
        }
        end = pos + 4;
        if text[pos as usize..end as usize] != [0; 4] {
            return Err(LoadError::Fixup);
        }
        let destination = match kind {
            0 if value < len && value.is_multiple_of(2) && relative_branch(text, pos as usize) => {
                Destination::Local(value)
            }
            2 if root_load(text, pos as usize) => Destination::Symbol(value),
            9 if root_load(text, pos as usize) => Destination::String(value),
            10 if root_load(text, pos as usize) => Destination::Literal(value),
            // poll(exec, fp, pc) receives the exact mapped return address.
            3 if text.get(pos as usize - 2..pos as usize) == Some(&[0xc0, 0x40])
                && value == end + POLL_CALL.len() as u32
                && text[end as usize..].starts_with(&POLL_CALL)
                && text[value as usize..].starts_with(&POLL_STATUS) =>
            {
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            _ => return Err(LoadError::Fixup),
        };
        patches.push((pos, destination));
    }
    let frame = Frame {
        tagged_end: homes * WORD,
        scalar_end: storage,
        control_end: storage,
        size,
        outgoing_bytes: 0,
        incoming_words,
    };
    // Every home is tagged at every safepoint. Return maps arrive with
    // the first call template.
    let live: Vec<_> = (1..=homes)
        .map(|n| (Location::Stack(-((n * WORD) as i32)), MAP_TAGGED))
        .collect();
    let mut polls = Vec::new();
    let mut maps = Vec::new();
    for _ in 0..calls {
        let word = r.word()?;
        let pc = word & 0x7fff_ffff;
        if word == pc {
            return Err(LoadError::Format);
        }
        polls.push(pc);
        maps.push(Map {
            pc,
            site: Site::Poll,
            live: &live,
        });
    }
    verify::maps(Target::LinuxS390x, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
    let mut resumes = Vec::new();
    let mut keys = HashSet::new();
    let mut prev: Option<(u32, u32)> = None;
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        let phase = match kind {
            0 => Phase::Before,
            2 => Phase::AfterPoll,
            _ => return Err(LoadError::Resume),
        };
        if pc >= len
            || !pc.is_multiple_of(2)
            || prev.is_some_and(|(_, p)| pc < p)
            || !keys.insert((operation, phase))
        {
            return Err(LoadError::Resume);
        }
        if phase == Phase::AfterPoll {
            // The landing follows the status test of a mapped poll in
            // the same operation, and that test branches locally.
            let ret = pc.checked_sub(POLL_LANDING).ok_or(LoadError::Resume)?;
            let status = ret + POLL_STATUS.len() as u32;
            if prev.is_none_or(|(op, start)| op != operation || start >= ret)
                || polls.binary_search(&ret).is_err()
                || !matches!(
                    patches
                        .binary_search_by_key(&status, |(p, _)| *p)
                        .map(|i| &patches[i].1),
                    Ok(Destination::Local(_))
                )
            {
                return Err(LoadError::Resume);
            }
        }
        resumes.push(Resume {
            operation,
            phase,
            pc,
            packet: false,
            direct_call: None,
            #[cfg(target_arch = "aarch64")]
            slot: None,
        });
        prev = Some((operation, pc));
    }
    Ok(Verified {
        target: Target::LinuxS390x,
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
            polls,
            resumes,
        },
        text,
        patches,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The (+ 40 2) body from the s390x T1 emitter: definition 1, one
    /// fixed argument count of zero and three homes.
    fn object(text: &[u8], fixups: &[[u32; 3]], states: &[[u32; 3]]) -> Vec<u8> {
        let mut out = Vec::new();
        let header = [
            OBJECT_MAGIC,
            LINUX_S390X,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            1,
            1,
            32,
            3,
            text.len() as u32,
            fixups.len() as u32,
            0,
            states.len() as u32,
        ];
        for w in header
            .iter()
            .chain(fixups.iter().flatten())
            .chain(states.iter().flatten())
        {
            out.extend_from_slice(&w.to_le_bytes());
        }
        out.extend_from_slice(text);
        out
    }

    fn body() -> Vec<u8> {
        let mut t = LINK.to_vec();
        t.extend_from_slice(&[0xc2, 0xf8, 0xff, 0xff, 0xff, 0xe0]); // AGFI R15,-32
        t.extend_from_slice(&[0xa7, 0x0f, 0, 0]); // CGHI R0,0
        t.extend_from_slice(&[0xc0, 0x74, 0, 0, 0, 0]); // BRCL 7 -> arity tail
        t.extend_from_slice(&[0xa7, 0x09, 0, 1]); // LGHI R0,1
        t.extend_from_slice(&[0x07, 0xfe]); // BR R14
        t
    }

    #[test]
    fn accepts_the_skeleton_subset() {
        let text = body();
        let bytes = object(&text, &[[32, 0, 36]], &[[1, 0, 36]]);
        let v = verify(&bytes).unwrap();
        assert_eq!(v.target, Target::LinuxS390x);
        assert_eq!(v.metadata.arity, 0..=0);
        assert!(matches!(v.patches[..], [(32, Destination::Local(36))]));
    }

    #[test]
    fn root_loads_feed_a_home() {
        let mut text = body();
        text.truncate(32); // keep the prologue and arity check, drop the field
        text.extend_from_slice(&[0, 0, 0, 0]); // BRCL field at 32
        let load = text.len() as u32 + 2;
        text.extend_from_slice(&[0xc4, 0x28, 0, 0, 0, 0]); // LGRL R2
        text.extend_from_slice(&[0xe3, 0x20, 0xbf, 0xf8, 0xff, 0x24]); // STG R2,-8(R11)
        text.extend_from_slice(&[0x07, 0xfe]);
        let ok = object(&text, &[[32, 0, 36], [load, 2, 7]], &[[1, 0, 36]]);
        let v = verify(&ok).unwrap();
        assert!(matches!(v.patches[1], (p, Destination::Symbol(7)) if p == load));
        for (at, byte) in [(load as usize - 1, 0x38), (load as usize + 5, 0x34)] {
            let mut bad = text.clone();
            bad[at] = byte; // LGRL R3, or LG instead of STG
            assert!(verify(&object(&bad, &[[32, 0, 36], [load, 2, 7]], &[[1, 0, 36]])).is_err());
        }
        assert!(verify(&object(&text, &[[32, 0, 36], [load, 0, 36]], &[[1, 0, 36]])).is_err());
    }

    /// Prologue, arity check, one poll and a return. Returns the text,
    /// fixups and states the T1 emitter would produce.
    fn polled() -> (Vec<u8>, Vec<[u32; 3]>, Vec<[u32; 3]>) {
        let mut t = body();
        t.truncate(36); // prologue, CGHI and the arity BRCL field at 32
        let poll = t.len() as u32; // CGHSI 80(R13),0
        t.extend_from_slice(&[0xe5, 0x58, 0xd0, 0x50, 0, 0, 0xc0, 0x84, 0, 0, 0, 0]);
        t.extend_from_slice(&[0xe3, 0x10, 0xd0, 0x50, 0x00, 0x04]); // LG R1,80(R13)
        t.extend_from_slice(&[0xb9, 0x04, 0x00, 0x2d, 0xb9, 0x04, 0x00, 0x3b]);
        let larl = t.len() as u32 + 2;
        t.extend_from_slice(&[0xc0, 0x40, 0, 0, 0, 0]);
        t.extend_from_slice(&POLL_CALL);
        let ret = t.len() as u32;
        t.extend_from_slice(&POLL_STATUS);
        t.extend_from_slice(&[0, 0, 0, 0]);
        let landing = t.len() as u32;
        t.extend_from_slice(&[0xa7, 0x09, 0, 0, 0x07, 0xfe]); // LGHI R0,0; BR R14
        let fixups = vec![
            [32, 0, landing],
            [poll + 8, 0, landing],
            [larl, 3, ret],
            [ret + 10, 0, landing],
        ];
        (t, fixups, vec![[1, 0, poll], [1, 2, landing]])
    }

    fn polled_object(text: &[u8], fixups: &[[u32; 3]], states: &[[u32; 3]], ret: u32) -> Vec<u8> {
        let mut out = object(text, fixups, states);
        // Insert the poll map word between fixups and states.
        let at = 60 + 12 * fixups.len();
        out.splice(at..at, (ret | 0x8000_0000).to_le_bytes());
        out[52..56].copy_from_slice(&1u32.to_le_bytes());
        out
    }

    #[test]
    fn polls_map_their_exact_return() {
        let (text, fixups, states) = polled();
        let ret = fixups[2][2];
        let ok = polled_object(&text, &fixups, &states, ret);
        let v = verify(&ok).unwrap();
        assert_eq!(v.metadata.polls, [ret]);
        assert_eq!(v.metadata.resumes[1].phase, Phase::AfterPoll);
        let mut wrong_return = fixups.clone();
        wrong_return[2][2] = ret + 2;
        assert!(verify(&polled_object(&text, &wrong_return, &states, ret)).is_err());
        let mut wrong_landing = states.clone();
        wrong_landing[1][2] -= 2;
        assert!(verify(&polled_object(&text, &fixups, &wrong_landing, ret)).is_err());
        assert!(verify(&polled_object(&text, &fixups, &states, ret + 2)).is_err());
    }

    #[test]
    fn rejects_shapes_outside_the_subset() {
        let text = body();
        // Odd branch target, a non-branch fixup site and an unknown kind.
        for fix in [[32, 0, 37], [28, 0, 36], [32, 2, 36]] {
            assert!(verify(&object(&text, &[fix], &[[1, 0, 36]])).is_err());
        }
        // A wrong frame size in AGFI and a later prologue mutation.
        for (at, byte) in [(25, 0xd0), (17, 0x05)] {
            let mut bad = text.clone();
            bad[at] = byte;
            assert!(verify(&object(&bad, &[[32, 0, 36]], &[[1, 0, 36]])).is_err());
        }
        // Only Before states, at even and ordered PCs.
        assert!(verify(&object(&text, &[[32, 0, 36]], &[[1, 1, 36]])).is_err());
        assert!(verify(&object(&text, &[[32, 0, 36]], &[[1, 0, 37]])).is_err());
    }
}
