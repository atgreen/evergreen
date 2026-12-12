//! Variable-sized objects share forwarding and promotion. A layout number
//! describes physical storage only. Lisp owns slot names and inheritance.
use crate::{
    abi::{FIRST_INSTANCE_LAYOUT, HEAP_TAG, INSTANCE_TAG, SIZE_SHIFT, TAG_MASK},
    data::PackedString,
    verify::header,
};
use std::collections::{HashMap, HashSet};

const BUDGET: usize = 64 * 1024;
const WORDS_PER_CARD: usize = 512 / size_of::<usize>();

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
pub(super) struct Block([usize; 2]);

#[derive(Clone)]
pub(super) enum Object {
    String(PackedString),
    Slots(Box<[Block]>),
}

impl Object {
    fn tagged(&self) -> usize {
        match self {
            Self::String(s) => s.tagged(),
            Self::Slots(words) => words.as_ptr().expose_provenance() + INSTANCE_TAG as usize,
        }
    }

    fn bytes(&self) -> usize {
        match self {
            Self::String(s) => s.bytes(),
            Self::Slots(words) => size_of_val(&**words),
        }
    }

    fn header(&self) -> Option<usize> {
        match self {
            Self::Slots(words) => Some(words[0].0[0]),
            Self::String(_) => None,
        }
    }

    // No header or alignment padding is ever part of the root set.
    pub(super) fn fields(&self) -> impl Iterator<Item = usize> + '_ {
        let words: &[Block] = match self {
            Self::Slots(words) => words,
            Self::String(_) => &[],
        };
        words
            .iter()
            .flat_map(|block| block.0)
            .take(self.header().unwrap_or(0) >> SIZE_SHIFT)
            .skip(1)
    }

    fn field(&mut self, index: usize) -> Option<&mut usize> {
        let word = index.checked_add(1)?;
        if word >= self.header()? >> SIZE_SHIFT {
            return None;
        }
        let Self::Slots(words) = self else {
            return None;
        };
        Some(&mut words[word / 2].0[word % 2])
    }
}

#[derive(Default)]
pub(crate) struct Objects {
    fresh: HashMap<usize, Object>,
    survivors: HashMap<usize, Object>,
    old: HashMap<usize, Object>,
    sizes: HashMap<u32, u32>,
    pub(super) dirty: HashSet<(usize, usize)>,
    allocated: usize,
    promoted: usize,
    pub string_moves: usize,
}

impl Objects {
    fn insert(&mut self, object: Object) -> Option<usize> {
        let value = object.tagged();
        self.fresh.try_reserve(1).ok()?;
        self.allocated = self.allocated.checked_add(object.bytes())?;
        self.fresh.insert(value, object);
        Some(value)
    }

    pub fn string(&mut self, text: &str) -> Option<usize> {
        self.insert(Object::String(PackedString::new(text)?))
    }

    pub(super) fn instance(&mut self, layout: u32, slots: &[usize]) -> Option<usize> {
        let count = u32::try_from(slots.len()).ok()?.checked_add(1)?;
        if layout < FIRST_INSTANCE_LAYOUT || self.sizes.get(&layout).is_some_and(|&n| n != count) {
            return None;
        }
        let len = (count as usize).div_ceil(2);
        let mut words = Vec::new();
        words.try_reserve_exact(len).ok()?;
        words.resize(len, Block::default());
        words[0].0[0] = header(layout, count).ok()? as usize;
        for (i, &value) in (1..).zip(slots) {
            words[i / 2].0[i % 2] = value;
        }
        self.sizes.try_reserve(1).ok()?;
        let value = self.insert(Object::Slots(words.into_boxed_slice()))?;
        self.sizes.insert(layout, count);
        Some(value)
    }

    pub fn due(&self) -> bool {
        self.allocated >= BUDGET || self.major_due()
    }

    pub(super) fn major_due(&self) -> bool {
        self.promoted >= BUDGET
    }

    pub(super) fn string_bytes(&self) -> usize {
        self.fresh
            .values()
            .chain(self.survivors.values())
            .chain(self.old.values())
            .filter_map(|obj| match obj {
                Object::String(s) => Some(s.bytes()),
                _ => None,
            })
            .sum()
    }

