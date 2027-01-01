// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Share identical resume tables within a mapped section. Each function
//! chooses fixed widths for its operation numbers and instruction offsets.
//! The flags describing its calls stay private to that function.
use super::{HashMap, LoadError, Reader, put};

#[derive(Default)]
pub(crate) struct Tables {
    pub(crate) bytes: Vec<u8>,
    offsets: HashMap<Vec<u8>, u32>,
}

#[derive(Clone, Copy)]
pub(super) struct Widths {
    operation: usize,
    pc: usize,
}

impl Widths {
    pub(super) fn stride(self) -> usize {
        self.operation + 1 + self.pc
    }

    pub(super) fn row(self, bytes: &[u8]) -> (u32, u32, u32) {
        fn number(data: &[u8]) -> u32 {
            match *data {
                [a] => a.into(),
                [a, b] => u16::from_le_bytes([a, b]).into(),
                [a, b, c] => u32::from_le_bytes([a, b, c, 0]),
                [a, b, c, d] => u32::from_le_bytes([a, b, c, d]),
                _ => unreachable!(),
            }
        }
        let (op, rest) = bytes.split_at(self.operation);
        (number(op), rest[0].into(), number(&rest[1..]))
    }
}

impl Tables {
    pub(super) fn save(
        &mut self,
        out: &mut Vec<u8>,
        rows: &[u8],
        compact: bool,
    ) -> Result<(), LoadError> {
        let mut input = Reader(rows);
        let mut max_op = 0;
        let mut max_pc = 0;
        while !input.0.is_empty() {
            let (op, _, pc) = input.record(compact)?;
            max_op = max_op.max(op);
            max_pc = max_pc.max(pc);
        }
        let width = |v: u32| 4 - (v.leading_zeros() as usize / 8).min(3);
        let op_bytes = width(max_op);
        let pc_bytes = width(max_pc);
        let mut table = Vec::with_capacity(rows.len());
        let mut input = Reader(rows);
        while !input.0.is_empty() {
            let (op, kind, pc) = input.record(compact)?;
            table.extend_from_slice(&op.to_le_bytes()[..op_bytes]);
            table.push(u8::try_from(kind).map_err(|_| LoadError::Format)?);
            table.extend_from_slice(&pc.to_le_bytes()[..pc_bytes]);
        }
        let at = if let Some(&at) = self.offsets.get(&table) {
            at
        } else {
            let at = u32::try_from(self.bytes.len()).map_err(|_| LoadError::Bounds)?;
            self.bytes.extend_from_slice(&table);
            self.offsets.insert(table, at);
            at
        };
        put(out, at);
        out.push(((op_bytes << 4) | pc_bytes) as u8);
        Ok(())
    }
}

pub(super) fn read<'a>(
    r: &mut Reader<'_>,
    tables: &'a [u8],
    count: usize,
) -> Result<(&'a [u8], Widths), LoadError> {
    let at = r.word()? as usize;
    let (&width, tail) = r.0.split_first().ok_or(LoadError::Bounds)?;
    r.0 = tail;
    let operation = (width >> 4) as usize;
    let pc = (width & 15) as usize;
    if !(1..=4).contains(&operation) || !(1..=4).contains(&pc) {
        return Err(LoadError::Format);
    }
    let widths = Widths { operation, pc };
    let len = count
        .checked_mul(widths.stride())
        .ok_or(LoadError::Bounds)?;
    let rows = tables
        .get(at..)
        .and_then(|b| b.get(..len))
        .ok_or(LoadError::Bounds)?;
    Ok((rows, widths))
}

#[test]
fn shared_tables_round_trip_all_widths_and_bound_ranges() {
    let mut tables = Tables::default();
    for op in [0u32, 256, 65536, u32::MAX] {
        for pc in [255u32, 32768, 65536, 1 << 24] {
            let row = [op, 32, pc]
                .into_iter()
                .flat_map(u32::to_le_bytes)
                .collect::<Vec<_>>();
            let mut prefix = Vec::new();
            tables.save(&mut prefix, &row, false).unwrap();
            let size = tables.bytes.len();
            let mut other = Vec::new();
            tables.save(&mut other, &row, false).unwrap();
            assert_eq!(prefix, other);
            assert_eq!(tables.bytes.len(), size);
            let (bytes, widths) = read(&mut Reader(&prefix), &tables.bytes, 1).unwrap();
            assert_eq!(widths.row(bytes), (op, 32, pc));
            assert!(read(&mut Reader(&prefix), &tables.bytes, 2).is_err());
            prefix[4] = 0x15;
            assert!(read(&mut Reader(&prefix), &tables.bytes, 1).is_err());
        }
    }
}
