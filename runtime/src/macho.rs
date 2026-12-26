// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A saved macOS executable keeps its image inside the code signature.
//!
//! The image and its footer go at the end of the string table, the last
//! data in `__LINKEDIT`, and both the table and the segment grow to cover
//! them. The code signature then follows, so `codesign --strict` accounts
//! for every byte, and the image is found at the end of the string table
//! rather than at the end of the file.

const MH_MAGIC_64: u32 = 0xfeed_facf;
const LC_SYMTAB: u32 = 0x2;
const LC_SEGMENT_64: u32 = 0x19;
const LC_CODE_SIGNATURE: u32 = 0x1d;
const HEADER: usize = 32;
/// `__LINKEDIT` virtual sizes are whole Apple silicon pages.
const SEGMENT_ALIGN: u64 = 0x4000;

fn word(bytes: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(bytes.get(at..at + 4)?.try_into().ok()?))
}

fn put(bytes: &mut [u8], at: usize, value: u32) {
    bytes[at..at + 4].copy_from_slice(&value.to_le_bytes());
}

fn put64(bytes: &mut [u8], at: usize, value: u64) {
    bytes[at..at + 8].copy_from_slice(&value.to_le_bytes());
}

fn long(bytes: &[u8], at: usize) -> Option<u64> {
    Some(u64::from_le_bytes(bytes.get(at..at + 8)?.try_into().ok()?))
}

/// The offsets of the load commands this module edits.
struct Commands {
    symtab: usize,
    linkedit: usize,
    signature: Option<usize>,
}

/// Bytes of the header and load commands of a 64-bit Mach-O file that
/// starts with HEADER_BYTES, or None for any other file.
pub fn commands_size(header_bytes: &[u8]) -> Option<usize> {
    (word(header_bytes, 0)? == MH_MAGIC_64).then(|| HEADER + word(header_bytes, 20).unwrap_or(0) as usize)
}

fn scan(bytes: &[u8]) -> Result<Commands, String> {
    let size = commands_size(bytes).ok_or("not a 64-bit Mach-O file")?;
    if bytes.len() < size {
        return Err("truncated Mach-O load commands".into());
    }
    let count = word(bytes, 16).unwrap() as usize;
    let (mut symtab, mut linkedit, mut signature) = (None, None, None);
    let mut at = HEADER;
    for _ in 0..count {
        let (kind, length) = (word(bytes, at).ok_or("truncated")?, word(bytes, at + 4).ok_or("truncated")? as usize);
        if length < 8 || at + length > size {
            return Err("Mach-O load command outside the header".into());
        }
        match kind {
            LC_SYMTAB => symtab = Some(at),
            LC_SEGMENT_64 if bytes.get(at + 8..at + 24) == Some(b"__LINKEDIT\0\0\0\0\0\0") => linkedit = Some(at),
            LC_CODE_SIGNATURE => signature = Some(at),
            _ => {}
        }
        at += length;
    }
    Ok(Commands {
        symtab: symtab.ok_or("Mach-O file has no symbol table")?,
        linkedit: linkedit.ok_or("Mach-O file has no __LINKEDIT segment")?,
        signature,
    })
}

/// Where the string table of the Mach-O file whose header and load
/// commands are HEADER_BYTES ends: the end of a saved image's footer.
pub fn payload_end(header_bytes: &[u8]) -> Option<u64> {
    let commands = scan(header_bytes).ok()?;
    let (offset, size) = (word(header_bytes, commands.symtab + 16)?, word(header_bytes, commands.symtab + 20)?);
    Some(u64::from(offset) + u64::from(size))
}

/// Make BYTES, a runtime cut where its saved image began, an unsigned
/// executable whose string table and `__LINKEDIT` end at its end. Any
/// old signature, which follows the string table, is cut off and its
/// load command removed, leaving room for the new one.
pub fn unsigned_base(bytes: &mut Vec<u8>) -> Result<(), String> {
    let commands = scan(bytes)?;
    if let Some(at) = commands.signature {
        let offset = word(bytes, at + 8).unwrap() as usize;
        if offset < bytes.len() {
            bytes.truncate(offset);
        }
        let length = word(bytes, at + 4).unwrap() as usize;
        let end = commands_size(bytes).unwrap();
        bytes.copy_within(at + length..end, at);
        bytes[end - length..end].fill(0);
        let count = word(bytes, 16).unwrap();
        put(bytes, 16, count - 1);
        put(bytes, 20, (end - HEADER - length) as u32);
    }
    let total = bytes.len() as u64;
    cover(bytes, total)
}

