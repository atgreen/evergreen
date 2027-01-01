// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Relocations are needed for full replay and subsequent saves. Leave the
//! frame and stack maps in the prefix and share directly readable resume tables.
//! Each prefix begins with its first row, so a second save can restore
//! individual objects without depending on publication order.

use crate::code::{deflate, inflate};
use crate::object::LoadError;
use crate::object::saved;

// Three little-endian words per row, transposed by byte. The first word
// is a position delta within this function. Long runs of high zero bytes
// and repeated relocation kinds compress well with our existing codec.
const COLUMNS: usize = 12;

#[derive(Default)]
pub(super) struct Writer {
    columns: [Vec<u8>; COLUMNS],
    pub(super) tables: saved::Tables,
}

impl Writer {
    pub(super) fn extract(&mut self, prefix: &[u8], text_len: usize) -> Result<Vec<u8>, String> {
        let first = u32::try_from(self.columns[0].len()).map_err(|_| "too many relocations")?;
        let mut previous = 0;
        let mut short = first.to_le_bytes().to_vec();
        saved::extract_fixes(
            prefix,
            &mut short,
            &mut self.tables,
            |position, kind, value| {
                let delta = position - previous;
                previous = position;
                let bytes = [delta, kind, value].into_iter().flat_map(u32::to_le_bytes);
                for (column, byte) in self.columns.iter_mut().zip(bytes) {
                    column.push(byte);
                }
            },
        )
        .map_err(|_| "invalid relocation prefix")?;
        // Verify that the representation used on a later save recovers
        // every byte of this already-verified prefix.
        let recovered = restore(
            &short,
            text_len,
            &self.tables.bytes,
            self.columns[0].len(),
            |col, row| self.columns[col][row],
        )
        .map_err(|_| "cannot restore relocation prefix")?;
        if recovered != prefix {
            return Err("inconsistent relocation prefix".into());
        }
        Ok(short)
    }

    pub(super) fn append(self, out: &mut Vec<u8>) -> Result<(), String> {
        out.extend_from_slice(&self.tables.bytes);
        out.extend_from_slice(&self.tables.bytes.len().to_le_bytes());
        drop(self.tables);
        let plain = self.columns.concat();
        drop(self.columns);
        let packed = deflate::deflate(&plain);
        // Check the actual stream before publishing the executable.
        let mut check = vec![0; plain.len()];
        if inflate::inflate_raw_into(&packed, &mut check)? != packed.len() || check != plain {
            return Err("inconsistent saved relocations".into());
        }
        out.extend_from_slice(&packed);
        out.extend_from_slice(&packed.len().to_le_bytes());
        Ok(())
    }
}

// Startup splits the two length-delimited trailers without inflating either.
#[derive(Clone, Copy)]
pub(super) struct Packed<'a> {
    fixes: &'a [u8],
    pub(super) tables: &'a [u8],
}

pub(super) fn split<'a>(input: &mut &'a [u8]) -> Result<Packed<'a>, String> {
    let fixes = trailer(input)?;
    let tables = trailer(input)?;
    Ok(Packed { fixes, tables })
}

fn trailer<'a>(input: &mut &'a [u8]) -> Result<&'a [u8], String> {
    let (bytes, len) = input
        .split_last_chunk()
        .ok_or("missing relocation length")?;
    let start = bytes
        .len()
        .checked_sub(usize::from_le_bytes(*len))
        .ok_or("short relocation archive")?;
    let (rest, packed) = bytes.split_at(start);
    *input = rest;
    Ok(packed)
}

pub(super) struct Rows<'a>(Vec<u8>, &'a [u8]);

impl<'a> Rows<'a> {
    pub(super) fn read(archive: Packed<'a>, text_len: usize) -> Result<Self, String> {
        Ok(Self(inflate_rows(archive.fixes, text_len)?, archive.tables))
    }

    pub(super) fn restore(&self, short: &[u8], text_len: usize) -> Result<Vec<u8>, LoadError> {
        let rows = self.0.len() / COLUMNS;
        restore(short, text_len, self.1, rows, |col, row| {
            self.0[col * rows + row]
        })
    }
}