    fn young(&self, value: usize) -> Option<&Object> {
        if !matches!((value & TAG_MASK as usize) as u32, HEAP_TAG | INSTANCE_TAG) {
            return None;
        }
        self.fresh
            .get(&value)
            .or_else(|| self.survivors.get(&value))
    }

    pub(super) fn is_young(&self, value: usize) -> bool {
        self.young(value).is_some()
    }

    pub(super) fn get(&self, value: usize) -> Option<&Object> {
        self.young(value).or_else(|| self.old.get(&value))
    }

    pub fn text(&self, value: usize) -> Option<String> {
        match self.get(value)? {
            Object::String(s) => Some(s.text()),
            _ => None,
        }
    }

    pub(super) fn layout(&self, value: usize) -> Option<u32> {
        Some(self.get(value)?.header()? as u32)
    }

    pub(super) fn read(&self, value: usize, index: usize) -> Option<usize> {
        let obj = self.get(value)?;
        let word = index.checked_add(1)?;
        if word >= obj.header()? >> SIZE_SHIFT {
            return None;
        }
        let Object::Slots(words) = obj else {
            return None;
        };
        Some(words[word / 2].0[word % 2])
    }

    pub(super) fn write(
        &mut self,
        value: usize,
        index: usize,
        new: usize,
        young: bool,
    ) -> Option<()> {
        let old = self.old.contains_key(&value);
        let obj = self
            .old
            .get_mut(&value)
            .or_else(|| self.fresh.get_mut(&value))
            .or_else(|| self.survivors.get_mut(&value))?;
        let field = obj.field(index)?;
        if old && young {
            self.dirty.try_reserve(1).ok()?;
            self.dirty.insert((value, (index + 1) / WORDS_PER_CARD));
        }
        *field = new;
        Some(())
    }

    pub(super) fn sweep(&mut self, marked: &HashSet<usize>, hashes: &mut HashMap<usize, u32>) {
        self.old.retain(|key, _| {
            if marked.contains(key) {
                return true;
            }
            hashes.remove(key);
            false
        });
        self.dirty.retain(|(word, _)| marked.contains(word));
        self.promoted = 0;
    }
}

#[derive(Default)]
pub(super) struct Copies {
    forward: HashMap<usize, usize>,
    survivors: HashMap<usize, Object>,
}

impl Copies {
    pub fn copy(
        &mut self,
        space: &mut Objects,
        value: usize,
        hashes: &mut HashMap<usize, u32>,
        work: &mut Vec<super::Destination>,
    ) -> usize {
        let Some(source) = space.young(value) else {
            return value;
        };
        if let Some(&target) = self.forward.get(&value) {
            return target;
        }
        let copy = source.clone();
        let target = copy.tagged();
        if matches!(copy, Object::String(_)) {
            space.string_moves += 1;
        } else {
            work.push(super::Destination::Instance(target));
        }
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
        target
    }

    pub fn contains(&self, word: usize) -> bool {
        self.survivors.contains_key(&word)
    }

    pub fn finish(self, space: &mut Objects, hashes: &mut HashMap<usize, u32>) {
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

impl super::Evacuation {
    pub(super) fn scan_instance(
        &mut self,
        heap: &mut super::ConsSpace,
        value: usize,
        card: Option<usize>,
    ) {
        // Move the buffer handle out while forwarding descendants. Its
        // address is unchanged and forwarding is already published.
        let old = heap.objects.old.contains_key(&value);
        let mut obj = if old {
            heap.objects.old.remove(&value)
        } else {
            self.objects.survivors.remove(&value)
        }
        .unwrap();
        let size = obj.header().unwrap() >> SIZE_SHIFT;
        let start = card.map_or(1, |c| (c * WORDS_PER_CARD).max(1));
        let end = card.map_or(size, |c| size.min((c + 1) * WORDS_PER_CARD));
        for word in start..end {
            let slot = obj.field(word - 1).unwrap();
            *slot = self.copy(heap, *slot);
            if old && self.survived(heap, *slot) {
                heap.objects.dirty.insert((value, word / WORDS_PER_CARD));
            }
        }
        if old {
            heap.objects.old.insert(value, obj);
        } else {
            self.objects.survivors.insert(value, obj);
        }
    }
}