/// Grow the string table and `__LINKEDIT` of the executable whose header
/// and load commands begin HEADER_BYTES to end at TOTAL bytes.
pub fn cover(header_bytes: &mut [u8], total: u64) -> Result<(), String> {
    let commands = scan(header_bytes)?;
    let table = u64::from(word(header_bytes, commands.symtab + 16).unwrap());
    let segment = long(header_bytes, commands.linkedit + 40).unwrap();
    if total < table || total < segment {
        return Err("Mach-O string table is past the end of the file".into());
    }
    let size = u32::try_from(total - table).map_err(|_| "saved image too large for a Mach-O string table")?;
    put(header_bytes, commands.symtab + 20, size);
    put64(header_bytes, commands.linkedit + 48, total - segment);
    put64(header_bytes, commands.linkedit + 32, (total - segment).next_multiple_of(SEGMENT_ALIGN));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A header with __LINKEDIT at 0x4000, a string table at 0x4100 of
    /// 0x20 bytes, and a 0x40-byte signature at 0x4120.
    fn executable() -> Vec<u8> {
        let mut bytes = vec![0; 0x4160];
        let mut commands = Vec::new();
        let mut segment = vec![0; 72];
        put(&mut segment, 0, LC_SEGMENT_64);
        put(&mut segment, 4, 72);
        segment[8..18].copy_from_slice(b"__LINKEDIT");
        put64(&mut segment, 32, 0x4000);
        put64(&mut segment, 40, 0x4000);
        put64(&mut segment, 48, 0x160);
        commands.extend(segment);
        let mut symtab = vec![0; 24];
        put(&mut symtab, 0, LC_SYMTAB);
        put(&mut symtab, 4, 24);
        put(&mut symtab, 16, 0x4100);
        put(&mut symtab, 20, 0x20);
        commands.extend(symtab);
        let mut signature = vec![0; 16];
        put(&mut signature, 0, LC_CODE_SIGNATURE);
        put(&mut signature, 4, 16);
        put(&mut signature, 8, 0x4120);
        put(&mut signature, 12, 0x40);
        commands.extend(signature);
        put(&mut bytes, 0, MH_MAGIC_64);
        put(&mut bytes, 16, 3);
        put(&mut bytes, 20, commands.len() as u32);
        bytes[HEADER..HEADER + commands.len()].copy_from_slice(&commands);
        bytes
    }

    #[test]
    fn unsigned_base_drops_the_signature() {
        let mut bytes = executable();
        unsigned_base(&mut bytes).unwrap();
        assert_eq!(bytes.len(), 0x4120);
        assert_eq!(word(&bytes, 16), Some(2));
        assert_eq!(word(&bytes, 20), Some(96));
        assert!(scan(&bytes).unwrap().signature.is_none());
        assert_eq!(payload_end(&bytes), Some(0x4120));
    }

    #[test]
    fn cover_extends_the_table_and_segment() {
        let mut bytes = executable();
        unsigned_base(&mut bytes).unwrap();
        cover(&mut bytes, 0x9010).unwrap();
        assert_eq!(payload_end(&bytes), Some(0x9010));
        let commands = scan(&bytes).unwrap();
        assert_eq!(long(&bytes, commands.linkedit + 48), Some(0x5010));
        assert_eq!(long(&bytes, commands.linkedit + 32), Some(0x8000));
        assert!(cover(&mut bytes, 0x4000).is_err());
    }

    #[test]
    fn other_files_have_no_payload() {
        assert_eq!(commands_size(b"\x7fELF\x02\x01\x01\0"), None);
        assert_eq!(payload_end(b"\x7fELF\x02\x01\x01\0"), None);
    }
}
