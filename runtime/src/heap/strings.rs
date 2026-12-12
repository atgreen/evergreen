//! Variable-sized unboxed leaves. Keep from-space alive through the whole
//! evacuation so that a recycled address cannot alias a forwarding key.
use crate::{
    abi::{HEAP_TAG, TAG_MASK},
    data::PackedString,
};
use std::collections::{HashMap, HashSet};

const BUDGET: usize = 64 * 1024;

#[derive(Default)]
pub(crate) struct Strings {
    fresh: HashMap<usize, PackedString>,
    survivors: HashMap<usize, PackedString>,
    old: HashMap<usize, PackedString>,
    allocated: usize,
    promoted: usize,
    pub moves: usize,
}

impl Strings {
    pub fn allocate(&mut self, text: &str) -> Option<usize> {
        let s = PackedString::new(text)?;
        let value = s.tagged();
        self.allocated += s.bytes();
        self.fresh.insert(value, s);
        Some(value)
    }

    pub fn due(&self) -> bool {
        self.allocated >= BUDGET || self.major_due()
    }

    pub(super) fn major_due(&self) -> bool {
        self.promoted >= BUDGET
    }

    pub(super) fn bytes(&self) -> usize {
        self.allocated
            + self
                .survivors
                .values()
                .chain(self.old.values())
                .map(PackedString::bytes)
                .sum::<usize>()
    }

    fn young(&self, value: usize) -> Option<&PackedString> {
        if value & TAG_MASK as usize != HEAP_TAG as usize {
            return None;
        }
        self.fresh
            .get(&value)
            .or_else(|| self.survivors.get(&value))
    }

    pub(super) fn is_young(&self, value: usize) -> bool {
        self.young(value).is_some()
    }

    pub(super) fn is_old(&self, value: usize) -> bool {
        self.old.contains_key(&value)
    }

    pub fn text(&self, value: usize) -> Option<String> {
        self.young(value)
            .or_else(|| self.old.get(&value))
            .map(PackedString::text)
    }

    pub(super) fn sweep(&mut self, marked: &HashSet<usize>, hashes: &mut HashMap<usize, u32>) {
        self.old.retain(|key, _| {
            if marked.contains(key) {
                return true;
            }
            hashes.remove(key);
            false
        });
        self.promoted = 0;
    }
}

#[derive(Default)]
pub(super) struct Copies {
    forward: HashMap<usize, usize>,
    survivors: HashMap<usize, PackedString>,
}

impl Copies {
    pub fn copy(
        &mut self,
        space: &mut Strings,
        value: usize,
        hashes: &mut HashMap<usize, u32>,
    ) -> usize {
        let Some(source) = space.young(value) else {
            return value;
        };
        if let Some(&target) = self.forward.get(&value) {
            return target;
        }
        let copy = source.clone();
        let target = copy.tagged();
        if space.survivors.contains_key(&value) {
            space.promoted += copy.bytes();
            space.old.insert(target, copy);
        } else {
            self.survivors.insert(target, copy);
        }
        if let Some(hash) = hashes.remove(&value) {
            hashes.insert(target, hash);
        }
        self.forward.insert(value, target);
        space.moves += 1;
        target
    }

    pub fn contains(&self, word: usize) -> bool {
        self.survivors.contains_key(&word)
    }

    pub fn finish(self, space: &mut Strings, hashes: &mut HashMap<usize, u32>) {
        if !hashes.is_empty() {
            for key in space.fresh.keys().chain(space.survivors.keys()) {
                hashes.remove(key);
            }
        }
        space.fresh.clear();
        space.allocated = 0;
        space.survivors = self.survivors;
    }
}
