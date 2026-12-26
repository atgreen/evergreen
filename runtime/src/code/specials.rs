// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Execution-local shallow bindings. Page indexes survive Vec growth.
//! Since bindings unwind in reverse order, every new path can be released
//! by undoing one link and truncating the page arena to its previous length.

const DIRECT: usize = 8;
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
    // The first binding in each bucket owns it until unwound. A
    // collision uses the radix tree for the entire inner extent.
    direct: [Option<(u32, usize)>; DIRECT],
    root: Option<usize>,
    pages: Vec<Page>,
}

impl Table {
    /// No binding is in effect: every one has been unwound.
    pub(super) fn is_empty(&self) -> bool {
        self.root.is_none() && self.pages.is_empty() && self.direct.iter().all(Option::is_none)
    }
}

// A bind owns a direct slot or adds a sparse path. In either case
// only a shadowed value in the undo record is a GC root.
pub(super) enum Undo {
    Direct {
        slot: usize,
        previous: Option<usize>,
    },
    Root {
        root: Option<usize>,
        length: usize,
    },
    Clear {
        id: usize,
        slot: usize,
        length: usize,
    },
    Shadow {
        id: usize,
        slot: usize,
        previous: usize,
    },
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
        self.root.is_none() && self.pages.is_empty() && self.direct.iter().all(Option::is_none)
    }

    pub fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        let tree = self
            .pages
            .iter_mut()
            .filter(|p| p.shift == 0)
            .flat_map(|page| {
                let mask = page.present;
                page.words
                    .iter_mut()
                    .enumerate()
                    .filter_map(move |(i, v)| (mask & (1 << i) != 0).then_some(v))
            });
        self.direct
            .iter_mut()
            .flatten()
            .map(|(_, value)| value)
            .chain(tree)
    }

    pub fn lookup(&mut self, index: u32) -> Option<&mut usize> {
        if let Some((key, value)) = &mut self.direct[index as usize % DIRECT]
            && *key == index
        {
            return Some(value);
        }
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
        let slot = index as usize % DIRECT;
        let cell = &mut self.direct[slot];
        if cell.is_none_or(|(key, _)| key == index) {
            let previous = cell.replace((index, value)).map(|(_, old)| old);
            return Ok(Undo::Direct { slot, previous });
        }
        self.bind_sparse(index, value)
    }

    fn bind_sparse(
        &mut self,
        index: u32,
        value: usize,
    ) -> Result<Undo, std::collections::TryReserveError> {
        let length = self.pages.len();
        let mut undo = Undo::Root {
            root: self.root,
            length,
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
                if id < length {
                    undo = match old {
                        Some(previous) => Undo::Shadow {
                            id,
                            slot: i,
                            previous,
                        },
                        None => Undo::Clear {
                            id,
                            slot: i,
                            length,
                        },
                    };
                }
                self.pages[id].set(i, value);
                return Ok(undo);
            }
            if let Some(child) = old {
                id = child;
            } else {
                if id < length {
                    self.pages.try_reserve((level / BITS) as usize)?;
                    undo = Undo::Clear {
                        id,
                        slot: i,
                        length,
                    };
                }
                let child = self.push(level - BITS);
                self.pages[id].set(i, child);
                id = child;
            }
            level -= BITS;
        }
    }

    pub fn restore(&mut self, undo: Undo) {
        match undo {
            Undo::Direct { slot, previous } => match previous {
                Some(value) => self.direct[slot].as_mut().unwrap().1 = value,
                None => self.direct[slot] = None,
            },
            Undo::Root { root, length } => {
                self.pages.truncate(length);
                self.root = root;
            }
            Undo::Clear { id, slot, length } => {
                self.pages.truncate(length);
                self.pages[id].present &= !(1 << slot);
            }
            Undo::Shadow { id, slot, previous } => self.pages[id].words[slot] = previous,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn colliding_bindings_keep_their_storage_until_unwound() {
        let mut table = Table::default();
        let a = u32::MAX;
        let b = a - DIRECT as u32;
        let marker = crate::abi::MARKER_TAG as usize;
        let outer = table.bind(a, marker).unwrap();
        assert!(table.pages.is_empty());
        assert_eq!(table.lookup(b), None);
        let collision = table.bind(b, 20).unwrap();
        assert!(!table.pages.is_empty());
        let shadow = table.bind(a, 30).unwrap();
        let other = table.bind(b, 40).unwrap();
        *table.lookup(a).unwrap() = 50;
        assert_eq!(table.lookup(b).copied(), Some(40));
        table.restore(other);
        assert_eq!(table.lookup(a).copied(), Some(50));
        table.restore(shadow);
        assert_eq!(table.lookup(a).copied(), Some(marker));
        assert_eq!(table.lookup(b).copied(), Some(20));
        table.restore(collision);
        assert!(!table.empty());
        table.restore(outer);
        assert!(table.empty());

        let next = table.bind(b, 0).unwrap();
        assert!(table.pages.is_empty());
        assert_eq!(table.lookup(a), None);
        assert_eq!(table.lookup(b).copied(), Some(0));
        table.restore(next);
        assert!(table.empty());
    }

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
        // Force a collision so this also exercises the deepest sparse path.
        let first = table.bind(u32::MAX - DIRECT as u32, 0).unwrap();
        let undo = table
            .bind(u32::MAX, crate::abi::MARKER_TAG as usize)
            .unwrap();
        assert_eq!(table.pages.len(), 7);
        assert_eq!(table.lookup(31), None);
        assert!(table.lookup(u32::MAX).is_some());
        table.restore(undo);
        table.restore(first);
        assert!(table.empty());
    }
}