fn inflate_rows(packed: &[u8], text_len: usize) -> Result<Vec<u8>, String> {
    // Verified x64 displacements occupy four non-overlapping bytes.
    let limit = (text_len / 4)
        .checked_mul(COLUMNS)
        .ok_or("large relocation archive")?;
    let (plain, used) = inflate::inflate_prefix(packed, limit)?;
    if used != packed.len() || !plain.len().is_multiple_of(COLUMNS) {
        return Err("invalid relocation stream".into());
    }
    Ok(plain)
}

fn restore(
    short: &[u8],
    text_len: usize,
    tables: &[u8],
    rows: usize,
    byte: impl Fn(usize, usize) -> u8,
) -> Result<Vec<u8>, LoadError> {
    let (first, prefix) = short.split_first_chunk().ok_or(LoadError::Bounds)?;
    let first = u32::from_le_bytes(*first) as usize;
    if first > rows {
        return Err(LoadError::Bounds);
    }
    let mut position = 0u32;
    saved::restore_fixes(prefix, text_len, tables, |i| {
        let row = first + i;
        if row >= rows {
            return Err(LoadError::Bounds);
        }
        let word = |col: usize| u32::from_le_bytes(std::array::from_fn(|j| byte(col + j, row)));
        position = position.checked_add(word(0)).ok_or(LoadError::Bounds)?;
        Ok((position, word(4), word(8)))
    })
}

#[test]
fn archive_bounds_and_exact_stream_length() {
    assert!(split(&mut &[0; 7][..]).is_err());
    assert!(split(&mut &usize::MAX.to_le_bytes()[..]).is_err());
    let raw = [1u8; 2 * COLUMNS];
    let mut stream = deflate::deflate(&raw);
    let rows = inflate_rows(&stream, 8).unwrap();
    assert_eq!(rows, raw);
    assert!(inflate_rows(&stream, 7).is_err());
    assert!(inflate_rows(&stream[..stream.len() - 1], 8).is_err());
    stream.push(0);
    assert!(inflate_rows(&stream, 8).is_err());
    assert!(inflate_rows(&deflate::deflate(&raw[..COLUMNS + 1]), 8).is_err());
}

#[test]
fn mixed_widths_recover_independent_functions() {
    use crate::{abi::*, verify::Target};

    // One wide function with a large operand, followed by two compact
    // fixups whose positions start again from zero. Keep the map bytes.
    let prefix = |count: u32, text_len: u32| {
        [
            OBJECT_MAGIC,
            Target::X64 as u32,
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION,
            1,
            1,
            0,
            0,
            text_len,
            count,
            1,
            0,
        ]
        .into_iter()
        .flat_map(u32::to_le_bytes)
        .collect::<Vec<_>>()
    };
    let mut wide = prefix(1, 70000);
    wide.extend(
        [65536u32, 10, 0x12345678, 55]
            .into_iter()
            .flat_map(u32::to_le_bytes),
    );
    let mut compact = prefix(0x80000002, 96);
    compact.extend([25, 0, 10, 1, 0, 49, 0, 10, 0xff, 0xff, 55, 0, 0, 0]);
    // Give both formats the same resume row after their stack map.
    for object in [&mut wide, &mut compact] {
        object[56..60].copy_from_slice(&1u32.to_le_bytes());
    }
    wide.extend([77u32, 1, 56].into_iter().flat_map(u32::to_le_bytes));
    compact.extend([77, 0, 1, 56, 0]);
    let mut writer = Writer::default();
    let a = writer.extract(&wide, 70000).unwrap();
    let mut b = writer.extract(&compact, 96).unwrap();
    assert_eq!(writer.tables.bytes, [77, 1, 56]);
    let mut output = vec![42];
    writer.append(&mut output).unwrap();
    let mut body = &output[..];
    let rows = Rows::read(split(&mut body).unwrap(), 70096).unwrap();
    assert_eq!(body, [42]);
    assert_eq!(rows.restore(&b, 96).unwrap(), compact);
    assert_eq!(rows.restore(&a, 70000).unwrap(), wide);
    assert!(rows.restore(&b, 4).is_err());
    let mut invalid = b.clone();
    let at = invalid.len() - 5;
    invalid[at..at + 4].fill(0xff);
    assert!(rows.restore(&invalid, 96).is_err());
    b[..4].fill(0); // The wide position cannot be narrowed to 16 bits.
    assert!(rows.restore(&b, 96).is_err());
}
