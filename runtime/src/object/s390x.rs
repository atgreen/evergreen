//! Linux s390x template subset. The EGC1 envelope stays little-endian.
//! The text holds big-endian z/Architecture instructions. A fixup names
//! the 32-bit immediate of a RIL instruction, two bytes after its start.
//! Anything outside the accepted subset is rejected, never guessed.
use super::{Destination, LoadError, Metadata, Phase, Reader, Resume, Verified};
use crate::{
    abi::*,
    verify::{self, Frame, Target},
};

/// AGHI R15,-16; STG R11,0(R15); STG R14,8(R15); LGR R11,R15.
const LINK: [u8; 20] = [
    0xa7, 0xfb, 0xff, 0xf0, 0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24, 0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x24,
    0xb9, 0x04, 0x00, 0xbf,
];

/// BRCL with any condition mask. Its immediate starts at byte 2.
fn relative_branch(text: &[u8], pos: usize) -> bool {
    matches!(text.get(pos.wrapping_sub(2)..pos), Some([0xc0, m]) if m & 0x0f == 4 && m >> 4 != 0)
}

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
    verify::maps(Target::LinuxS390x, frame, len, &[], &[]).map_err(LoadError::Abi)?;
    let mut resumes = Vec::new();
    let mut prev: Option<(u32, u32)> = None;
    for _ in 0..states {
        let operation = r.word()?;
        let kind = r.word()?;
        let pc = r.word()?;
        if kind != 0
            || pc >= len
            || !pc.is_multiple_of(2)
            || prev.is_some_and(|(op, p)| pc < p || op == operation)
        {
            return Err(LoadError::Resume);
        }
        resumes.push(Resume {
            operation,
            phase: Phase::Before,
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
