// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Execution-local shallow bindings. Page indexes survive Vec growth.
//! Since bindings unwind in reverse order, every new path can be released
//! by undoing one link and truncating the page arena to its previous length.

const BITS: u32 = 5;
const WIDTH: usize = 1 << BITS;

struct Page {
    shift: u32,
    present: u32,
    words: [usize; WIDTH],
}

impl Page {
    fn get(&self, slot: usize) -> Option<usize> {
        (self.present & (1 << slot) != 0).then_some(self.words[slot])
    }

    fn set(&mut self, slot: usize, word: usize) {
        self.present |= 1 << slot;
        self.words[slot] = word;
    }
}

#[derive(Default)]
pub(super) struct Table {
    root: Option<usize>,
    pages: Vec<Page>,
}

pub(super) struct Undo {
    root: Option<usize>,
    length: usize,
    // First modified slot in a preexisting page. A previous value can
    // occur only in a leaf, so no internal page index is ever traced.
    touched: Option<(usize, usize)>,
    pub previous: Option<usize>,
}

fn shift(index: u32) -> u32 {
    ((31 - (index | 1).leading_zeros()) / BITS) * BITS
}

fn slot(index: u32, shift: u32) -> usize {
    (index >> shift) as usize & (WIDTH - 1)
}

impl Table {
    fn push(&mut self, shift: u32) -> usize {
        let id = self.pages.len();
        self.pages.push(Page {
            shift,
            present: 0,
            words: [0; WIDTH],
        });
        id
    }

    pub fn empty(&self) -> bool {
        self.root.is_none() && self.pages.is_empty()
    }

    pub fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        self.pages
            .iter_mut()
            .filter(|p| p.shift == 0)
            .flat_map(|page| {
                let mask = page.present;
                page.words
                    .iter_mut()
                    .enumerate()
                    .filter_map(move |(i, v)| (mask & (1 << i) != 0).then_some(v))
            })
    }

    pub fn lookup(&mut self, index: u32) -> Option<&mut usize> {
        let mut id = self.root?;
        if shift(index) > self.pages[id].shift {
            return None;
        }
        loop {
            let page = &self.pages[id];
            let i = slot(index, page.shift);
            let value = page.get(i)?;
            if page.shift == 0 {
                return Some(&mut self.pages[id].words[i]);
            }
            id = value;
        }
    }

    pub fn bind(
        &mut self,
        index: u32,
        value: usize,
    ) -> Result<Undo, std::collections::TryReserveError> {
        let mut undo = Undo {
            root: self.root,
            length: self.pages.len(),
            previous: None,
            touched: None,
        };
        let height = shift(index);
        let mut id = match self.root {
            Some(id) => id,
            None => {
                self.pages.try_reserve_exact((height / BITS + 1) as usize)?;
                self.push(height)
            }
        };
        let mut level = self.pages[id].shift;
        if level < height {
            // The new high digit is nonzero. The old tree hangs off digit 0.
            self.pages
                .try_reserve_exact(((height - level + height) / BITS) as usize)?;
            while level < height {
                level += BITS;
                let parent = self.push(level);
                self.pages[parent].set(0, id);
                id = parent;
            }
        }
        self.root = Some(id);
        loop {
            let i = slot(index, level);
            let old = self.pages[id].get(i);
            if level == 0 {
                if id < undo.length {
                    undo.touched = Some((id, i));
                    undo.previous = old;
                }
                self.pages[id].set(i, value);
                return Ok(undo);
            }
            if let Some(child) = old {
                id = child;
            } else {
                if id < undo.length {
                    self.pages.try_reserve((level / BITS) as usize)?;
                    undo.touched = Some((id, i));
                }
                let child = self.push(level - BITS);
                self.pages[id].set(i, child);
                id = child;
            }
            level -= BITS;
        }
    }

    pub fn restore(&mut self, undo: Undo) {
        self.pages.truncate(undo.length);
        self.root = undo.root;
        if let Some((id, i)) = undo.touched {
            if let Some(word) = undo.previous {
                self.pages[id].set(i, word);
            } else {
                self.pages[id].present &= !(1 << i);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sparse_paths_and_shadowing() {
        let mut table = Table::default();
        let mut log = Vec::new();
        let mut expected = std::collections::BTreeMap::new();
        for index in [
            0,
            1,
            31,
            32,
            1024,
            u32::MAX,
            0,
            1023,
            64,
            1 << 31,
            32,
            1,
            31,
            u32::MAX,
        ] {
            let value = log.len() * 2;
            let undo = table.bind(index, value).unwrap();
            log.push((index, expected.insert(index, value), undo));
            for (&k, v) in &expected {
                assert_eq!(table.lookup(k).as_deref(), Some(v));
            }
            assert_eq!(table.roots().count(), expected.len());
        }
        while let Some((index, previous, undo)) = log.pop() {
            table.restore(undo);
            assert_eq!(table.lookup(index).copied(), previous);
        }
        assert!(table.empty());
        let undo = table
            .bind(u32::MAX, crate::abi::MARKER_TAG as usize)
            .unwrap();
        assert_eq!(table.pages.len(), 7);
        assert_eq!(table.lookup(31), None);
        assert!(table.lookup(u32::MAX).is_some());
        table.restore(undo);
        assert!(table.empty());
    }
}
