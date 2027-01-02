// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Variable-sized objects share forwarding and promotion. A layout number
//! describes physical storage only. Lisp owns slot names and inheritance.
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use std::sync::atomic::{AtomicUsize, Ordering};
use crate::{
    abi::{
        ADJUSTABLE_VECTOR_LAYOUT, BIGNUM_LAYOUT, BIT_VECTOR_LAYOUT, BMP_STRING_LAYOUT,
        CALLABLE_LAYOUT, CALLABLE_TAG, COMPLEX_LAYOUT, DOUBLE_LAYOUT, DOUBLE_VECTOR_LAYOUT,
        FIRST_INSTANCE_LAYOUT, HEAP_TAG, I16_VECTOR_LAYOUT, PACKED_VECTOR_LAYOUT, INSTANCE_TAG, LATIN1_STRING_LAYOUT, LITERAL_STRING_SIZE,
        OCTET_VECTOR_LAYOUT, RATIO_LAYOUT, SIMPLE_VECTOR_LAYOUT, SIZE_SHIFT, STRING_LAYOUT,
        SYMBOL_LAYOUT, TAG_MASK, U16_VECTOR_LAYOUT,
    },
    data::{PackedString, Words},
    verify::header,
};
use std::collections::{HashMap, HashSet};
use std::hash::{BuildHasherDefault, Hasher};

// Only runtime-owned tagged addresses are inserted into these maps.
// Use the SplitMix64 finalizer to mix alignment and regular allocation
// strides into both the bucket index and the high hash bits.
#[derive(Default)]
pub(super) struct AddressHasher(u64);

impl Hasher for AddressHasher {
    fn write_usize(&mut self, value: usize) {
        let x = value as u64;
        let x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        let x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        self.0 = x ^ (x >> 31);
    }

    fn write(&mut self, bytes: &[u8]) {
        self.write_usize(usize::from_ne_bytes(
            bytes.try_into().expect("address word"),
        ));
    }

    fn finish(&self) -> u64 {
        self.0
    }
}

pub(super) type AddressMap<T> = HashMap<usize, T, BuildHasherDefault<AddressHasher>>;

/// Repeated constructors use a small direct-mapped cache. A layout has
/// exactly one validated size, including the raw suffix of mixed instances.
/// Each allocator owns its cache and consults its own map on collisions.
#[derive(Default)]
pub(super) struct LayoutSizes {
    known: HashMap<u32, u32>,
    recent: [(u32, u32); 16],
}

impl LayoutSizes {
    #[inline]
    fn lookup(&mut self, layout: u32) -> Option<u32> {
        let slot = &mut self.recent[layout as usize % self.recent.len()];
        if slot.0 != layout || slot.1 == 0 {
            *slot = (layout, *self.known.get(&layout)?);
        }
        Some(slot.1)
    }

    pub(super) fn insert(&mut self, layout: u32, count: u32) -> Option<u32> {
        self.recent[layout as usize % self.recent.len()] = (layout, count);
        self.known.insert(layout, count)
    }
}

/// Objects one thread allocated without the heap lock while other
/// threads ran. They are reachable only through that thread until the
/// next collection adopts them into the young index.
#[derive(Default)]
pub struct LocalObjects {
    /// Objects boxed when the buffer ran dry on a path that cannot take
    /// the heap lock to refill it. Adopted, like the buffer, at the next
    /// collection.
    objects: Vec<Object>,
    /// Bytes boxed privately. Buffer placements are not counted: eden
    /// running out, not each thread's share of it, triggers collection.
    bytes: usize,
    /// Eden could not grant this thread a new buffer.
    exhausted: bool,
    /// This thread's allocation buffer: the [next, end) addresses of a
    /// slice of eden granted under the heap lock, then bumped without it.
    tlab: (usize, usize),
    /// Blocks in the last buffer granted, zero before the first. Each
    /// refill doubles it, from FIRST_TLAB_BLOCKS up to TLAB_BLOCKS.
    granted: usize,
    /// Instance sizes this thread has seen validated under the heap lock.
    /// The shared table changes under that lock, so it is not read here.
    sizes: LayoutSizes,
}

impl Place for LocalObjects {
    fn place(&mut self, blocks: usize, tag: u32, fill: impl FnOnce(&mut [Block])) -> Option<usize> {
        let (next, end) = self.tlab;
        let bytes = blocks.checked_mul(size_of::<Block>())?;
        if end - next < bytes {
            return None;
        }
        // The granted range belongs to this thread alone until adoption.
        let words = unsafe {
            std::slice::from_raw_parts_mut(std::ptr::with_exposed_provenance_mut::<Block>(next), blocks)
        };
        fill(words);
        self.tlab.0 = next + bytes;
        Some(next + tag as usize)
    }
}

impl LocalObjects {
    pub fn vector(&mut self, values: impl ExactSizeIterator<Item = usize>) -> Option<usize> {
        place_vector(self, values)
    }

    pub fn filled_string(&mut self, len: usize, ch: char) -> Option<usize> {
        place_filled_string(self, len, ch)
    }

    /// An instance of a layout whose size this thread has already seen
    /// validated. Anything else takes the locked path.
    pub fn instance(&mut self, layout: u32, slots: &[usize], raw: u32) -> Option<usize> {
        let count = instance_count(layout, slots.len(), raw)?;
        (self.sizes.lookup(layout) == Some(count)).then_some(())?;
        place_instance(self, layout, count, slots)
    }

    /// Remember a layout's validated size. Under the heap lock.
    pub fn learn(&mut self, objects: &Objects, layout: u32) {
        if let Some(&count) = objects.sizes.known.get(&layout) {
            self.sizes.insert(layout, count);
        }
    }

    /// Whether the buffer may be too small for the largest eden object.
    pub fn needs_refill(&self) -> bool {
        self.tlab.1 - self.tlab.0 < EDEN_OBJECT_BLOCKS * size_of::<Block>()
    }

    /// Give up the rest of the buffer. Eden must stay walkable, so the
    /// gap becomes a filler object.
    fn retire(&mut self) {
        let (next, end) = std::mem::take(&mut self.tlab);
        fill_gap(next, end);
    }

    /// Box a double privately. Its reads are raw, so no index is needed
    /// until a collection. Returns the tagged value.
    pub fn double(&mut self, bits: u64) -> Option<usize> {
        if let Some(value) = place_double(self, bits) {
            return Some(value);
        }
        let object = Objects::boxed_double(bits)?;
        let value = object.tagged();
        self.bytes += object.bytes();
        self.objects.try_reserve(1).ok()?;
        self.objects.push(object);
        Some(value)
    }

    /// Allocate a closure in this thread's buffer, or box it privately.
    pub fn closure(&mut self, entry: usize, env: usize, version: usize, body: usize) -> Option<usize> {
        let data = closure_words(entry, env, version, body)?;
        if let Some(value) = place_closure(self, &data) {
            return Some(value);
        }
        let object = Object::Slots(data.to_vec().into_boxed_slice().into());
        let value = object.tagged();
        self.bytes += object.bytes();
        self.objects.try_reserve(1).ok()?;
        self.objects.push(object);
        Some(value)
    }

    /// Whether this thread should stop the world: eden is exhausted, or
    /// its private list is full. Each full list stops the world, so keep
    /// it larger than the shared budget, like a HotSpot TLAB refill.
    pub fn due(&self) -> bool {
        self.exhausted || self.bytes >= 4 * BUDGET
    }

    /// For EGCL_GC_TRACE: (boxed bytes, boxed objects, buffer bytes left).
    pub fn trigger(&self) -> (usize, usize, usize) {
        (self.bytes, self.objects.len(), self.tlab.1 - self.tlab.0)
    }

}
pub(super) type AddressSet = HashSet<usize, BuildHasherDefault<AddressHasher>>;

const BUDGET: usize = 64 * 1024;
// A program already reserves two of these budgets in eden. Use one
// before collecting, leaving the other for allocation between polls.
pub(super) const PROGRAM_NURSERY: usize = 4 << 20;
pub(super) const SMALL_NURSERY: usize = 8 << 20;
const MEDIUM_NURSERY: usize = 128 << 20;
const LARGE_NURSERY: usize = 384 << 20;

// The compiler and resident REPL allocate both conses and variable-sized
// objects. Filling either space collects both. Reserve two object budgets
// for eden and half a budget for each cons semispace. Use the larger
// pair only when all three reservations fit in a tenth of the heap limit.
// Zero also covers platforms with no known physical memory size.
pub(super) fn nursery_budget(limit: usize) -> usize {
    // EGCL_NURSERY ("8M", "128M", plain bytes) fixes the size. A saved
    // language executable asks for a smaller pair than the compiler.
    // A short program then reuses the same pages after each collection
    // instead of taking a fault on every fresh one.
    static CHOSEN: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    let chosen = *CHOSEN.get_or_init(|| {
        std::env::var_os("EGCL_NURSERY")
            .and_then(|v| v.into_string().ok())
            .and_then(|text| parse_size(&text))
            .map(|bytes| bytes.clamp(1 << 20, LARGE_NURSERY))
            .unwrap_or_else(|| DEFAULT_NURSERY.load(std::sync::atomic::Ordering::Relaxed))
    });
    if chosen != 0 {
        return chosen;
    }
    if limit / 10 >= 3 * LARGE_NURSERY {
        LARGE_NURSERY
    } else if limit / 10 >= 3 * MEDIUM_NURSERY {
        MEDIUM_NURSERY
    } else {
        SMALL_NURSERY
    }
}

static DEFAULT_NURSERY: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

// From 16 to 64 MiB the Scheme suite's allocating programs ran within
// about a fifth of each other. 8 MiB and 128 MiB were both slower.
const LANGUAGE_NURSERY: usize = 32 << 20;

/// Prefer the language nursery unless EGCL_NURSERY says otherwise. Call
/// before the first heap exists.
pub fn prefer_small_nursery() {
    DEFAULT_NURSERY.store(LANGUAGE_NURSERY, std::sync::atomic::Ordering::Relaxed);
}

fn parse_size(text: &str) -> Option<usize> {
    let text = text.trim();
    let (digits, scale) = match text.chars().last().map(|c| c.to_ascii_uppercase()) {
        Some('K') => (&text[..text.len() - 1], 1usize << 10),
        Some('M') => (&text[..text.len() - 1], 1 << 20),
        Some('G') => (&text[..text.len() - 1], 1 << 30),
        Some('T') => (&text[..text.len() - 1], 1 << 40),
        _ => (text, 1),
    };
    digits.trim().parse::<usize>().ok().map(|n| n.saturating_mul(scale))
}

const MIN_PROMOTION: usize = 32 << 20;
const MAX_PROMOTION: usize = 128 << 20;
pub(super) const WORDS_PER_CARD: usize = 512 / size_of::<usize>();

#[derive(Clone, Copy, Default)]
#[repr(C, align(16))]
pub(super) struct Block(pub(super) [usize; 2]);

#[derive(Clone)]
pub(super) enum Object {
    Double(super::storage::Storage<Block>),
    String(PackedString),
    PackedVector(super::storage::Storage<Block>),
    Slots(super::storage::Storage<Block>),
}

// Read-only access to both page-backed closures and independently owned
// objects. The collector and image writer must trace the same words.
pub(super) enum View<'a> {
    Double(&'a [Block]),
    String(&'a [Words]),
    PackedVector(&'a [Block]),
    Slots(&'a [Block]),
}

/// Words an object occupies, from its header alone. Literal strings flag
/// their size field, and mixed instances encode a raw suffix in it. A
/// zero header (a forwarded object) has no size.
pub(super) fn object_words(header: usize) -> Option<usize> {
    let layout = header as u32;
    let size = (header >> SIZE_SHIFT) as u32;
    let words = match layout {
        STRING_LAYOUT | BMP_STRING_LAYOUT | LATIN1_STRING_LAYOUT => (size & !LITERAL_STRING_SIZE) as usize,
        id if id >= FIRST_INSTANCE_LAYOUT => Object::instance_words(size)?.0,
        _ => size as usize,
    };
    (words != 0).then_some(words)
}

impl<'a> View<'a> {
    /// Read an object from its own header, with no index. This is how
    /// objects in a contiguous space will be read.
    ///
    /// # Safety
    /// `value` must be a tagged pointer to a live object with an intact
    /// header, valid for `'a` and not mutated through another reference.
    pub(super) unsafe fn raw(value: usize) -> Option<View<'a>> {
        let base = value & !(TAG_MASK as usize);
        let header = unsafe { std::ptr::with_exposed_provenance::<usize>(base).read() };
        let blocks = object_words(header)?.div_ceil(2);
        let blocks_at = || unsafe {
            std::slice::from_raw_parts(std::ptr::with_exposed_provenance::<Block>(base), blocks)
        };
        Some(match header as u32 {
            STRING_LAYOUT | BMP_STRING_LAYOUT | LATIN1_STRING_LAYOUT => View::String(unsafe {
                std::slice::from_raw_parts(std::ptr::with_exposed_provenance::<Words>(base), blocks)
            }),
            OCTET_VECTOR_LAYOUT | U16_VECTOR_LAYOUT | I16_VECTOR_LAYOUT | PACKED_VECTOR_LAYOUT | BIT_VECTOR_LAYOUT | DOUBLE_VECTOR_LAYOUT
            | BIGNUM_LAYOUT => View::PackedVector(blocks_at()),
            DOUBLE_LAYOUT => View::Double(blocks_at()),
            _ => View::Slots(blocks_at()),
        })
    }

    /// The same kind over the same words.
    fn same(&self, other: &View<'_>) -> bool {
        let span = |v: &View<'_>| match v {
            View::Double(w) => (0, w.as_ptr().addr(), w.len()),
            View::String(w) => (1, w.as_ptr().addr(), w.len()),
            View::PackedVector(w) => (2, w.as_ptr().addr(), w.len()),
            View::Slots(w) => (3, w.as_ptr().addr(), w.len()),
        };
        span(self) == span(other)
    }

    /// The header of a slot object, as Object::header reports it.
    fn header(&self) -> Option<usize> {
        match self {
            Self::Slots(words) => Some(words[0].0[0]),
            Self::Double(_) | Self::String(_) | Self::PackedVector(_) => None,
        }
    }

    pub(super) fn bounds(&self) -> std::ops::Range<usize> {
        match self {
            Self::Slots(words) => Object::slot_bounds(words[0].0[0]),
            _ => 0..0,
        }
    }

    // No header or alignment padding is ever part of the root set.
    pub(super) fn fields(&self) -> impl Iterator<Item = usize> + '_ {
        let words: &[Block] = match self {
            Self::Slots(words) => words,
            Self::Double(_) | Self::String(_) | Self::PackedVector(_) => &[],
        };
        words
            .iter()
            .flat_map(|block| block.0)
            .take(self.bounds().end)
            .skip(self.bounds().start)
    }
}

pub(super) enum Field {
    Element(usize),
    SymbolHome,
    SymbolValue,
    SymbolPlist,
}

impl Object {
    pub(super) fn view(&self) -> View<'_> {
        match self {
            Object::Double(words) => View::Double(words),
            Object::String(text) => View::String(&text.0),
            Object::PackedVector(words) => View::PackedVector(words),
            Object::Slots(words) => View::Slots(words),
        }
    }

    /// Only mixed instances encode a raw suffix. All other layouts
    /// retain the ordinary 32-bit word count.
    pub(super) fn instance_words(size: u32) -> Option<(usize, usize)> {
        use crate::abi::{MIXED_SIZE, MIXED_WORD_MASK, RAW_COUNT_SHIFT};
        if size & MIXED_SIZE == 0 {
            return (size != 0).then_some((size as usize, size as usize));
        }
        let total = (size & MIXED_WORD_MASK) as usize;
        let raw = ((size ^ MIXED_SIZE) >> RAW_COUNT_SHIFT) as usize;
        (raw > 0 && raw < total).then(|| (total, total - raw))
    }

    // Every allocation has at least one aligned block, including a
    // one-word instance. A zero header is impossible for a live object.
    fn first_block(&mut self) -> &mut [usize; 2] {
        match self {
            Self::Double(words) | Self::Slots(words) | Self::PackedVector(words) => &mut words[0].0,
            Self::String(text) => &mut text.0[0].0,
        }
    }

    pub(super) fn tagged(&self) -> usize {
        match self {
            Self::Double(block) => block.as_ptr().expose_provenance() + HEAP_TAG as usize,
            Self::String(s) => s.tagged(),
            Self::PackedVector(words) => words.as_ptr().expose_provenance() + HEAP_TAG as usize,
            Self::Slots(words) => {
                words.as_ptr().expose_provenance() + Self::slot_tag(words[0].0[0] as u32)
            }
        }
    }

    fn slot_tag(layout: u32) -> usize {
        (match layout {
            SIMPLE_VECTOR_LAYOUT | SYMBOL_LAYOUT | COMPLEX_LAYOUT | RATIO_LAYOUT => HEAP_TAG,
            CALLABLE_LAYOUT => CALLABLE_TAG,
            _ => INSTANCE_TAG,
        }) as usize
    }

    /// The object's storage as 16-byte blocks.
    fn words(&self) -> (*const Block, usize) {
        match self {
            Self::Double(w) | Self::PackedVector(w) | Self::Slots(w) => (w.as_ptr(), w.len()),
            Self::String(s) => (s.0.as_ptr().cast(), s.0.len()),
        }
    }

    pub(super) fn bytes(&self) -> usize {
        match self {
            Self::Double(_) => size_of::<Block>(),
            Self::String(s) => s.bytes(),
            Self::Slots(words) | Self::PackedVector(words) => size_of_val(&**words),
        }
    }

    pub(super) fn header(&self) -> Option<usize> {
        match self {
            Self::Slots(words) => Some(words[0].0[0]),
            Self::Double(_) | Self::String(_) | Self::PackedVector(_) => None,
        }
    }

    // Only the environment is movable in a closure. Its dispatch stub,
    // version and pinned body descriptor are outside the traced interval.
    pub(super) fn slot_bounds(header: usize) -> std::ops::Range<usize> {
        match header as u32 {
            CALLABLE_LAYOUT => 2..3,
            SIMPLE_VECTOR_LAYOUT | SYMBOL_LAYOUT => 2..header >> SIZE_SHIFT,
            id if id >= FIRST_INSTANCE_LAYOUT => {
                let size = (header >> SIZE_SHIFT) as u32;
                1..Self::instance_words(size).expect("validated instance size").1
            }
            _ => 1..header >> SIZE_SHIFT,
        }
    }

    fn slot_word(header: usize, index: usize) -> Option<usize> {
        let bounds = Self::slot_bounds(header);
        let word = bounds.start.checked_add(index)?;
        (word < bounds.end).then_some(word)
    }
}

/// Immutable owner information between world stops. Each boxed index
/// lives separately from the allocator and its mutable object descriptors.
/// The fresh index grows while workers run, so it cannot be published.
pub(super) struct SlotOwners {
    eden: std::ops::Range<usize>,
    survivors: *const OwnerIndex,
    old: *const OwnerIndex,
}

impl Objects {
    pub(super) fn slot_owners(&self) -> SlotOwners {
        let start = self.eden.base();
        SlotOwners {
            eden: start..start + size_of_val(&*self.eden.space),
            survivors: &*self.survivors.index,
            old: &*self.old.index,
        }
    }
}

impl SlotOwners {
    /// # Safety
    /// The arguments must be live Lisp values. Only a running mutator
    /// may use this snapshot, before the next stop and with SATB off.
    pub(super) unsafe fn exchange(
        &self,
        value: usize,
        index: usize,
        expected: Option<usize>,
        new: usize,
        nil: usize,
    ) -> Option<usize> {
        use crate::abi::{CHARACTER_TAG, MARKER_TAG, SINGLE_TAG};
        let tag = (value & TAG_MASK as usize) as u32;
        if !matches!(tag, INSTANCE_TAG | HEAP_TAG) {
            return None;
        }
        let base = value & !(TAG_MASK as usize);
        if !self.eden.contains(&base) && !unsafe { &*self.survivors }.contains_key(&value) {
            let pinned = new & 1 == 0 || new == nil
                || matches!((new & TAG_MASK as usize) as u32, CHARACTER_TAG | SINGLE_TAG | MARKER_TAG);
            if !pinned || !unsafe { &*self.old }.contains_key(&value) {
                return None;
            }
        }
        // Only the immutable header and the single atomic word are
        // accessed. Avoid even a temporary slice over concurrent slots.
        let ptr = std::ptr::with_exposed_provenance_mut::<usize>(base);
        let header = unsafe { ptr.read() };
        match (tag, header as u32) {
            (HEAP_TAG, SIMPLE_VECTOR_LAYOUT) | (INSTANCE_TAG, ADJUSTABLE_VECTOR_LAYOUT) => {}
            (INSTANCE_TAG, layout) if layout >= FIRST_INSTANCE_LAYOUT => {}
            _ => return None,
        }
        let word = Object::slot_word(header, index)?;
        let field = unsafe { AtomicUsize::from_ptr(ptr.add(word)) };
        Some(match expected {
            Some(expected) => compare_slot(field, expected, new),
            None => field.swap(new, Ordering::Relaxed),
        })
    }
}

fn compare_slot(field: &AtomicUsize, expected: usize, new: usize) -> usize {
    field.compare_exchange(expected, new, Ordering::SeqCst, Ordering::SeqCst)
        .unwrap_or_else(|observed| observed)
}

// Small pointer-free objects share a page on promotion. Each live
// allocation holds its own mapping reference. Stop at a page boundary
// so a single live word cannot pin several pages after a sparse sweep.
// The owner index uses fixed 4 KiB buckets even on larger kernel pages.
const LEAF_PAGE: usize = 4096;
const LEAF_SLOTS: usize = LEAF_PAGE / size_of::<Block>();
const VACANT: usize = usize::MAX;

#[derive(Default)]
struct LeafArena {
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    page: Option<std::sync::Arc<super::storage::Mapping>>,
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    cursor: usize,
}

impl LeafArena {
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    fn copy(&mut self, obj: &Object) -> Option<Object> {
        let bytes = match obj {
            Object::String(text) => size_of_val(&*text.0),
            Object::Double(bits) => size_of_val(&**bits),
            _ => return None,
        };
        // Reserve the page path for small objects with high index overhead.
        if bytes > 128 {
            return None;
        }
        #[cfg(target_arch = "aarch64")]
        let capacity = {
            // Map one physical page even on 16 and 64 KiB kernels.
            static PAGE: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
            *PAGE.get_or_init(|| {
                // SAFETY: sysconf takes a constant selector and no pointers.
                let size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
                usize::try_from(size).unwrap_or(LEAF_PAGE).max(LEAF_PAGE)
            })
        };
        #[cfg(target_arch = "x86_64")]
        let capacity = LEAF_PAGE;
        if self.page.is_none() || self.cursor + bytes > capacity {
            self.page = Some(super::storage::Mapping::region(capacity)?);
            self.cursor = 0;
        }
        let start = self.cursor;
        self.cursor += bytes;
        let page = self.page.as_ref()?;
        // SAFETY: Words and Block are aligned pairs of machine words.
        // Each range uses exactly the source size, the cursor never
        // retreats, and no other allocation can use this page.
        match obj {
            Object::String(text) => {
                let mut words = unsafe { page.range::<Words>(start, text.0.len()).ok()? };
                words.copy_from_slice(&text.0);
                Some(Object::String(PackedString(words)))
            }
            Object::Double(bits) => {
                let mut words = unsafe { page.range::<Block>(start, bits.len()).ok()? };
                words.copy_from_slice(bits);
                Some(Object::Double(words))
            }
            _ => unreachable!(),
        }
    }

    #[cfg(not(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64"))))]
    fn copy(&mut self, _: &Object) -> Option<Object> {
        None
    }
}

// Index only object starts. An interior word or a swept address in a
// partially occupied page must not resolve to a live descriptor.
struct LeafIndex {
    slots: [usize; LEAF_SLOTS],
    live: usize,
}

// Compact images store a tagged byte offset from the first variable-size
// object. Both formats reuse a row after sweep for an ordinal or vacancy.
pub(super) enum OwnerEntries {
    Addresses(super::storage::Storage<usize>),
    Offsets { base: usize, words: super::storage::Storage<u32> },
}

impl OwnerEntries {
    pub(super) fn get(&self, pos: usize) -> Option<usize> {
        match self {
            Self::Addresses(words) => words.get(pos).copied(),
            Self::Offsets { base, words } => {
                let word = *words.get(pos)?;
                Some(if word & 8 == 0 {
                    base + word as usize
                } else if word == u32::MAX {
                    VACANT
                } else {
                    word as usize
                })
            }
        }
    }

    fn update(&mut self, pos: usize, word: usize) {
        match self {
            Self::Addresses(words) => words[pos] = word,
            Self::Offsets { words, .. } => {
                // Every object occupied at least one block in a sub-4GiB
                // heap. Sweeping can only decrease its original ordinal.
                words[pos] = if word == VACANT { u32::MAX } else {
                    u32::try_from(word).expect("saved owner fits heap")
                };
            }
        }
    }
}

// One mask per 64 blocks. Sweeping leaves the start bits intact, so
// the rank of a surviving object never changes. Its owner ordinal can.
struct MappedOwners {
    base: usize,
    groups: super::storage::Storage<[u64; 2]>,
    entries: OwnerEntries,
    live: usize,
}

const _: () = assert!(HEAP_TAG < 8 && CALLABLE_TAG < 8 && INSTANCE_TAG < 8 && TAG_MASK == 15);

impl MappedOwners {
    fn position(&self, key: usize) -> Option<usize> {
        let pos = super::BlockRanks::lookup(&self.groups, key.wrapping_sub(self.base))?;
        let word = self.entries.get(pos)?;
        // Before sweep, each row stores its tagged address and its rank
        // is its owner ordinal. All live heap tags fit below bit three.
        // When the ordinal changes, keep the tag and let the rank bitmap
        // identify the block. VACANT is distinct from any real ordinal.
        let matches = if word & 8 == 0 {
            word == key
        } else {
            word != VACANT && word & 7 == key & 15
        };
        matches.then_some(pos)
    }

    fn owner(&self, pos: usize) -> usize {
        let word = self.entries.get(pos).unwrap();
        if word & 8 == 0 { pos } else { word >> 4 }
    }
}

#[derive(Default)]
pub(super) struct OwnerIndex {
    mapped: Option<Box<MappedOwners>>,
    single: AddressMap<usize>,
    pages: AddressMap<Box<LeafIndex>>,
    grouped: usize,
}

impl OwnerIndex {
    fn insert(&mut self, key: usize, owner: usize, object: &Object) -> Option<usize> {
        let region = match object {
            Object::String(s) => s.0.region_base(),
            Object::Double(d) => d.region_base(),
            _ => None,
        };
        self.insert_key(key, owner, region.is_some())
    }

    fn insert_key(&mut self, key: usize, owner: usize, grouped: bool) -> Option<usize> {
        if let Some(m) = &mut self.mapped
            && let Some(pos) = m.position(key)
        {
            let old = m.owner(pos);
            if old != owner {
                // The owner vector occupies at least 16 bytes per entry.
                m.entries.update(pos, (owner << 4) | 8 | (key & 7));
            }
            return Some(old);
        }
        if !grouped {
            return self.single.insert(key, owner);
        }
        debug_assert_eq!(key & TAG_MASK as usize, HEAP_TAG as usize);
        let page = self.pages.entry(key / LEAF_PAGE).or_insert_with(|| {
            Box::new(LeafIndex { slots: [VACANT; LEAF_SLOTS], live: 0 })
        });
        let slot = key % LEAF_PAGE / size_of::<Block>();
        let previous = std::mem::replace(&mut page.slots[slot], owner);
        if previous == VACANT {
            page.live += 1;
            self.grouped += 1;
            None
        } else {
            Some(previous)
        }
    }

    pub(super) fn get(&self, key: &usize) -> Option<usize> {
        if let Some(m) = &self.mapped
            && let Some(pos) = m.position(*key)
        {
            return Some(m.owner(pos));
        }
        self.single.get(key).copied().or_else(|| {
            if self.grouped == 0 || key & TAG_MASK as usize != HEAP_TAG as usize {
                return None;
            }
            let page = self.pages.get(&(key / LEAF_PAGE))?;
            let owner = &page.slots[key % LEAF_PAGE / size_of::<Block>()];
            (*owner != VACANT).then_some(*owner)
        })
    }

    pub(super) fn contains_key(&self, key: &usize) -> bool {
        self.get(key).is_some()
    }

    pub(super) fn remove(&mut self, key: &usize) {
        if let Some(m) = &mut self.mapped
            && let Some(pos) = m.position(*key)
        {
            m.entries.update(pos, VACANT);
            m.live -= 1;
            if m.live == 0 {
                self.mapped = None;
            }
            return;
        }
        if self.single.remove(key).is_some() || key & TAG_MASK as usize != HEAP_TAG as usize {
            return;
        }
        let number = key / LEAF_PAGE;
        if let Some(page) = self.pages.get_mut(&number) {
            let slot = &mut page.slots[key % LEAF_PAGE / size_of::<Block>()];
            if *slot != VACANT {
                *slot = VACANT;
                page.live -= 1;
                self.grouped -= 1;
                if page.live == 0 {
                    self.pages.remove(&number);
                }
            }
        }
    }

    fn clear(&mut self) {
        self.mapped = None;
        self.single.clear();
        self.pages.clear();
        self.grouped = 0;
    }

    fn len(&self) -> usize {
        self.single.len() + self.grouped + self.mapped.as_ref().map_or(0, |m| m.live)
    }

    #[cfg(test)]
    fn is_empty(&self) -> bool {
        self.len() == 0
    }

    // Called only for a fresh heap, with its objects in file order.
    pub(super) fn index_mapping(
        &mut self,
        entries: OwnerEntries,
        groups: super::storage::Storage<[u64; 2]>,
    ) {
        let Some(first) = entries.get(0) else { return };
        let base = first & !(TAG_MASK as usize);
        let live = match &entries {
            OwnerEntries::Addresses(words) => words.len(),
            OwnerEntries::Offsets { words, .. } => words.len(),
        };
        self.mapped = Some(Box::new(MappedOwners { base, groups, entries, live }));
    }

    // In a fresh heap these entries are still in file order. Sweeping
    // may later retire a key and change the owner of any survivor.
    pub(super) fn initial_key(&self, pos: usize) -> Option<usize> {
        self.mapped.as_ref()?.entries.get(pos)
    }
}

// All image objects have the same owner and disjoint, immutable extents.
// The header stores a 32-bit word count, so a u32 also holds the block count.
// Neither old-space sweeping nor a mutable header can change the extent.
pub(super) struct Span {
    key: usize,
    blocks: u32,
    kind: SpanKind,
}

#[derive(Clone, Copy, PartialEq)]
pub(super) enum SpanKind {
    Double,
    String,
    Packed,
    Slots,
}

impl Span {
    /// # Safety
    /// The aligned, nonempty range of n blocks at base must belong
    /// exclusively to this span. Its table must retain the mapping.
    pub(super) unsafe fn from_image(
        base: usize, n: usize, kind: SpanKind, layout: u32,
    ) -> Result<Self, String> {
        let tag = match kind {
            SpanKind::Slots => Object::slot_tag(layout),
            _ => HEAP_TAG as usize,
        };
        let blocks = u32::try_from(n).map_err(|_| "oversized image object")?;
        Ok(Self { key: base + tag, blocks, kind })
    }

    pub(super) fn tagged(&self) -> usize { self.key }

    fn bytes(&self) -> usize { self.blocks as usize * size_of::<Block>() }

    fn view(&self) -> View<'_> {
        let base = self.key & !15;
        let n = self.blocks as usize;
        // SAFETY: loader checked the entire exclusive span. The old table
        // retains the mapping. Shared views borrow the span itself.
        unsafe {
            let blocks = || std::slice::from_raw_parts(std::ptr::with_exposed_provenance(base), n);
            match self.kind {
                SpanKind::Double => View::Double(blocks()),
                SpanKind::String => View::String(std::slice::from_raw_parts(std::ptr::with_exposed_provenance(base), n)),
                SpanKind::Packed => View::PackedVector(blocks()),
                SpanKind::Slots => View::Slots(blocks()),
            }
        }
    }

    // Safety: the result must not outlive this exclusive borrow.
    unsafe fn descriptor(&mut self) -> Object {
        let base = self.key & !15;
        let n = self.blocks as usize;
        unsafe {
            use super::storage::Storage;
            match self.kind {
                SpanKind::Double => Object::Double(Storage::borrowed(base, n)),
                SpanKind::String => Object::String(PackedString(Storage::borrowed(base, n))),
                SpanKind::Packed => Object::PackedVector(Storage::borrowed(base, n)),
                SpanKind::Slots => Object::Slots(Storage::borrowed(base, n)),
            }
        }
    }

    fn blocks_mut(&mut self, kind: SpanKind) -> Option<&mut [Block]> {
        if self.kind != kind { return None; }
        // SAFETY: the span stores the checked extent, independent of the
        // header. The table owns all the disjoint spans exclusively.
        Some(unsafe {
            std::slice::from_raw_parts_mut(
                std::ptr::with_exposed_provenance_mut(self.key & !15), self.blocks as usize,
            )
        })
    }

    pub(super) fn slots_mut(&mut self) -> Option<&mut [Block]> {
        self.blocks_mut(SpanKind::Slots)
    }
}

// Keep fresh owners in allocation order for bulk release and old owners
// in promotion order for indexed card scans. Only descriptors
// move on Vec growth, never the tagged backing buffers. Forwarding still
// uses the original address, even after overwriting the source header.
#[derive(Default)]
pub(super) struct Owners {
    pub(super) index: Box<OwnerIndex>,
    pub(super) owners: Vec<Object>,
    // Only the old generation has a saved prefix. Index and card ordinals
    // cover saved first, then owners, which holds all later promotions.
    pub(super) saved: Vec<Span>,
    // Dropped after the borrowed spans, even on a failed restore.
    #[cfg(any(target_family = "wasm", target_os = "linux", target_os = "android", all(target_os = "macos", target_arch = "aarch64"), all(windows, target_arch = "x86_64")))]
    pub(super) image: Option<std::sync::Arc<super::storage::Mapping>>,
}

impl Owners {
    pub(super) fn len(&self) -> usize { self.saved.len() + self.owners.len() }

    pub(super) fn at(&self, i: usize) -> View<'_> {
        if let Some(span) = self.saved.get(i) {
            span.view()
        } else {
            self.owners[i - self.saved.len()].view()
        }
    }

    pub(super) fn key(&self, i: usize) -> usize {
        if let Some(span) = self.saved.get(i) {
            span.key
        } else {
            self.owners[i - self.saved.len()].tagged()
        }
    }

    pub(super) fn slots_mut(&mut self, i: usize) -> Option<&mut [Block]> {
        if i < self.saved.len() {
            self.saved[i].slots_mut()
        } else {
            let Object::Slots(words) = &mut self.owners[i - self.saved.len()] else { return None };
            Some(words)
        }
    }

    fn mapped(&self, key: usize) -> Option<usize> {
        if self.saved.is_empty() { return None; }
        self.index.get(&key).filter(|&i| i < self.saved.len())
    }

    fn reserve_one(&mut self) -> Option<()> {
        self.index.single.try_reserve(1).ok()?;
        self.owners.try_reserve(1).ok()
    }

    pub(super) fn insert(&mut self, value: usize, object: Object) {
        let previous = self.index.insert(value, self.len(), &object);
        debug_assert!(previous.is_none());
        self.owners.push(object);
    }

    fn get(&self, value: &usize) -> Option<&Object> {
        self.owners.get(self.index.get(value)?.checked_sub(self.saved.len())?)
    }

    pub(super) fn get_mut(&mut self, value: &usize) -> Option<&mut Object> {
        self.owners.get_mut(self.index.get(value)?.checked_sub(self.saved.len())?)
    }

    fn clear(&mut self) {
        self.index.clear();
        self.owners.clear();
        self.saved.clear();
    }
}

// Native marks wrap every GiB. Group the reverse index into sparse MiB
// ranges of the *masked* address space. Multiple real ranges may alias.
const REGION_CARDS: usize = 1024;
const CARD_WORDS: usize = (1 << crate::abi::SLOT_CARD_SHIFT) / size_of::<usize>();
const _: () = assert!(CARD_WORDS == 2 * WORDS_PER_CARD);

// One physical card intersects at most three object-relative cards.
// The size field limits each object to u32::MAX words, so its first
// logical card number and two bits of span length fit together in u32.
struct CardSpan {
    owner: u32,
    span: u32,
    next: u32,
}

struct CardRegion {
    heads: [u32; REGION_CARDS],
    entries: Vec<CardSpan>,
}

impl CardRegion {
    fn new() -> Self {
        Self {
            heads: [0; REGION_CARDS],
            entries: Vec::new(),
        }
    }
}

pub(crate) struct SlotCards {
    marks: Vec<u8>,
    regions: Vec<Option<Box<CardRegion>>>,
    // Keep indexing lossless even if an ordinal or link exceeds 32 bits.
    wide: Vec<(usize, usize, usize)>,
}

impl Default for SlotCards {
    fn default() -> Self {
        let count = crate::abi::SLOT_CARD_MASK as usize + 1;
        Self {
            marks: vec![0; count],
            regions: (0..count.div_ceil(REGION_CARDS)).map(|_| None).collect(),
            wide: Vec::new(),
        }
    }
}

impl SlotCards {
    // The backing buffer stays fixed for the entire heap lifetime. Workers
    // share it under the same single-mutator handoff as the object payload.
    pub(crate) fn base(&mut self) -> *mut u8 {
        self.marks.as_mut_ptr()
    }

    fn reset_index(&mut self) {
        // Preserve pending marks. Sweeping may have renumbered every owner.
        self.regions.fill_with(|| None);
        self.wide.clear();
    }

    // Owners register in ascending ordinal order. Each chain points back
    // to earlier entries. Preserve pending marks and the unchanged prefix,
    // including aliases of removed owners on the same physical card.
    fn truncate_index(&mut self, first: usize) {
        if first == 0 {
            self.reset_index();
            return;
        }
        self.wide.retain(|&(_, owner, _)| owner < first);
        for slot in &mut self.regions {
            let Some(region) = slot else { continue };
            if region.entries.last().is_none_or(|e| (e.owner as usize) < first) {
                continue;
            }
            let keep = region.entries.partition_point(|e| (e.owner as usize) < first);
            if keep == 0 {
                *slot = None;
                continue;
            }
            for head in &mut region.heads {
                while (*head as usize) > keep {
                    *head = region.entries[*head as usize - 1].next;
                }
            }
            region.entries.truncate(keep);
        }
    }

    fn add(&mut self, page: usize, ordinal: usize, first: usize, last: usize) {
        let region =
            self.regions[page / REGION_CARDS].get_or_insert_with(|| Box::new(CardRegion::new()));
        let head = &mut region.heads[page % REGION_CARDS];
        let (Ok(owner), Ok(link)) = (
            u32::try_from(ordinal),
            u32::try_from(region.entries.len() + 1),
        ) else {
            self.wide.extend((first..=last).map(|c| (page, ordinal, c)));
            return;
        };
        debug_assert!(last - first <= 2 && first <= (u32::MAX >> 2) as usize);
        region.entries.push(CardSpan {
            owner,
            span: ((first as u32) << 2) | (last - first) as u32,
            next: *head,
        });
        *head = link;
    }

    pub(super) fn register(&mut self, ordinal: usize, obj: &Object) {
        if let Some(header) = obj.header() {
            self.register_slots(ordinal, obj.tagged() & !(TAG_MASK as usize), header);
        }
    }

    pub(super) fn register_slots(&mut self, ordinal: usize, base: usize, header: usize) {
        use crate::abi::{SLOT_CARD_MASK, SLOT_CARD_SHIFT};
        let layout = header as u32;
        if layout != SIMPLE_VECTOR_LAYOUT
            && layout != ADJUSTABLE_VECTOR_LAYOUT
            && layout < FIRST_INSTANCE_LAYOUT
        {
            return;
        }
        let mut range = Object::slot_bounds(header);
        while range.start < range.end {
            let addr = base + range.start * size_of::<usize>();
            let page = (addr >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
            let remaining = CARD_WORDS - (addr / size_of::<usize>()) % CARD_WORDS;
            let end = range.end.min(range.start + remaining);
            self.add(
                page,
                ordinal,
                range.start / WORDS_PER_CARD,
                (end - 1) / WORDS_PER_CARD,
            );
            range.start = end;
        }
    }

    pub(super) fn drain(&mut self, dirty: &mut Vec<(usize, usize)>) {
        // Test eight bytes at once. A logical card can overlap two physical
        // cards or already be remembered by a Rust store or an earlier GC.
        for &(page, owner, card) in &self.wide {
            if self.marks[page] != 0 {
                dirty.push((owner, card));
            }
        }
        for (i, chunk) in self.marks.as_chunks_mut::<8>().0.iter_mut().enumerate() {
            let mut bits = u64::from_le_bytes(*chunk);
            if bits == 0 {
                continue;
            }
            *chunk = [0; 8];
            while bits != 0 {
                let byte = bits.trailing_zeros() as usize / 8;
                let page = i * 8 + byte;
                if let Some(region) = &self.regions[page / REGION_CARDS] {
                    let mut link = region.heads[page % REGION_CARDS];
                    while link != 0 {
                        let entry = &region.entries[link as usize - 1];
                        let first = (entry.span >> 2) as usize;
                        let last = first + (entry.span & 3) as usize;
                        dirty.extend((first..=last).map(|card| (entry.owner as usize, card)));
                        link = entry.next;
                    }
                }
                bits &= bits - 1;
            }
        }
    }
}

/// The young object space: one zeroed allocation, filled by bumping a
/// cursor, as HotSpot's eden is. Objects here have no owner and no index
/// entry; their headers describe them. A minor collection copies the
/// survivors out and resets the cursor, so garbage costs nothing to
/// free. Large objects, and anything allocated once eden is full, take
/// the boxed path instead.
#[derive(Default)]
pub(super) struct Eden {
    space: Box<[Block]>,
    next: usize,
}

/// Larger objects are boxed: copying them on every minor collection
/// would cost more than their allocation saves.
const EDEN_OBJECT_BLOCKS: usize = 8 * 1024 / size_of::<Block>();

/// A thread's allocation buffer, like a HotSpot TLAB: 64 KiB.
const TLAB_BLOCKS: usize = 64 * 1024 / size_of::<Block>();
/// A thread's first buffer. A parked fiber keeps its buffer until the
/// next collection, so thousands of fibers that allocate a few objects
/// each would strand most of eden at the full size. It must still hold
/// the largest eden object with room to spare, or every one refills.
const FIRST_TLAB_BLOCKS: usize = 2 * EDEN_OBJECT_BLOCKS;

/// Turn the unused [start, end) tail of a buffer into a filler object,
/// a packed vector the collector never traces.
fn fill_gap(start: usize, end: usize) {
    if end > start {
        let words = (end - start) / size_of::<usize>();
        let filler = [(words << SIZE_SHIFT) | OCTET_VECTOR_LAYOUT as usize, 0];
        unsafe { std::ptr::with_exposed_provenance_mut::<[usize; 2]>(start).write(filler) };
    }
}

/// Allocation of a whole object of `blocks` 16-byte blocks: the shared
/// young space under the heap lock, or a thread's own buffer without it.
pub(super) trait Place {
    /// `fill` must write every word, padding included, since eden reuses
    /// memory. None if there is no room; the caller then boxes or locks.
    fn place(&mut self, blocks: usize, tag: u32, fill: impl FnOnce(&mut [Block])) -> Option<usize>;
}

fn place_closure(p: &mut impl Place, data: &Closure) -> Option<usize> {
    p.place(data.len(), CALLABLE_TAG, |w| w.copy_from_slice(data))
}

fn place_double(p: &mut impl Place, bits: u64) -> Option<usize> {
    let header = header(DOUBLE_LAYOUT, 2).ok()? as usize;
    p.place(1, HEAP_TAG, |w| w[0] = Block([header, bits as usize]))
}

/// Fresh mutable CHARACTER storage. The writer must fill the last block's
/// unused lanes too, since the nursery can contain an earlier object.
#[inline(always)]
fn place_string(p: &mut impl Place, len: usize, fill: impl FnOnce(&mut [Block])) -> Option<usize> {
    let logical = u32::try_from(2 + len.div_ceil(2)).ok()?;
    if logical & LITERAL_STRING_SIZE != 0 {
        return None;
    }
    let header = header(STRING_LAYOUT, logical).ok()? as usize;
    p.place((logical as usize).div_ceil(2), HEAP_TAG, |w| {
        w[0] = Block([header, len << 1]);
        fill(&mut w[1..]);
    })
}

#[inline(always)]
fn place_filled_string(p: &mut impl Place, len: usize, ch: char) -> Option<usize> {
    let pair = ch as usize | ((ch as usize) << 32);
    place_string(p, len, |payload| payload.fill(Block([pair; 2])))
}

fn place_digits(p: &mut impl Place, digits: &[u8]) -> Option<usize> {
    debug_assert!(digits.is_ascii());
    place_string(p, digits.len(), |payload| {
        for (block, chunk) in payload.iter_mut().zip(digits.chunks(4)) {
            let mut words = [0; 2];
            for (i, &digit) in chunk.iter().enumerate() {
                words[i / 2] |= (digit as usize) << crate::data::lane_shift::<32>(i);
            }
            *block = Block(words);
        }
    })
}

/// Consumes `values` only when the vector is placed.
fn place_vector(p: &mut impl Place, values: impl ExactSizeIterator<Item = usize>) -> Option<usize> {
    let len = values.len();
    let count = u32::try_from(len).ok()?.checked_add(2)?;
    let head = header(SIMPLE_VECTOR_LAYOUT, count).ok()? as usize;
    let mut values = values;
    p.place((count as usize).div_ceil(2), HEAP_TAG, |w| {
        w[0] = Block([head, len << 1]);
        for block in &mut w[1..] {
            *block = Block([values.next().unwrap_or(0), values.next().unwrap_or(0)]);
        }
    })
}

/// A pointer-free leaf copied whole: a bignum or a string.
fn place_leaf(p: &mut impl Place, words: &[[usize; 2]]) -> Option<usize> {
    p.place(words.len(), HEAP_TAG, |w| {
        for (block, &pair) in w.iter_mut().zip(words) {
            *block = Block(pair);
        }
    })
}

/// A bignum's words: a tagged signed limb count, then the magnitude.
fn bignum_words(n: &crate::bignum::Int) -> Option<Vec<[usize; 2]>> {
    let len = n.mag.len();
    let count = u32::try_from(len).ok()?.checked_add(2)?;
    let signed = isize::try_from(len).ok()?;
    let mut words = Vec::new();
    words.try_reserve_exact(len.div_ceil(2) + 1).ok()?;
    words.push([
        header(crate::abi::BIGNUM_LAYOUT, count).ok()? as usize,
        ((if n.neg { -signed } else { signed }) << 1) as usize,
    ]);
    for pair in n.mag.chunks(2) {
        words.push([pair[0] as usize, pair.get(1).copied().unwrap_or(0) as usize]);
    }
    Some(words)
}

/// Where the integer kernels put their results: the shared tables under
/// the heap lock, or a thread's own buffer without it.
pub(crate) trait Results {
    /// A bignum; the caller has ruled out the fixnum range.
    fn bignum(&mut self, n: &crate::bignum::Int) -> Option<usize>;
    /// Signed ASCII digits generated by the integer printer.
    fn digits(&mut self, digits: &[u8]) -> Option<usize>;
    fn pair(&mut self, a: usize, b: usize) -> Option<usize>;
}

impl Results for Objects {
    fn bignum(&mut self, n: &crate::bignum::Int) -> Option<usize> {
        Objects::bignum(self, n)
    }
    fn digits(&mut self, digits: &[u8]) -> Option<usize> {
        if self.refuse_over_limit() {
            return None;
        }
        place_digits(self, digits).or_else(|| self.string(std::str::from_utf8(digits).ok()?))
    }
    fn pair(&mut self, a: usize, b: usize) -> Option<usize> {
        self.vector([a, b].into_iter())
    }
}

/// None when the buffer is full: the caller then takes the locked path.
impl Results for LocalObjects {
    fn bignum(&mut self, n: &crate::bignum::Int) -> Option<usize> {
        place_leaf(self, &bignum_words(n)?)
    }
    fn digits(&mut self, digits: &[u8]) -> Option<usize> {
        place_digits(self, digits)
    }
    fn pair(&mut self, a: usize, b: usize) -> Option<usize> {
        self.vector([a, b].into_iter())
    }
}

#[inline(always)]
fn place_instance(p: &mut impl Place, layout: u32, count: u32, slots: &[usize]) -> Option<usize> {
    let head = header(layout, count).ok()? as usize;
    let words = Object::instance_words(count)?.0;
    p.place(words.div_ceil(2), INSTANCE_TAG, |w| {
        // Write whole blocks, including padding when eden reuses storage.
        let mut slots = slots.iter();
        w[0] = Block([head, slots.next().copied().unwrap_or(0)]);
        let (pairs, tail) = slots.as_slice().as_chunks::<2>();
        for (block, &pair) in w[1..].iter_mut().zip(pairs) {
            *block = Block(pair);
        }
        if let &[last] = tail {
            w[1 + pairs.len()] = Block([last, 0]);
        }
    })
}

/// The header size field of an instance with these tagged slots and raw
/// suffix, if the layout may have one at all.
fn instance_count(layout: u32, slots: usize, raw: u32) -> Option<u32> {
    use crate::abi::{MIXED_SIZE, MIXED_WORD_MASK, RAW_COUNT_SHIFT};
    let words = u32::try_from(slots).ok()?.checked_add(1)?;
    let count = if raw == 0 {
        (words < MIXED_SIZE).then_some(words)?
    } else {
        if layout < FIRST_INSTANCE_LAYOUT || raw >= words || words > MIXED_WORD_MASK
            || raw >= MIXED_SIZE >> RAW_COUNT_SHIFT
        {
            return None;
        }
        MIXED_SIZE | (raw << RAW_COUNT_SHIFT) | words
    };
    (layout >= FIRST_INSTANCE_LAYOUT || (layout == ADJUSTABLE_VECTOR_LAYOUT && count == 6)).then_some(count)
}

/// An eden object's words as a borrowed Object, from its untagged base.
fn eden_object(base: usize) -> Option<Object> {
    let header = unsafe { std::ptr::with_exposed_provenance::<usize>(base).read() };
    let blocks = object_words(header)?.div_ceil(2);
    use super::storage::Storage;
    Some(unsafe {
        match header as u32 {
            STRING_LAYOUT | BMP_STRING_LAYOUT | LATIN1_STRING_LAYOUT => {
                Object::String(PackedString(Storage::borrowed(base, blocks)))
            }
            OCTET_VECTOR_LAYOUT | U16_VECTOR_LAYOUT | I16_VECTOR_LAYOUT | PACKED_VECTOR_LAYOUT | BIT_VECTOR_LAYOUT | DOUBLE_VECTOR_LAYOUT
            | BIGNUM_LAYOUT => Object::PackedVector(Storage::borrowed(base, blocks)),
            DOUBLE_LAYOUT => Object::Double(Storage::borrowed(base, blocks)),
            _ => Object::Slots(Storage::borrowed(base, blocks)),
        }
    })
}

impl Eden {
    fn base(&self) -> usize {
        self.space.as_ptr().addr()
    }

    /// Whether a tagged value points into eden. Every such pointer is an
    /// object start. This reads only the space's bounds, which are set
    /// before threads start and fixed after, so it needs no lock.
    pub(super) fn contains(&self, value: usize) -> bool {
        let address = value & !(TAG_MASK as usize);
        address.wrapping_sub(self.base()) < size_of_val(&*self.space)
    }

    #[inline(always)]
    fn ensure(&mut self, capacity: usize) {
        if self.space.is_empty() {
            // SAFETY: Block contains two usize words. Zero is valid for
            // both. Leave untouched pages to the demand-zero allocator.
            self.space = unsafe { Box::<[Block]>::new_zeroed_slice(capacity).assume_init() };
        }
    }

    /// Reserve a thread's allocation buffer: up to WANTED blocks, at least
    /// enough for the largest eden object. Returns [start, end) addresses.
    fn grant(&mut self, capacity: usize, wanted: usize) -> Option<(usize, usize)> {
        self.ensure(capacity);
        let available = self.space.len() - self.next;
        if available < EDEN_OBJECT_BLOCKS {
            return None;
        }
        let blocks = available.min(wanted);
        let start = self.base() + self.next * size_of::<Block>();
        self.next += blocks;
        Some((start, start + blocks * size_of::<Block>()))
    }

    /// Room for `blocks` blocks, or None to fall back to a box. The
    /// space is allocated on first use.
    #[inline(always)]
    fn alloc(&mut self, blocks: usize, capacity: usize) -> Option<&mut [Block]> {
        if blocks > EDEN_OBJECT_BLOCKS {
            return None;
        }
        let start = self.next;
        let end = start.checked_add(blocks)?;
        if end > self.space.len() {
            // Only the first allocation can grow eden. An exhausted
            // nursery keeps its stable address until collection.
            self.ensure(capacity);
            if end > self.space.len() {
                return None;
            }
        }
        self.next = end;
        Some(&mut self.space[start..end])
    }

    /// The first block of an eden object: its header and first word, or
    /// a zero and the forwarding address once it is copied.
    fn first_block(&mut self, value: usize) -> Option<&mut [usize; 2]> {
        if !self.contains(value) {
            return None;
        }
        let index = ((value & !(TAG_MASK as usize)) - self.base()) / size_of::<Block>();
        Some(&mut self.space[index].0)
    }

    /// A live, unforwarded eden object as an Object over borrowed words.
    /// The words stay in eden until the next minor collection, and the
    /// caller holds the heap exclusively while it uses them.
    fn object(&self, value: usize) -> Option<Object> {
        self.contains(value).then(|| eden_object(value & !(TAG_MASK as usize))).flatten()
    }

    /// Copy a boxed object's words in. Returns its tagged eden address.
    fn take(&mut self, object: &Object, capacity: usize) -> Option<usize> {
        let (source, blocks) = object.words();
        let tag = object.tagged() & TAG_MASK as usize;
        let target = self.alloc(blocks, capacity)?;
        // Block and Words are both two initialized usize words.
        unsafe { std::ptr::copy_nonoverlapping(source, target.as_mut_ptr(), blocks) };
        Some(target.as_ptr().expose_provenance() + tag)
    }

    /// Bytes of string objects in eden. A forwarded object is sized by
    /// its copy, which keeps the original header.
    fn string_bytes(&self) -> usize {
        let mut bytes = 0;
        let mut i = 0;
        while i < self.next {
            let [mut header, target] = self.space[i].0;
            if header == usize::MAX || (header == 0 && target == 0) {
                // Poison or zeroes: a buffer still being filled.
                break;
            }
            if header == 0 {
                header = unsafe {
                    std::ptr::with_exposed_provenance::<usize>(target & !(TAG_MASK as usize)).read()
                };
            }
            let Some(words) = object_words(header) else { break };
            if matches!(header as u32, STRING_LAYOUT | BMP_STRING_LAYOUT | LATIN1_STRING_LAYOUT) {
                bytes += words.div_ceil(2) * size_of::<Block>();
            }
            i += words.div_ceil(2);
        }
        bytes
    }

    fn reset(&mut self) {
        #[cfg(debug_assertions)]
        self.space[..self.next].fill(Block([usize::MAX; 2]));
        self.next = 0;
    }
}

#[derive(Default)]
pub(crate) struct Objects {
    pub(super) eden: Eden,
    // Only reference-free payloads can skip the survivor index. Grove
    // enumerates that index for outgoing edges and pointer repair.
    leaves: Eden,
    spare_leaves: Eden,
    fresh: Owners,
    // Boxed, pointer-free vectors awaiting registration in old space.
    // Parallel mutators read the old index without the heap lock, so
    // only the stopped collector may grow it.
    pinned: AddressMap<Object>,
    pub(super) survivors: Owners,
    pub(super) old: Owners,
    pub(super) sizes: LayoutSizes,
    pub(super) dirty: HashSet<(usize, usize)>,
    pub(crate) slot_cards: SlotCards,
    pub(super) marking: bool,
    pub(super) satb: super::grove::Deletions,
    prefer_old_writes: bool,
    compiler_promotion_budget: Option<usize>,
    nursery_budget: usize,
    pub(super) allocated: usize,
    eden_double_bytes: usize,
    // [next, end): eden blocks already formatted as doubles, which
    // compiled code fills in without a call (EXEC-DOUBLE-CHUNK). Empty
    // after every collection.
    pub(crate) double_chunk: [usize; 2],
    pub(super) promoted: usize,
    pub string_moves: usize,
    // Bytes live after the last major collection (conses and objects).
    pub(super) live_after_major: usize,
    pub(super) majors: usize,
    // That collection left more than the heap limit live: refuse the next
    // allocation once, so it signals STORAGE-CONDITION (#471).
    over_limit: bool,
    // The refusal happened; allocate until the next major collection so
    // the handler can run.
    limit_grace: bool,
}

/// The heap limit in bytes, from EGCL_HEAP_MAX ("512M", "4G", plain
/// bytes), else three quarters of physical memory, as HotSpot bounds its
/// heap with -Xmx. Zero means unlimited.
pub(crate) fn heap_limit() -> usize {
    static LIMIT: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    *LIMIT.get_or_init(|| {
        if let Some(text) = std::env::var_os("EGCL_HEAP_MAX").and_then(|v| v.into_string().ok()) {
            if let Some(bytes) = parse_size(&text) {
                return bytes;
            }
        }
        physical_memory() / 4 * 3
    })
}

/// Physical memory in bytes, or 0 (no default limit) where unknown.
#[cfg(target_os = "linux")]
fn physical_memory() -> usize {
    unsafe extern "C" {
        fn sysconf(name: i32) -> isize;
    }
    // _SC_PHYS_PAGES and _SC_PAGESIZE on Linux.
    let (pages, size) = unsafe { (sysconf(85), sysconf(30)) };
    if pages > 0 && size > 0 {
        (pages as usize).saturating_mul(size as usize)
    } else {
        0
    }
}

#[cfg(not(target_os = "linux"))]
fn physical_memory() -> usize {
    0
}

// The closure ABI fixes the size, including the padding word.
type Closure = [Block; 3];

fn closure_words(entry: usize, env: usize, version: usize, body: usize) -> Option<Closure> {
    Some([
        Block([header(CALLABLE_LAYOUT, 5).ok()? as usize, entry]),
        Block([env, version]),
        Block([body, 0]),
    ])
}

/// A closure no index knows: boxed by a thread that has not been adopted,
/// or borrowed on a stack. Its words describe themselves; compiled
/// function descriptors carry a different header.
fn raw_closure<'a>(value: usize) -> Option<&'a Closure> {
    if value & TAG_MASK as usize != CALLABLE_TAG as usize {
        return None;
    }
    let base = value - CALLABLE_TAG as usize;
    let header = unsafe { std::ptr::with_exposed_provenance::<usize>(base).read() };
    (header == self::header(CALLABLE_LAYOUT, 5).ok()? as usize)
        .then(|| unsafe { &*std::ptr::with_exposed_provenance::<Closure>(base) })
}
enum Source<'a> {
    Object(&'a mut Object),
    Eden(&'a mut [usize; 2]),
}

impl Source<'_> {
    fn first_block(&mut self) -> &mut [usize; 2] {
        match self {
            Self::Object(object) => object.first_block(),
            Self::Eden(block) => block,
        }
    }

    fn copy(&self, arena: Option<&mut super::grove::Arena>) -> Object {
        if let Self::Eden(block) = self {
            // An owned copy of the words: eden is reset after this cycle.
            let base = std::ptr::from_ref(*block).expose_provenance();
            return eden_object(base)
                .expect("unforwarded eden object")
                .clone();
        }
        if let (Some(arena), Self::Object(obj)) = (arena, self)
            && let Some(copy) = arena.copy(obj)
        {
            return copy;
        }
        match self {
            Self::Object(object) => (**object).clone(),
            Self::Eden(_) => unreachable!(),
        }
    }
}

impl Place for Objects {
    #[inline(always)]
    fn place(&mut self, blocks: usize, tag: u32, fill: impl FnOnce(&mut [Block])) -> Option<usize> {
        // A failed reservation must leave the cursor unchanged for fallback.
        let bytes = blocks.checked_mul(size_of::<Block>())?;
        let allocated = self.allocated.checked_add(bytes)?;
        let capacity = self.eden_capacity();
        let words = self.eden.alloc(blocks, capacity)?;
        fill(words);
        let value = words.as_ptr().expose_provenance() + tag as usize;
        self.allocated = allocated;
        Some(value)
    }
}

impl Objects {
    /// An allocation the heap limit refuses: the first one after a major
    /// collection that left too much live. Later ones proceed until the
    /// next major collection, so a handler can run.
    fn refuse_over_limit(&mut self) -> bool {
        if self.over_limit && !self.limit_grace {
            self.limit_grace = true;
            return true;
        }
        false
    }

    fn eden_capacity(&self) -> usize {
        // Over the heap limit, eden takes nothing: allocation falls back
        // to INSERT, which refuses once.
        if self.over_limit && !self.limit_grace {
            return 0;
        }
        // With threads running, eden failing to grant a buffer triggers
        // the collection (LocalObjects::due), as eden filling does for one
        // thread, so collection frequency follows bytes, not thread count.
        2 * if self.compiler_heap() { self.nursery_budget } else { PROGRAM_NURSERY } / size_of::<Block>()
    }

    /// Build an object of `blocks` blocks directly in eden: a cursor bump
    /// and the writes. `fill` must write every word, padding included,
    /// since eden reuses memory. None if eden cannot take it; the caller
    /// then boxes the object.
    /// Allocate eden now, before any other thread runs, so its bounds
    /// never change while threads read them without the lock.
    pub(crate) fn prepare_threads(&mut self) {
        let capacity = self.eden_capacity();
        self.eden.ensure(capacity);
    }

    /// Give a thread a fresh allocation buffer if its own runs low.
    /// Under the heap lock.
    pub(crate) fn refill(&mut self, local: &mut LocalObjects) {
        if !local.needs_refill() {
            return;
        }
        local.retire();
        let capacity = self.eden_capacity();
        let wanted = (local.granted * 2).clamp(FIRST_TLAB_BLOCKS, TLAB_BLOCKS);
        match self.eden.grant(capacity, wanted) {
            Some(range) => {
                local.tlab = range;
                local.granted = wanted;
            }
            None => local.exhausted = true,
        }
    }

    fn insert(&mut self, object: Object) -> Option<usize> {
        if self.refuse_over_limit() {
            return None;
        }
        let capacity = self.eden_capacity();
        if let Some(value) = self.eden.take(&object, capacity) {
            self.allocated = self.allocated.checked_add(object.bytes())?;
            return Some(value);
        }
        let value = object.tagged();
        self.fresh.reserve_one()?;
        self.allocated = self.allocated.checked_add(object.bytes())?;
        self.fresh.insert(value, object);
        Some(value)
    }

    #[inline(always)]
    pub(crate) fn double(&mut self, bits: u64) -> Option<usize> {
        // A double fills exactly one block. Only compute the capacity
        // and try to grow eden on the first allocation or exhaustion.
        let value = if let Some(block) = self.eden.space.get_mut(self.eden.next) {
            let allocated = self.allocated.checked_add(size_of::<Block>())?;
            *block = Block([header(DOUBLE_LAYOUT, 2).ok()? as usize, bits as usize]);
            self.eden.next += 1;
            self.allocated = allocated;
            Some(std::ptr::from_ref(block).expose_provenance() + HEAP_TAG as usize)
        } else {
            self.reserve_double(bits)
        };
        if let Some(value) = value {
            if !self.compiler_heap() {
                self.eden_double_bytes += size_of::<Block>();
            }
            Some(value)
        } else {
            self.double_outside_eden(bits)
        }
    }

    /// Give compiled code another run of eden to box doubles in. Each
    /// block is a complete double already, so eden stays well formed
    /// whether or not it is used. Does nothing unless the last run is
    /// used up and eden has room without growing.
    #[inline]
    pub(crate) fn refill_double_chunk(&mut self) {
        const BLOCKS: usize = 256;
        if self.double_chunk[0] < self.double_chunk[1] {
            return;
        }
        self.reserve_double_chunk(BLOCKS);
    }

    #[cold]
    fn reserve_double_chunk(&mut self, blocks: usize) {
        let (start, bytes) = (self.eden.next, blocks * size_of::<Block>());
        let Some(run) = start.checked_add(blocks).and_then(|end| self.eden.space.get_mut(start..end)) else {
            return;
        };
        let (Some(allocated), Ok(header)) = (self.allocated.checked_add(bytes), header(DOUBLE_LAYOUT, 2)) else {
            return;
        };
        run.fill(Block([header as usize, 0]));
        let base = run.as_ptr().expose_provenance();
        self.eden.next = start + blocks;
        self.allocated = allocated;
        if !self.compiler_heap() {
            self.eden_double_bytes += bytes;
        }
        self.double_chunk = [base, base + bytes];
    }

    #[cold]
    fn reserve_double(&mut self, bits: u64) -> Option<usize> {
        place_double(self, bits)
    }

    #[cold]
    fn double_outside_eden(&mut self, bits: u64) -> Option<usize> {
        self.insert(Self::boxed_double(bits)?)
    }

    fn boxed_double(bits: u64) -> Option<Object> {
        let header = header(crate::abi::DOUBLE_LAYOUT, 2).ok()?;
        Some(Object::Double(
            vec![Block([header as usize, bits as usize])]
                .into_boxed_slice()
                .into(),
        ))
    }

    /// Register objects a thread allocated privately while others ran.
    /// Called with every thread stopped, before a collection, or by the
    /// owner under the heap lock as it leaves.
    pub(crate) fn adopt(&mut self, local: &mut LocalObjects) {
        // Buffers do not outlive a collection: eden is reset after it.
        local.retire();
        for object in local.objects.drain(..) {
            let value = object.tagged();
            let bytes = object.bytes();
            if self.fresh.reserve_one().is_none() {
                // Keep the object reachable even if the index cannot grow.
                std::mem::forget(object);
                continue;
            }
            self.allocated = self.allocated.saturating_add(bytes);
            self.fresh.insert(value, object);
        }
        local.bytes = 0;
        local.exhausted = false;
    }

    fn in_young_space(&self, value: usize) -> bool {
        self.eden.contains(value) || self.leaves.contains(value)
    }

    /// Whether a tagged object is outside every index: allocated in a
    /// thread's private list and not yet adopted. The barrier must treat
    /// it as young.
    pub(super) fn unregistered(&self, value: usize) -> bool {
        Self::object_tag(value)
            && !self.in_young_space(value)
            && !self.fresh.index.contains_key(&value)
            && !self.survivors.index.contains_key(&value)
            && !self.old.index.contains_key(&value)
    }

    pub(crate) fn complex(&mut self, real: usize, imag: usize) -> Option<usize> {
        let h = header(COMPLEX_LAYOUT, 3).ok()? as usize;
        self.insert(Object::Slots(
            vec![Block([h, real]), Block([imag, 0])]
                .into_boxed_slice()
                .into(),
        ))
    }

    /// Both components are canonical integers and the pair is reduced.
    pub(crate) fn ratio(&mut self, num: usize, den: usize) -> Option<usize> {
        let h = header(RATIO_LAYOUT, 3).ok()? as usize;
        if let Some(value) = self.place(2, HEAP_TAG, |words| {
            words[0] = Block([h, num]);
            words[1] = Block([den, 0]);
        }) {
            return Some(value);
        }
        self.insert(Object::Slots(
            vec![Block([h, num]), Block([den, 0])]
                .into_boxed_slice()
                .into(),
        ))
    }

    /// A pointer-free leaf: a tagged signed limb count, then the
    /// magnitude. The caller has already ruled out the fixnum range.
    pub(crate) fn bignum(&mut self, n: &crate::bignum::Int) -> Option<usize> {
        let words: Vec<Block> = bignum_words(n)?.into_iter().map(Block).collect();
        self.insert(Object::PackedVector(words.into_boxed_slice().into()))
    }

    pub(crate) fn symbol_name(&mut self, name: &str) -> Option<usize> {
        self.insert(Object::String(PackedString::symbol_name(name)?))
    }

    pub fn string(&mut self, text: &str) -> Option<usize> {
        self.insert(Object::String(PackedString::new(text)?))
    }

    // Keep the native allocation helpers small. An established compiler
    // nursery has a byte budget and can reuse its existing space. Leave
    // first use, large objects and boxed fallback to the general allocator.

    // Reserve the two ordinary objects together. The generic constructor
    // handles cold layouts, exhaustion and a poll due between allocations.
    pub(crate) fn ready_stream(&mut self, layout: u32, nil: usize) -> Option<(usize, bool)> {
        if !self.compiler_heap()
            || self.eden.space.is_empty()
            || self.allocated.checked_add(5 * size_of::<Block>())? >= self.nursery_budget
            || self.sizes.recent[layout as usize % self.sizes.recent.len()] != (layout, 9)
        {
            return None;
        }
        // The 16-character string occupies five blocks. The eight
        // tagged slots follow in a separate five-block %OUTPUT instance.
        let stream = header(layout, 9).ok()? as usize;
        let string = header(STRING_LAYOUT, 10).ok()? as usize;
        let value = self.place(10, HEAP_TAG, |w| {
            let buffer = w.as_ptr().expose_provenance() + HEAP_TAG as usize;
            w[0] = Block([string, 32]);
            w[1..5].fill(Block([0; 2]));
            w[5] = Block([stream, nil]);
            w[6] = Block([0, nil]);
            w[7] = Block([nil, buffer]);
            w[8] = Block([0, 32]);
            w[9] = Block([nil, 0]); // BASE and padding
        })?;
        let address = value - HEAP_TAG as usize + 5 * size_of::<Block>();
        Some((address + INSTANCE_TAG as usize, self.nursery_due()))
    }

    #[inline(always)]
    pub(crate) fn ready_zero_string(&mut self, len: usize) -> Option<(usize, bool)> {
        if !self.compiler_heap()
            || self.eden.space.is_empty()
            || len > 4 * (EDEN_OBJECT_BLOCKS - 1)
        {
            return None;
        }
        // A private output stream starts with four payload blocks. A
        // constant length lets the compiler clear them without a loop.
        let value = if len == 16 {
            place_filled_string(self, 16, '\0')
        } else {
            place_filled_string(self, len, '\0')
        }?;
        Some((value, self.nursery_due()))
    }

    #[inline(always)]
    pub(crate) fn ready_string_copy(&mut self, chars: &[u32]) -> Option<(usize, bool)> {
        if !self.compiler_heap() || self.eden.space.is_empty() || chars.len() > 64 {
            return None;
        }
        let value = place_string(self, chars.len(), |payload| {
            if !chars.len().is_multiple_of(4) {
                *payload.last_mut().unwrap() = Block([0; 2]);
            }
            // Each block holds four native-endian character lanes. The
            // caller supplied a separate stack buffer, disjoint from eden.
            unsafe {
                std::ptr::copy_nonoverlapping(
                    chars.as_ptr(),
                    payload.as_mut_ptr().cast::<u32>(),
                    chars.len(),
                );
            }
        })?;
        Some((value, self.nursery_due()))
    }

    #[inline(always)]
    pub(crate) fn ready_instance(
        &mut self,
        layout: u32,
        slots: &[usize],
    ) -> Option<(usize, bool)> {
        let (id, count) = self.sizes.recent[layout as usize % self.sizes.recent.len()];
        // Only a complete cache hit validates the layout without a map lookup.
        if !self.compiler_heap()
            || self.eden.space.is_empty()
            || layout != id
            || count as usize != slots.len() + 1
            || count & crate::abi::MIXED_SIZE != 0
        {
            return None;
        }
        // Short constructors with no padding need only straight-line
        // stores. Keep the general copy loop out of the hot helper.
        let value = match slots.len() {
            3 => place_instance(self, layout, 4, &slots[..3]),
            5 => place_instance(self, layout, 6, &slots[..5]),
            7 => place_instance(self, layout, 8, &slots[..7]),
            _ => self.place_variable_instance(layout, count, slots),
        }?;
        Some((value, self.nursery_due()))
    }

    #[inline(never)]
    fn place_variable_instance(&mut self, layout: u32, count: u32, slots: &[usize]) -> Option<usize> {
        place_instance(self, layout, count, slots)
    }

    pub(crate) fn base_string(&mut self, len: usize, byte: u8) -> Option<usize> {
        let logical = u32::try_from(2 + len.div_ceil(8)).ok()?;
        if logical & LITERAL_STRING_SIZE != 0 {
            return None;
        }
        let head = header(LATIN1_STRING_LAYOUT, logical).ok()? as usize;
        if let Some(value) = self.place((logical as usize).div_ceil(2), HEAP_TAG, |blocks| {
            blocks[0] = Block([head, len << 1]);
            blocks[1..].fill(Block([usize::from_ne_bytes([byte; 8]); 2]));
        }) {
            return Some(value);
        }
        self.insert(Object::String(PackedString::base(len, byte)?))
    }

    pub(crate) fn filled_string(&mut self, len: usize, ch: char) -> Option<usize> {
        if let Some(value) = place_filled_string(self, len, ch) {
            return Some(value);
        }
        self.insert(Object::String(PackedString::filled(len, ch)?))
    }

    // A leaf has no tagged fields, even when its bytes look like pointers.
    pub(crate) fn octets(&mut self, len: usize, initial: u8) -> Option<usize> {
        self.packed_vector(
            crate::abi::OCTET_VECTOR_LAYOUT,
            len,
            len.checked_mul(8)?,
            usize::from_ne_bytes([initial; 8]),
        )
    }

    pub(crate) fn u16s(&mut self, len: usize, initial: u16) -> Option<usize> {
        self.halfwords(U16_VECTOR_LAYOUT, len, initial)
    }

    pub(crate) fn i16s(&mut self, len: usize, initial: i16) -> Option<usize> {
        self.halfwords(I16_VECTOR_LAYOUT, len, initial as u16)
    }

    fn halfwords(&mut self, layout: u32, len: usize, initial: u16) -> Option<usize> {
        self.packed_vector(
            layout,
            len,
            len.checked_mul(16)?,
            usize::from(initial) * 0x0001_0001_0001_0001,
        )
    }

    pub(crate) fn doubles(&mut self, len: usize, bits: u64) -> Option<usize> {
        let count = u32::try_from(len).ok()?.checked_add(2)?;
        let mut blocks = Vec::new();
        let size = (count as usize).div_ceil(2);
        blocks.try_reserve_exact(size).ok()?;
        blocks.push(Block([
            header(crate::abi::DOUBLE_VECTOR_LAYOUT, count).ok()? as usize,
            len << 1,
        ]));
        blocks.resize(size, Block([bits as usize; 2]));
        if len % 2 == 1 {
            blocks[size - 1].0[1] = 0;
        }
        self.insert(Object::PackedVector(blocks.into_boxed_slice().into()))
    }

    fn octet_len(words: &[Block]) -> Option<usize> {
        let (header, payload) = words.split_first()?;
        let [layout, length] = header.0;
        let len = length >> 1;
        (layout as u32 == crate::abi::OCTET_VECTOR_LAYOUT
            && length & 1 == 0
            && len <= size_of_val(payload))
        .then_some(len)
    }

    pub(crate) fn u16_slice(&self, value: usize) -> Option<&[u16]> {
        let View::PackedVector(words) = self.view(value)? else {
            return None;
        };
        let (header, payload) = words.split_first()?;
        let [layout, length] = header.0;
        if layout as u32 != U16_VECTOR_LAYOUT || length & 1 != 0 || length > size_of_val(payload) {
            return None;
        }
        // Packed blocks are aligned and initialized. The tagged element
        // count is exactly the number of payload bytes for 16-bit elements.
        Some(unsafe { std::slice::from_raw_parts(payload.as_ptr().cast(), length >> 1) })
    }

    /// True for a packed leaf of any layout. `layout` answers only for
    /// objects with traced slots.
    pub(crate) fn is_packed(&self, value: usize) -> bool {
        matches!(self.view(value), Some(View::PackedVector(_)))
    }

    pub(crate) fn octet_slice(&self, value: usize) -> Option<&[u8]> {
        let View::PackedVector(words) = self.view(value)? else {
            return None;
        };
        let len = Self::octet_len(words)?;
        // Packed blocks are initialized, padding-free pairs of usize. Skip
        // the header and borrow only logical bytes until the helper returns.
        Some(unsafe { std::slice::from_raw_parts(words[1..].as_ptr().cast(), len) })
    }

    pub(crate) fn octet_slice_mut(&mut self, value: usize) -> Option<&mut [u8]> {
        if self.in_young_space(value) {
            let Some(View::PackedVector(words)) = (unsafe { View::raw(value) }) else {
                return None;
            };
            let len = Self::octet_len(words)?;
            // Eden words are exclusive to this heap borrow, as a box's are.
            // Take a mutable pointer from the exposed address, not from the
            // shared view: writing through a shared borrow is undefined.
            let payload = (value & !(TAG_MASK as usize)) + std::mem::size_of::<Block>();
            debug_assert_eq!(payload, words[1..].as_ptr().addr());
            return Some(unsafe {
                std::slice::from_raw_parts_mut(std::ptr::with_exposed_provenance_mut::<u8>(payload), len)
            });
        }
        let words: &mut [Block] = if let Some(i) = self.old.mapped(value) {
            self.old.saved[i].blocks_mut(SpanKind::Packed)?
        } else {
            let Object::PackedVector(words) = self.old.get_mut(&value)
                .or_else(|| self.pinned.get_mut(&value))
                .or_else(|| self.fresh.get_mut(&value))
                .or_else(|| self.survivors.get_mut(&value))?
            else { return None };
            words
        };
        let len = Self::octet_len(words)?;
        // Same bounds as octet_slice, with exclusive access to a leaf object.
        Some(unsafe { std::slice::from_raw_parts_mut(words[1..].as_mut_ptr().cast(), len) })
    }

    pub(crate) fn bits(&mut self, len: usize, initial: bool) -> Option<usize> {
        self.packed_vector(
            crate::abi::BIT_VECTOR_LAYOUT,
            len,
            len,
            if initial { usize::MAX } else { 0 },
        )
    }

    pub(crate) fn literal_bits(&mut self, len: usize, words: &[u64]) -> Option<usize> {
        debug_assert_eq!(words.len(), len.div_ceil(64));
        let value = self.bits(len, false)?;
        let mut borrowed = self.eden.object(value);
        let Object::PackedVector(blocks) = (match &mut borrowed {
            Some(object) => object,
            None => self.fresh.get_mut(&value)?,
        }) else {
            return None;
        };
        for (i, &word) in words.iter().enumerate() {
            blocks[1 + i / 2].0[i % 2] = usize::from_ne_bytes(word.to_le_bytes());
        }
        Some(value)
    }

    fn zeroed_packed(head: Block, size: usize) -> Option<Object> {
        // A large output buffer can bypass eden. Keep allocation fallible
        // and let the allocator supply zeroed pages directly.
        let layout = std::alloc::Layout::array::<Block>(size).ok()?;
        // SAFETY: size includes the header and is nonzero. Zero is valid
        // for both words of Block. The Box owns the exact allocated layout.
        let mut blocks = unsafe {
            let ptr = std::alloc::alloc_zeroed(layout).cast::<Block>();
            if ptr.is_null() {
                return None;
            }
            Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, size))
        };
        blocks[0] = head;
        Some(Object::PackedVector(blocks.into()))
    }

    pub(crate) fn shareable_octets(&mut self, len: usize) -> Option<usize> {
        if self.refuse_over_limit() {
            return None;
        }
        let count = u32::try_from(len.div_ceil(8)).ok()?.checked_add(2)?;
        let head = Block([header(OCTET_VECTOR_LAYOUT, count).ok()? as usize, len << 1]);
        let object = Self::zeroed_packed(head, (count as usize).div_ceil(2))?;
        let key = object.tagged();
        self.pinned.try_reserve(1).ok()?;
        self.allocated = self.allocated.checked_add(object.bytes())?;
        self.pinned.insert(key, object);
        Some(key)
    }

    pub(super) fn adopt_pinned(&mut self) -> usize {
        let mut bytes = 0;
        for (key, object) in self.pinned.drain() {
            bytes += object.bytes();
            self.old.insert(key, object);
        }
        self.allocated -= bytes;
        self.promoted += bytes;
        bytes
    }

    /// Old packed leaves never move, including under Grove. Only the
    /// owner descriptor moves when old space grows or is swept.
    pub(crate) fn stable_packed_layout(&self, key: usize) -> Option<u32> {
        if let Some(i) = self.old.mapped(key) {
            let View::PackedVector(words) = self.old.saved[i].view() else { return None };
            return Some(words[0].0[0] as u32);
        }
        let Object::PackedVector(words) = self.pinned.get(&key).or_else(|| self.old.get(&key))? else {
            return None;
        };
        Some(words[0].0[0] as u32)
    }

    pub(crate) fn packed_vector(
        &mut self,
        layout: u32,
        len: usize,
        bits: usize,
        initial: usize,
    ) -> Option<usize> {
        let count = u32::try_from(bits.div_ceil(64)).ok()?.checked_add(2)?;
        let size = (count as usize).div_ceil(2);
        let head = Block([header(layout, count).ok()? as usize, len << 1]);
        if initial == 0 {
            // Eden can contain old data. Zero the entire payload, including
            // padding, without allocating an intermediate boxed vector.
            if let Some(value) = self.place(size, HEAP_TAG, |blocks| {
                blocks[0] = head;
                blocks[1..].fill(Block::default());
            }) {
                return Some(value);
            }
            return self.insert(Self::zeroed_packed(head, size)?);
        }
        let mut blocks = Vec::new();
        blocks.try_reserve_exact(size).ok()?;
        blocks.push(head);
        blocks.resize(size, Block([initial; 2]));
        if !count.is_multiple_of(2) {
            blocks[size - 1].0[1] = 0;
        }
        if !bits.is_multiple_of(64) {
            // Keep the first BITS % 64 bits in memory order: whole bytes,
            // then the low bits of the next byte. On a little-endian host
            // this is the low end of the word; on big-endian the high end.
            let keep = bits % 64;
            let mask = std::array::from_fn(|byte| match keep.saturating_sub(byte * 8) {
                0 => 0,
                n if n >= 8 => 0xff,
                n => (1u8 << n) - 1,
            });
            let last = count as usize - 1;
            blocks[last / 2].0[last % 2] &= usize::from_ne_bytes(mask);
        }
        self.insert(Object::PackedVector(blocks.into_boxed_slice().into()))
    }

    pub(crate) fn vector(&mut self, values: impl ExactSizeIterator<Item = usize>) -> Option<usize> {
        let len = values.len();
        let count = u32::try_from(len).ok()?.checked_add(2)?;
        let blocks = (count as usize).div_ceil(2);
        // A miss leaves the values unconsumed for the boxed path.
        let mut values = values;
        if let Some(value) = place_vector(self, values.by_ref()) {
            return Some(value);
        }
        let mut words = Vec::new();
        words.try_reserve_exact(blocks).ok()?;
        words.push(Block([
            header(SIMPLE_VECTOR_LAYOUT, count).ok()? as usize,
            len << 1,
        ]));
        let mut values = values;
        while let Some(first) = values.next() {
            words.push(Block([first, values.next().unwrap_or(0)]));
        }
        self.insert(Object::Slots(words.into_boxed_slice().into()))
    }

    pub(crate) fn symbol(
        &mut self,
        linkage: usize,
        name: usize,
        home: usize,
        nil: usize,
    ) -> Option<usize> {
        let mut words = Vec::new();
        words.try_reserve_exact(3).ok()?;
        words.push(Block([header(SYMBOL_LAYOUT, 6).ok()? as usize, linkage]));
        words.push(Block([name, home]));
        words.push(Block([crate::abi::MARKER_TAG as usize, nil]));
        self.insert(Object::Slots(words.into_boxed_slice().into()))
    }

    pub(crate) fn closure(
        &mut self,
        entry: usize,
        env: usize,
        version: usize,
        body: usize,
    ) -> Option<usize> {
        let data = closure_words(entry, env, version, body)?;
        if let Some(value) = place_closure(self, &data) {
            return Some(value);
        }
        self.insert(Object::Slots(data.to_vec().into_boxed_slice().into()))
    }

    pub(crate) fn instance(&mut self, layout: u32, slots: &[usize]) -> Option<usize> {
        self.instance_with_raw(layout, slots, 0)
    }

    pub(crate) fn instance_with_raw(
        &mut self,
        layout: u32,
        slots: &[usize],
        raw: u32,
    ) -> Option<usize> {
        let count = instance_count(layout, slots.len(), raw)?;
        let new_layout = match self.sizes.lookup(layout) {
            Some(known) if known != count => return None,
            Some(_) => false,
            None => {
                self.sizes.known.try_reserve(1).ok()?;
                true
            }
        };
        if let Some(value) = place_instance(self, layout, count, slots) {
            if new_layout {
                self.sizes.insert(layout, count);
            }
            return Some(value);
        }
        let len = (slots.len() + 1).div_ceil(2);
        let mut words = Vec::new();
        words.try_reserve_exact(len).ok()?;
        words.resize(len, Block::default());
        words[0].0[0] = header(layout, count).ok()? as usize;
        for (i, &value) in (1..).zip(slots) {
            words[i / 2].0[i % 2] = value;
        }
        let value = self.insert(Object::Slots(words.into_boxed_slice().into()))?;
        if new_layout {
            self.sizes.insert(layout, count);
        }
        Some(value)
    }

    /// A shallow copy of a structure instance, its raw suffix included.
    pub(crate) fn copy_instance(&mut self, value: usize) -> Option<usize> {
        if value & TAG_MASK as usize != INSTANCE_TAG as usize {
            return None;
        }
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        let header = words[0].0[0];
        let layout = header as u32;
        if layout < FIRST_INSTANCE_LAYOUT {
            return None;
        }
        let (total, tagged) = Object::instance_words((header >> SIZE_SHIFT) as u32)?;
        let mut slots = Vec::new();
        slots.try_reserve_exact(total - 1).ok()?;
        slots.extend((1..total).map(|i| words[i / 2].0[i % 2]));
        self.instance_with_raw(layout, &slots, u32::try_from(total - tagged).ok()?)
    }

    pub(super) fn configure_compiler(&mut self) {
        self.compiler_promotion_budget = Some(MIN_PROMOTION);
        self.nursery_budget = nursery_budget(heap_limit());
    }

    pub(super) fn compiler_heap(&self) -> bool {
        self.compiler_promotion_budget.is_some()
    }

    /// For EGCL_GC_TRACE: (allocated bytes, fresh objects, major due).
    pub fn trigger(&self) -> (usize, usize, bool) {
        (self.allocated, self.fresh.index.len(), self.major_due())
    }

    #[inline]
    fn nursery_due(&self) -> bool {
        self.allocated >= self.nursery_budget
    }

    pub fn due(&self) -> bool {
        if self.compiler_heap() {
            // Only evacuation adds promotion debt. Let collect() check
            // that debt at the next collection instead of immediately
            // promoting the survivors we just copied.
            self.nursery_due()
        } else {
            // Short-lived, pointer-free doubles occupy one eden block
            // each. Charge them to the full nursery and heap limit, but
            // keep the smaller collection interval for other allocations.
            self.allocated >= PROGRAM_NURSERY
                || self.allocated - self.eden_double_bytes >= BUDGET
                || (!self.marking && self.major_due())
        }
    }

    pub(super) fn major_due(&self) -> bool {
        self.promoted >= self.promotion_budget() || self.limit_pressure()
    }

    /// The heap may have grown past its limit since the last major
    /// collection: live then, plus promotions and young allocation since.
    /// Only a full collection measures it, so the next one is full.
    pub(super) fn limit_pressure(&self) -> bool {
        let limit = heap_limit();
        limit != 0
            && self.live_after_major.saturating_add(self.promoted).saturating_add(self.allocated) > limit
    }

    pub(super) fn promotion_budget(&self) -> usize {
        self.compiler_promotion_budget.unwrap_or(BUDGET)
    }

    pub(super) fn account_promoted_conses(&mut self, count: usize, concurrent: bool) {
        if concurrent || self.compiler_heap() {
            self.promoted += count * super::STRIDE;
        }
    }

    pub(super) fn arena_bytes(&self) -> (usize, usize) {
        let mut used = 0;
        let mut reserved = 0;
        for arena in [&self.eden, &self.leaves, &self.spare_leaves] {
            used += arena.next * size_of::<Block>();
            reserved += arena.space.len() * size_of::<Block>();
        }
        (used, reserved)
    }

    // The old owner table is complete under the heap lock. Never walk
    // partially initialized thread-local allocations in eden.
    pub(super) fn old_histogram(&self) -> [usize; 7] {
        let mut bytes = [0; 7];
        for i in 0..self.old.len() {
            let object = self.old.at(i);
            let bucket = match object {
                View::String(_) => 0,
                View::Double(_) => 1,
                View::PackedVector(_) => 2,
                View::Slots(slots) => match slots[0].0[0] as u32 {
                    SIMPLE_VECTOR_LAYOUT => 3,
                    CALLABLE_LAYOUT => 4,
                    layout if layout >= FIRST_INSTANCE_LAYOUT => 5,
                    _ => 6,
                },
            };
            bytes[bucket] += match object {
                View::String(w) => size_of_val(w),
                View::Double(w) | View::PackedVector(w) | View::Slots(w) => size_of_val(w),
            };
        }
        bytes
    }

    pub(super) fn string_bytes(&self) -> usize {
        self.old.saved.iter().filter(|s| s.kind == SpanKind::String).map(Span::bytes).sum::<usize>()
            + self.eden.string_bytes() + self.leaves.string_bytes() + self.fresh
            .owners
            .iter()
            .chain(self.survivors.owners.iter())
            .chain(self.old.owners.iter())
            .filter_map(|obj| match obj {
                Object::String(s) => Some(s.bytes()),
                _ => None,
            })
            .sum::<usize>()
    }

    pub(super) fn object_tag(value: usize) -> bool {
        matches!(
            (value & TAG_MASK as usize) as u32,
            HEAP_TAG | INSTANCE_TAG | CALLABLE_TAG
        )
    }

    // Only the collector uses this lookup. From-space objects remain
    // keyed by the original tagged address even after header replacement.
    fn source(&mut self, value: usize) -> Option<(Source<'_>, bool)> {
        if !Self::object_tag(value) {
            return None;
        }
        if let Some(block) = self.eden.first_block(value) {
            return Some((Source::Eden(block), true));
        }
        if let Some(block) = self.leaves.first_block(value) {
            return Some((Source::Eden(block), false));
        }
        self.fresh
            .get_mut(&value)
            .map(|obj| (Source::Object(obj), true))
            .or_else(|| self.survivors.get_mut(&value).map(|obj| (Source::Object(obj), false)))
    }

    pub(super) fn forwarded(&mut self, value: usize) -> Option<usize> {
        let [header, target] = *self.source(value)?.0.first_block();
        (header == 0).then_some(target)
    }

    fn young(&self, value: usize) -> Option<&Object> {
        if !Self::object_tag(value) {
            return None;
        }
        self.fresh
            .get(&value)
            .or_else(|| self.survivors.get(&value))
    }

    pub(super) fn is_young(&self, value: usize) -> bool {
        (Self::object_tag(value) && self.in_young_space(value)) || self.young(value).is_some()
    }

    // A handle from a previous collection may already be stale. Never
    // fall back to reading a private or stack closure through that address.
    pub(super) fn owns(&self, value: usize) -> bool {
        let address = value & !(TAG_MASK as usize);
        Self::object_tag(value)
            && (address.wrapping_sub(self.eden.base()) < self.eden.next * size_of::<Block>()
                || address.wrapping_sub(self.leaves.base()) < self.leaves.next * size_of::<Block>()
                || self.old.index.contains_key(&value)
                || self.young(value).is_some()
                || self.pinned.contains_key(&value))
    }

    pub(super) fn view(&self, value: usize) -> Option<View<'_>> {
        if Self::object_tag(value) && self.in_young_space(value) {
            return unsafe { View::raw(value) };
        }
        let object = self.young(value).map(Object::view)
            .or_else(|| self.old.index.get(&value).map(|i| self.old.at(i)))
            .or_else(|| self.pinned.get(&value).map(Object::view));
        let Some(view) = object else {
            // A closure another thread boxed privately, not yet adopted.
            return raw_closure(value).map(|words| View::Slots(words));
        };
        // Every indexed object must describe itself: the contiguous object
        // space reads objects this way.
        debug_assert!(unsafe { View::raw(value) }.is_some_and(|raw| raw.same(&view)));
        Some(view)
    }

    // Independently owned objects only. Use view for all live objects.
    #[cfg(test)]
    pub(super) fn get(&self, value: usize) -> Option<&Object> {
        self.young(value).or_else(|| self.old.get(&value)).or_else(|| self.pinned.get(&value))
    }

    pub fn text(&self, mut value: usize) -> Option<String> {
        let mut offset = 0usize;
        let mut length = None;
        loop {
            match self.view(value)? {
                View::String(s) => {
                    return match length {
                        Some(n) => crate::data::string_slice(s, offset, n),
                        None => Some(crate::data::string_text(s)),
                    };
                }
                View::Slots(words) if words[0].0[0] as u32 == ADJUSTABLE_VECTOR_LAYOUT => {
                    // Parent fill pointers do not restrict storage shared by a view.
                    let capacity = self.read(value, 3)? >> 1;
                    let fill = self.read(value, 1)?;
                    let n = *length.get_or_insert(if fill & 1 == 0 { fill >> 1 } else { capacity });
                    if offset.checked_add(n)? > capacity {
                        return None;
                    }
                    let displacement = self.read(value, 4)?;
                    if displacement & 1 == 0 {
                        offset = offset.checked_add(displacement >> 1)?;
                    }
                    value = self.read(value, 0)?;
                }
                _ => return None,
            }
        }
    }

    pub(crate) fn layout(&self, value: usize) -> Option<u32> {
        if value & TAG_MASK as usize == CALLABLE_TAG as usize {
            return (self.eden.contains(value)
                || self.fresh.index.contains_key(&value)
                || self.survivors.index.contains_key(&value)
                || self.old.index.contains_key(&value)
                || raw_closure(value).is_some())
                .then_some(CALLABLE_LAYOUT);
        }
        Some(self.view(value)?.header()? as u32)
    }

    /// Closure instances move, but share a pinned code descriptor.
    pub(crate) fn closure_body(&self, value: usize) -> Option<usize> {
        if value & TAG_MASK as usize != CALLABLE_TAG as usize {
            return None;
        }
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        (words[0].0[0] as u32 == CALLABLE_LAYOUT).then_some(words.get(2)?.0[0])
    }

    pub(crate) fn closure_environment(&self, value: usize) -> Option<usize> {
        self.closure_body(value)?;
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        Some(words[1].0[0])
    }

    pub(crate) fn symbol_fields(&self, value: usize) -> Option<[usize; 2]> {
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        (words[0].0[0] as u32 == SYMBOL_LAYOUT).then(|| words[1].0)
    }

    // Raw window-owned linkage is copied intact by evacuation. It never
    // points into the moving heap and does not participate in card marking.
    pub(crate) fn symbol_link_key(&self, value: usize) -> Option<usize> {
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        (words[0].0[0] as u32 == SYMBOL_LAYOUT).then(|| words[0].0[1])
    }

    pub(crate) fn symbol_link(&mut self, value: usize) -> Option<&mut usize> {
        if self.eden.contains(value) {
            let block = self.eden.first_block(value)?;
            return (block[0] as u32 == SYMBOL_LAYOUT).then(|| &mut block[1]);
        }
        let words: &mut [Block] = if let Some(i) = self.old.index.get(&value) {
            self.old.slots_mut(i)?
        } else {
            let Object::Slots(words) = self.fresh.get_mut(&value)
                .or_else(|| self.survivors.get_mut(&value))?
            else { return None };
            words
        };
        (words[0].0[0] as u32 == SYMBOL_LAYOUT).then(|| &mut words[0].0[1])
    }

    pub(crate) fn symbol_value(&self, value: usize) -> Option<usize> {
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        (words[0].0[0] as u32 == SYMBOL_LAYOUT).then(|| words[2].0[0])
    }

    pub(crate) fn symbol_plist(&self, value: usize) -> Option<usize> {
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        (words[0].0[0] as u32 == SYMBOL_LAYOUT).then(|| words[2].0[1])
    }

    /// Borrow the tagged elements without exposing the header or final padding.
    pub(crate) fn vector_elements(&self, value: usize) -> Option<impl ExactSizeIterator<Item = usize> + '_> {
        if value & TAG_MASK as usize != HEAP_TAG as usize {
            return None;
        }
        let View::Slots(words) = self.view(value)? else {
            return None;
        };
        let header = words[0].0[0];
        if header as u32 != SIMPLE_VECTOR_LAYOUT {
            return None;
        }
        Some(Object::slot_bounds(header).map(move |i| words[i / 2].0[i % 2]))
    }

    pub(super) fn read(&self, value: usize, index: usize) -> Option<usize> {
        let obj = self.view(value)?;
        if matches!(obj.header()? as u32, SYMBOL_LAYOUT | COMPLEX_LAYOUT | RATIO_LAYOUT) {
            return None;
        }
        let word = index.checked_add(obj.bounds().start)?;
        if word >= obj.bounds().end {
            return None;
        }
        let View::Slots(words) = obj else {
            return None;
        };
        Some(words[word / 2].0[word % 2])
    }

    pub(super) fn write(
        &mut self,
        value: usize,
        field: Field,
        new: usize,
        nursery_cons: bool,
    ) -> Option<()> {
        self.exchange(value, field, None, new, nursery_cons).map(|_| ())
    }

    /// Store `new`, or with `expected` compare-and-swap it, returning the
    /// value observed in the field. Both apply the same barriers.
    pub(super) fn exchange(
        &mut self,
        value: usize,
        field: Field,
        expected: Option<usize>,
        new: usize,
        nursery_cons: bool,
    ) -> Option<usize> {
        // A privately allocated object is young but in no index yet.
        let unregistered = self.unregistered(new);
        let mut in_eden = self.eden.object(value).or_else(|| self.leaves.object(value));
        // Initialization and mutation both come in runs. Predict only
        // which map to probe first. The hit determines the barrier even
        // if a collection has moved the owner since the previous write.
        let fresh = if let Some(obj) = in_eden.as_mut() {
            Some(obj)
        } else if self.prefer_old_writes {
            None
        } else {
            self.fresh.get_mut(&value)
        };
        let mut mapped;
        let (obj, remember) = if let Some(obj) = fresh {
            (obj, false)
        } else if let Some(i) = self.old.index.get(&value) {
            let obj = if let Some(span) = self.old.saved.get_mut(i) {
                // SAFETY: exclusive heap borrow throughout this store.
                mapped = unsafe { span.descriptor() };
                &mut mapped
            } else {
                &mut self.old.owners[i - self.old.saved.len()]
            };
            self.prefer_old_writes = true;
            let young = self.marking
                || nursery_cons
                || unregistered
                || (Self::object_tag(new)
                    && (self.eden.contains(new)
                        || self.leaves.contains(new)
                        || self.fresh.index.contains_key(&new)
                        || self.survivors.index.contains_key(&new)));
            (obj, young)
        } else {
            let skipped_fresh = self.prefer_old_writes;
            self.prefer_old_writes = false;
            let obj = if skipped_fresh {
                self.fresh.get_mut(&value)
            } else {
                None
            };
            (obj.or_else(|| self.survivors.get_mut(&value))?, false)
        };
        if let Object::String(text) = obj {
            let Field::Element(index) = field else {
                return None;
            };
            if expected.is_some() {
                return None;
            }
            return text.set(index, crate::data::character(new)?).map(|()| new);
        }
        let symbol_value = matches!(field, Field::SymbolValue);
        let Object::Slots(_) = obj else { return None };
        // The owner lookup validated this address. The lock protects
        // the indexes and barriers, but other workers can still CAS the
        // same slot. Never form an exclusive reference to its storage.
        let ptr = std::ptr::with_exposed_provenance_mut::<usize>(value & !(TAG_MASK as usize));
        let header = unsafe { ptr.read() };
        let index = match (header as u32, field) {
            (SYMBOL_LAYOUT, Field::SymbolHome) => 1,
            (SYMBOL_LAYOUT, Field::SymbolValue) => 2,
            (SYMBOL_LAYOUT, Field::SymbolPlist) => 3,
            (SYMBOL_LAYOUT | COMPLEX_LAYOUT | RATIO_LAYOUT, _) => return None,
            (_, Field::Element(index)) => index,
            _ => return None,
        };
        let word = Object::slot_word(header, index)?;
        let field = unsafe { AtomicUsize::from_ptr(ptr.add(word)) };
        if remember {
            self.dirty.try_reserve(1).ok()?;
            self.dirty.insert((value, word / WORDS_PER_CARD));
            self.satb.record(field.load(Ordering::Relaxed));
        }
        if let Some(expected) = expected {
            // Recording the card even on a failed exchange is harmless.
            return Some(compare_slot(field, expected, new));
        }
        let old = field.load(Ordering::Relaxed);
        // SYMBOL-VALUE readers acquire without the heap lock.
        field.store(new, if symbol_value { Ordering::Release } else { Ordering::Relaxed });
        Some(old)
    }

    pub(super) fn sweep(
        &mut self,
        marked: &AddressSet,
        live_cons_bytes: usize,
        trace: bool,
    ) -> u128 {
        let mut live = live_cons_bytes;
        // Marks also include young objects, so this bounds the number
        // of surviving owners from above. Reuse the buckets when most
        // owners die instead of looking up every dead address.
        let before = self.old.len();
        let rebuild = marked.len() < before / 2;
        let saved = self.old.saved.len();
        let (kept, bytes) = compact_owners(&mut self.old.saved, &mut self.old.index,
            marked, rebuild, Span::tagged, Span::bytes);
        live += bytes;
        let mut prefix = kept;
        let (kept, bytes) = compact_owners(&mut self.old.owners, &mut self.old.index,
            marked, rebuild, Object::tagged, Object::bytes);
        live += bytes;
        if prefix == saved {
            prefix += kept;
        }
        let compacting = before != self.old.len();
        self.dirty.retain(|(word, _)| marked.contains(word));
        // Only owners after the first deletion have changed ordinals.
        let started = trace.then(crate::time::Instant::now);
        if compacting {
            if rebuild {
                self.old.index.clear();
                prefix = 0;
            }
            self.reindex_from(prefix);
        }
        let reindex = started.map_or(0, |t| t.elapsed().as_micros());
        // Amortize full scans over approximately one live old generation
        // of new promotions. Cap growth even for large compiler sessions.
        if self.compiler_heap() {
            self.compiler_promotion_budget = Some(live.clamp(MIN_PROMOTION, MAX_PROMOTION));
        }
        self.promoted = 0;
        let limit = heap_limit();
        self.live_after_major = live;
        self.majors += 1;
        // The resident REPL runs user code on the compiler's heap: limit it too.
        self.over_limit = limit != 0 && live > limit;
        self.limit_grace = false;
        static TRACE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        if *TRACE.get_or_init(|| std::env::var_os("EGCL_GC_TRACE").is_some()) {
            eprintln!("gc major live={live} limit={limit} over={}", self.over_limit);
        }
        reindex
    }

    pub(super) fn reindex_from(&mut self, first: usize) {
        self.slot_cards.truncate_index(first);
        for (i, span) in self.old.saved.iter().enumerate().skip(first) {
            // Image objects never belong to the leaf promotion arena.
            let key = span.tagged();
            self.old.index.insert_key(key, i, false);
            if let View::Slots(words) = span.view() {
                self.slot_cards.register_slots(i, key & !15, words[0].0[0]);
            }
        }
        let base = self.old.saved.len();
        for (i, obj) in self.old.owners.iter().enumerate().skip(first.saturating_sub(base)) {
            let i = base + i;
            self.old.index.insert(obj.tagged(), i, obj);
            self.slot_cards.register(i, obj);
        }
    }
}

// Apply the same stable sweep to saved spans and later promotions. Return
// the unchanged prefix and total live bytes for this part of the table.
fn compact_owners<T: Send>(
    table: &mut Vec<T>,
    index: &mut OwnerIndex,
    marked: &AddressSet,
    rebuild: bool,
    tagged: fn(&T) -> usize,
    bytes_of: fn(&T) -> usize,
) -> (usize, usize) {
    let mut prefix = 0;
    let mut live = 0;
    let workers = super::paused::workers(table.len());
    if workers > 1 {
        // Stable local compaction puts the dead descriptors at the end
        // of each chunk. Join before retiring storage or changing any
        // address index. The final retain preserves allocation order.
        let length = table.len();
        let size = length.div_ceil(workers);
        let groups = super::paused::chunks(table, size, |base, owners| {
            let mut bytes = 0;
            let mut kept = 0;
            let mut first_dead = length;
            for i in 0..owners.len() {
                if marked.contains(&tagged(&owners[i])) {
                    bytes += bytes_of(&owners[i]);
                    owners.swap(kept, i);
                    kept += 1;
                } else if first_dead == length {
                    first_dead = base + i;
                }
            }
            (kept, bytes, first_dead)
        });
        // Local swaps already changed ordinals in the first chunk
        // with a deletion. Repair from its original gap.
        prefix = groups.iter().map(|g| g.2).min().unwrap();
        live += groups.iter().map(|g| g.1).sum::<usize>();
        let mut position = 0;
        table.retain(|object| {
            let i = position;
            position += 1;
            if i % size < groups[i / size].0 {
                true
            } else {
                if !rebuild {
                    index.remove(&tagged(object));
                }
                false
            }
        });
    } else {
        let mut compacting = false;
        table.retain(|object| {
            let key = tagged(object);
            if marked.contains(&key) {
                if !compacting {
                    prefix += 1;
                }
                live += bytes_of(object);
                return true;
            }
            compacting = true;
            if !rebuild {
                index.remove(&key);
            }
            false
        });
    }
    (prefix, live)
}

#[derive(Default)]
pub(super) struct Copies {
    leaf_arena: LeafArena,
    pub(super) packed_moves: usize,
    leaves: Eden,
    survivors: Owners,
}

impl Copies {
    pub(super) fn new(space: &mut Objects) -> Self {
        Self {
            leaves: std::mem::take(&mut space.spare_leaves),
            ..Self::default()
        }
    }

    pub fn forward_slot(
        &mut self,
        space: &mut Objects,
        arena: Option<&mut super::grove::Arena>,
        slot: &mut usize,
        work: &mut Vec<super::Destination>,
    ) -> bool {
        let value = *slot;
        let Some((mut source, fresh)) = space.source(value) else {
            return false;
        };
        if let [0, target] = *source.first_block() {
            *slot = target;
            return fresh;
        }
        // Lazily allocate at most 1 MiB per buffer. Overflow keeps the
        // indexed path, including its normal promotion age.
        const LEAF_BLOCKS: usize = (1 << 20) / size_of::<Block>();
        if fresh && let Source::Eden(block) = &mut source {
            let base = std::ptr::from_ref(&**block).expose_provenance();
            let obj = eden_object(base).unwrap();
            if !matches!(obj, Object::Slots(_))
                && let Some(target) = self.leaves.take(&obj, LEAF_BLOCKS)
            {
                **block = [0, target];
                *slot = target;
                match obj {
                    Object::String(_) => space.string_moves += 1,
                    Object::PackedVector(_) => self.packed_moves += 1,
                    _ => {}
                }
                return true;
            }
        }
        let compact = if !fresh && let Source::Eden(block) = &mut source {
            let base = std::ptr::from_ref(&**block).expose_provenance();
            self.leaf_arena.copy(&eden_object(base).unwrap())
        } else {
            None
        };
        let copy = compact.unwrap_or_else(|| source.copy(if fresh { None } else { arena }));
        let target = copy.tagged();
        // Publish before tracing children so aliases and cycles see the
        // same destination. The copy has its original header and payload.
        *source.first_block() = [0, target];
        match copy {
            Object::Double(_) | Object::Slots(_) => {}
            Object::String(_) => space.string_moves += 1,
            Object::PackedVector(_) => self.packed_moves += 1,
        }
        if !fresh {
            space.promoted += copy.bytes();
        }
        // The worklist owns the buffer until its children are forwarded.
        // Cycles find the forwarding address in the source block.
        if matches!(copy, Object::Slots(_)) {
            work.push(super::Destination::Slots {
                obj: copy,
                old: !fresh,
            });
        } else if fresh {
            self.survivors.insert(target, copy);
        } else {
            space.old.insert(target, copy);
        }
        *slot = target;
        fresh
    }

    pub fn contains(&self, word: usize) -> bool {
        self.leaves.contains(word) || self.survivors.index.contains_key(&word)
    }

    pub fn finish(self, space: &mut Objects) {
        space.eden.reset();
        space.leaves.reset();
        space.spare_leaves = std::mem::replace(&mut space.leaves, self.leaves);
        space.fresh.clear();
        space.allocated = 0;
        space.eden_double_bytes = 0;
        space.double_chunk = [0; 2];
        space.survivors = self.survivors;
    }
}

impl super::Evacuation {
    pub(super) fn scan_slots(
        &mut self,
        heap: &mut super::ConsSpace,
        mut obj: Object,
        old: bool,
    ) {
        match obj.header().unwrap() as u32 {
            SYMBOL_LAYOUT => self.stats.symbol_moves += 1,
            SIMPLE_VECTOR_LAYOUT => self.stats.vector_moves += 1,
            CALLABLE_LAYOUT => self.stats.closure_moves += 1,
            _ => self.stats.instance_moves += 1,
        }
        let key = obj.tagged();
        let Object::Slots(words) = &mut obj else { unreachable!() };
        self.trace_slots(heap, key, words, old, None);
        if old {
            heap.objects
                .slot_cards
                .register(heap.objects.old.len(), &obj);
            heap.objects.old.insert(obj.tagged(), obj);
        } else {
            self.objects.survivors.insert(obj.tagged(), obj);
        }
    }

    pub(super) fn trace_slots(
        &mut self,
        heap: &mut super::ConsSpace,
        value: usize,
        words: &mut [Block],
        old: bool,
        card: Option<usize>,
    ) {
        let mut range = Object::slot_bounds(words[0].0[0]);
        if let Some(c) = card {
            range.start = range.start.max(c * WORDS_PER_CARD);
            range.end = range.end.min((c + 1) * WORDS_PER_CARD);
        }
        // Cards start at the header, not at the first traced field.
        // Scan every edge even after the first survivor on a card.
        while range.start < range.end {
            let c = range.start / WORDS_PER_CARD;
            let end = range.end.min((c + 1) * WORDS_PER_CARD);
            let mut remember = false;
            for i in range.start..end {
                let slot = &mut words[i / 2].0[i % 2];
                if *slot & 1 != 0 {
                    remember |= self.forward_slot(heap, slot);
                    if old
                        && let Some(index) = heap.grove.as_mut().and_then(|gc| gc.incoming.as_mut())
                    {
                        index.record(value, c, *slot);
                    }
                }
            }
            if old && remember {
                heap.objects.dirty.insert((value, c));
            }
            range.start = end;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{super::ConsSpace, Object};

    #[test]
    fn pinned_octets_survive_in_place_until_unreachable() {
        for first_major in [false, true] {
            let mut heap = ConsSpace::new(16);
            let v = heap.objects.shareable_octets(17).unwrap();
            let total = heap.allocated_bytes();
            assert_eq!(total, 48);
            let bytes = heap.objects.octet_slice_mut(v).unwrap();
            assert_eq!(bytes, &[0; 17]);
            let address = bytes.as_ptr();
            assert_eq!(address as usize % 16, 0);
            bytes[16] = 92;
            let mut roots = [v];
            for major in [first_major, false, true] {
                heap.collect(&mut roots, major).unwrap();
                assert_eq!(roots, [v]);
                assert_eq!(heap.allocated_bytes(), total);
                assert_eq!(heap.objects.allocated, 0);
                let bytes = heap.objects.octet_slice_mut(v).unwrap();
                assert_eq!(bytes.as_ptr(), address);
                assert_eq!(bytes[16], 92);
            }
            heap.collect(&mut [], true).unwrap();
            assert!(!heap.objects.owns(v));
        }
    }

    #[test]
    #[ignore = "manual old-generation card coverage and pause measurement"]
    fn measure_old_card_pauses() {
        use crate::abi::{SLOT_CARD_MASK, SLOT_CARD_SHIFT};
        use crate::time::Instant;

        let mut heap = ConsSpace::new(1024);
        heap.objects.configure_compiler();
        let mut roots = Vec::new();
        // 196608 vectors with 512 bytes each, including their headers.
        for _ in 0..196608 {
            roots.push(heap.vector(62, 0).unwrap());
        }
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let start = Instant::now();
        heap.collect(&mut roots, true).unwrap();
        let sweep = start.elapsed();
        let mut pauses = Vec::new();
        let mut scans = 0;
        for i in 0..101 {
            let child = heap.vector(1, 84).unwrap();
            for &owner in roots.iter().skip(i).step_by(257) {
                let Object::Slots(words) = heap.objects.old.get_mut(&owner).unwrap() else {
                    unreachable!()
                };
                let slot = &mut words[1].0[0];
                let addr = std::ptr::from_mut(slot).addr();
                let card = (addr >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
                heap.objects.slot_cards.marks[card] = 1;
                *slot = child;
            }
            let start = Instant::now();
            let report = heap.collect(&mut roots, false).unwrap();
            pauses.push(start.elapsed());
            scans += report.scanned_cards;
            let moved = heap.element(roots[i], 0).unwrap();
            assert_ne!(moved, child);
            assert_eq!(heap.element(moved, 0), Some(84));
        }
        pauses.sort_unstable();
        eprintln!(
            "96 MiB sweep {sweep:?} p50 {:?} p95 {:?} p99 {:?} scans {scans}",
            pauses[50], pauses[95], pauses[99]
        );
    }

    #[test]
    fn reverse_index_matches_slot_addresses_across_regions() {
        use crate::abi::{SLOT_CARD_MASK, SLOT_CARD_SHIFT};
        let mut heap = ConsSpace::new(32);
        let owner = heap.vector(140_000, 0).unwrap();
        let Object::Slots(words) = heap.objects.fresh.get(&owner).unwrap() else {
            unreachable!()
        };
        // Independently enumerate each payload word, including partial
        // cards at the ends of an allocation spanning more than one MiB.
        let mut expected = std::collections::BTreeMap::new();
        for i in 2..140_002 {
            let addr = std::ptr::from_ref(&words[i / 2].0[i % 2]).addr();
            let page = (addr >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
            let cards = expected
                .entry(page)
                .or_insert_with(std::collections::BTreeSet::new);
            cards.insert(i / super::WORDS_PER_CARD);
        }
        let mut table = super::SlotCards::default();
        table.register(7, heap.objects.fresh.get(&owner).unwrap());
        for (page, cards) in expected {
            table.marks[page] = 1;
            let mut dirty = Vec::new();
            table.drain(&mut dirty);
            assert_eq!(dirty, cards.into_iter().map(|c| (7, c)).collect::<Vec<_>>());
        }
    }

    #[test]
    fn truncation_preserves_marked_aliases_and_reused_ordinals() {
        let mut table = super::SlotCards::default();
        table.add(10, 0, 1, 2);
        table.add(10, 1, 3, 3);
        table.add(10, 2, 4, 4);
        table.add(11, 2, 5, 5);
        table.add(1024, 3, 6, 6);
        table.add(10, u32::MAX as usize + 1, 7, 7);
        for page in [10, 11, 1024] {
            table.marks[page] = 1;
        }
        table.truncate_index(1);
        table.add(11, 1, 8, 8);
        let mut dirty = Vec::new();
        table.drain(&mut dirty);
        dirty.sort_unstable();
        assert_eq!(dirty, [(0, 1), (0, 2), (1, 8)]);
    }

    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    #[test]
    fn grouped_doubles_preserve_payloads_across_index_buckets() {
        let mut heap = ConsSpace::new(32);
        let mut roots = (0..1024)
            .map(|i| heap.objects.double(0x7ff8_0000_0000_0000 | i).unwrap())
            .collect::<Vec<_>>();
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        assert_eq!(heap.objects.old.index.grouped, roots.len());
        assert!(heap.objects.old.index.pages.len() >= 4);
        let dead = roots[1];
        roots[1] = 0;
        heap.collect(&mut roots, true).unwrap();
        assert!(!heap.objects.owns(dead));
        for (i, root) in roots.into_iter().enumerate().filter(|(i, _)| *i != 1) {
            assert!(heap.objects.owns(root));
            assert_eq!(
                unsafe { crate::data::double_bits(root) },
                Some(0x7ff8_0000_0000_0000 | i as u64)
            );
        }
    }

    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    #[test]
    fn grouped_strings_keep_identity_through_dense_and_sparse_sweeps() {
        let mut heap = ConsSpace::new(32);
        let mut roots = (0..5000)
            .map(|i| heap.string(&format!("text-{i}")).unwrap())
            .collect::<Vec<_>>();
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        assert!(heap.objects.old.index.grouped > 4000);
        assert!(!heap.objects.owns(roots[0] + 16));
        let mut keep = roots.clone();
        for modulus in [3, 31] {
            for (i, slot) in keep.iter_mut().enumerate() {
                if (modulus == 3 && i % 3 == 0) || (modulus == 31 && i % 31 != 0) {
                    *slot = 0;
                }
            }
            heap.collect(&mut keep, true).unwrap();
            for (i, &slot) in keep.iter().enumerate() {
                if slot == 0 {
                    assert!(!heap.objects.owns(roots[i]));
                } else {
                    assert_eq!(heap.string_value(slot).unwrap(), format!("text-{i}"));
                    assert_eq!(
                        heap.objects.old.owners[heap.objects.old.index.get(&slot).unwrap()].tagged(),
                        slot
                    );
                }
            }
        }
        heap.collect(&mut [], true).unwrap();
        assert!(heap.objects.old.index.is_empty());
        assert!(heap.objects.old.index.pages.is_empty());
    }

    #[test]
    fn sweep_repairs_only_compacted_owners() {
        let mut heap = crate::heap::ConsSpace::new(32);
        let mut roots = (0..6).map(|_| heap.vector(2, 0).unwrap()).collect::<Vec<_>>();
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let before = heap.objects.old.owners.iter().map(super::Object::tagged).collect::<Vec<_>>();
        let mut keep = [before[0], before[1], before[3], before[5]];
        for _ in 0..2 {
            heap.collect(&mut keep, true).unwrap();
            assert_eq!(heap.objects.old.index.len(), keep.len());
            for (i, key) in keep.iter().enumerate() {
                assert_eq!(heap.objects.old.index.get(key).unwrap(), i);
                assert_eq!(heap.objects.old.owners[i].tagged(), *key);
            }
            assert!(!heap.objects.old.index.contains_key(&before[2]));
            assert!(!heap.objects.old.index.contains_key(&before[4]));
        }
    }

    #[test]
    fn sparse_sweep_keeps_prefix_and_moved_owners() {
        let mut heap = crate::heap::ConsSpace::new(32);
        let mut roots = (0..32).map(|_| heap.vector(2, 0).unwrap()).collect::<Vec<_>>();
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let owners = &heap.objects.old.owners;
        let mut keep = [owners[0].tagged(), owners[1].tagged(), owners[31].tagged()];
        heap.collect(&mut keep, true).unwrap();
        assert_eq!(heap.objects.old.index.len(), keep.len());
        for (i, obj) in heap.objects.old.owners.iter().enumerate() {
            assert!(keep.contains(&obj.tagged()));
            assert_eq!(heap.objects.old.index.get(&obj.tagged()).unwrap(), i);
        }
        heap.collect(&mut [], true).unwrap();
        assert!(heap.objects.old.index.is_empty());
    }

    #[test]
    fn wide_owner_and_compact_links_share_a_mark() {
        let mut table = super::SlotCards::default();
        let wide = u32::MAX as usize + 1;
        table.add(1023, wide, 2, 4);
        table.add(1023, 1, 5, 7);
        table.add(1023, 2, 0, 0);
        table.add(1024, 3, 1, 1);
        table.marks[1023] = 1;
        let mut dirty = Vec::new();
        table.drain(&mut dirty);
        dirty.sort_unstable();
        assert_eq!(
            dirty,
            [
                (1, 5),
                (1, 6),
                (1, 7),
                (2, 0),
                (wide, 2),
                (wide, 3),
                (wide, 4)
            ]
        );
        table.reset_index();
        table.marks[1023] = 1;
        dirty.clear();
        table.drain(&mut dirty);
        assert!(dirty.is_empty());
    }

    #[test]
    fn native_marks_cover_physical_boundaries_and_survive_collisions() {
        use crate::abi::{SLOT_CARD_MASK, SLOT_CARD_SHIFT, TAG_MASK};
        let mut heap = ConsSpace::new(32);
        let mut roots = [heap.vector(400, 0).unwrap(), heap.vector(1, 0).unwrap()];
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let [owner, alias] = roots;
        let child = heap.vector(1, 84).unwrap();
        let base = owner & !(TAG_MASK as usize);
        let card = |word: usize| ((base + word * 8) >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
        let boundary = (3..400).find(|&w| card(w) != card(w - 1)).unwrap();
        // Force a second old owner into the same masked address bucket.
        let cards = &mut heap.objects.slot_cards;
        cards.add(card(boundary), heap.objects.old.index.get(&alias).unwrap(), 0, 0);
        cards.marks[card(boundary)] = 1;
        cards.marks[card(boundary - 1)] = 1;
        let Object::Slots(words) = heap.objects.old.get_mut(&owner).unwrap() else {
            unreachable!()
        };
        for i in [boundary - 1, boundary] {
            words[i / 2].0[i % 2] = child;
        }
        let Object::Slots(words) = heap.objects.old.get_mut(&alias).unwrap() else {
            unreachable!()
        };
        words[1].0[0] = child;
        let mut previous = child;
        assert!(heap.objects.dirty.is_empty());
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
            let moved = heap.element(alias, 0).unwrap();
            assert_ne!(moved, previous);
            previous = moved;
            assert_eq!(heap.element(moved, 0), Some(84));
            assert_eq!(heap.element(owner, boundary - 3), Some(moved));
            assert_eq!(heap.element(owner, boundary - 2), Some(moved));
            assert!(heap.objects.slot_cards.marks.iter().all(|&m| m == 0));
        }
        assert!(heap.objects.dirty.is_empty());
        heap.objects.slot_cards.marks[card(boundary)] = 1;
        heap.collect(&mut [], true).unwrap();
        assert!(heap.objects.slot_cards.regions.iter().all(Option::is_none));
    }

    #[test]
    fn vector_elements_exclude_padding_across_collections() {
        let mut heap = ConsSpace::new(32);
        let mut roots = [heap.vector(3, 42).unwrap(), heap.vector(0, 0).unwrap(), heap.octets(3, 0).unwrap()];
        assert!(heap.objects.vector_elements(0).is_none());
        for _ in 0..3 {
            assert!(heap.objects.vector_elements(roots[0]).unwrap().eq([42, 42, 42]));
            assert_eq!(heap.objects.vector_elements(roots[1]).unwrap().len(), 0);
            assert!(heap.objects.vector_elements(roots[2]).is_none());
            heap.collect(&mut roots, false).unwrap();
        }
    }

    #[test]
    fn pending_native_mark_survives_owner_compaction() {
        use crate::abi::{SLOT_CARD_MASK, SLOT_CARD_SHIFT};
        let mut heap = ConsSpace::new(32);
        let mut roots = [heap.vector(1, 0).unwrap(), heap.vector(1, 0).unwrap()];
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        // Keep only the last owner so sweeping must change its ordinal.
        let owner = heap.objects.old.owners.last().unwrap().tagged();
        let child = heap.vector(1, 84).unwrap();
        let Object::Slots(words) = heap.objects.old.get_mut(&owner).unwrap() else {
            unreachable!()
        };
        let slot = &mut words[1].0[0];
        let card = (std::ptr::from_mut(slot).addr() >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
        heap.objects.slot_cards.marks[card] = 1;
        *slot = child;
        heap.collect(&mut [owner], true).unwrap();
        assert_eq!(heap.objects.old.index.get(&owner).unwrap(), 0);
        let moved = heap.element(owner, 0).unwrap();
        assert_ne!(moved, child);
        assert_eq!(heap.element(moved, 0), Some(84));
    }

    #[test]
    fn leaf_survivors_keep_aliases_and_old_edges_until_promotion() {
        let mut heap = ConsSpace::new(32);
        let mut owner = [heap.vector(1, 0).unwrap()];
        for _ in 0..2 {
            heap.collect(&mut owner, false).unwrap();
        }
        let token = heap.cons(0, 0).unwrap();
        let bytes = heap.octets(10, 12).unwrap();
        let hash = heap.identity_hash(bytes).unwrap();
        assert!(heap.register_weak(token, bytes));
        let mut roots = [owner[0], token, bytes, bytes];
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(roots[2], roots[3]);
        assert!(heap.objects.leaves.contains(roots[2]));
        assert_eq!(heap.weak_value(roots[1]), Some(roots[2]));
        heap.objects.octet_slice_mut(roots[2]).unwrap()[3] = 99;
        assert!(heap.store_element(roots[0], 0, roots[3]));
        heap.collect(&mut roots[..2], false).unwrap();
        let moved = heap.element(roots[0], 0).unwrap();
        assert!(heap.objects.old.index.contains_key(&moved));
        assert_eq!(heap.identity_hash(moved), Some(hash));
        assert_eq!(heap.objects.octet_slice(moved).unwrap()[3], 99);
        assert_eq!(heap.weak_value(roots[1]), Some(moved));
        assert!(heap.store_element(roots[0], 0, 0));
        heap.collect(&mut roots[..2], true).unwrap();
        assert_eq!(heap.weak_value(roots[1]), None);
    }

    #[test]
    fn full_leaf_buffer_falls_back_to_indexed_survivors() {
        let mut heap = ConsSpace::new(32);
        heap.objects.spare_leaves.ensure(1);
        let mut roots = [heap.objects.double(0).unwrap(), heap.string("overflow").unwrap()];
        for pass in 0..2 {
            heap.collect(&mut roots, false).unwrap();
            if pass == 0 {
                assert!(heap.objects.leaves.contains(roots[0]));
                assert!(heap.objects.survivors.index.contains_key(&roots[1]));
            }
            assert_eq!(heap.string_value(roots[1]).as_deref(), Some("overflow"));
        }
    }

    #[test]
    fn scanning_an_old_card_keeps_leaf_promotions() {
        let mut heap = ConsSpace::new(32);
        let mut roots = [heap.vector(1, 0).unwrap()];
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let text = heap.string("retained").unwrap();
        assert!(heap.store_element(roots[0], 0, text));
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let leaf = heap.element(roots[0], 0).unwrap();
        assert!(heap.objects.old.index.contains_key(&leaf));
        assert_eq!(heap.string_value(leaf).as_deref(), Some("retained"));
    }

    #[test]
    fn only_old_destinations_remember_young_values_across_cards() {
        let mut heap = ConsSpace::new(16);
        let boundary = super::WORDS_PER_CARD - 2; // length and header
        let mut roots = [heap.vector(boundary + 2, 0).unwrap(), 0];
        for _ in 0..2 {
            let fresh = heap.vector(1, 42).unwrap();
            assert!(heap.store_element(roots[0], 0, fresh));
            assert!(heap.objects.dirty.is_empty());
            roots[1] = fresh;
            assert!(heap.store_element(roots[0], 0, 0));
            heap.collect(&mut roots, false).unwrap();
        }
        let owner = roots[0];
        let survivor = roots[1];
        roots[1] = 0;
        let fresh = heap.vector(1, 84).unwrap();
        let pair = heap.cons(12, 14).unwrap();
        assert!(heap.store_element(owner, 0, owner));
        assert!(heap.store_element(owner, 1, 12));
        assert!(!heap.store_element(owner, boundary + 2, fresh));
        assert!(heap.objects.dirty.is_empty());
        assert!(heap.store_element(owner, boundary - 1, survivor));
        assert!(heap.objects.dirty.contains(&(owner, 0)));
        assert!(heap.store_element(owner, boundary, fresh));
        assert!(heap.objects.dirty.contains(&(owner, 1)));
        assert!(heap.store_element(owner, boundary + 1, pair));
        for scanned in [2, 1, 0] {
            assert_eq!(
                heap.collect(&mut roots, false).unwrap().scanned_cards,
                scanned
            );
            assert_eq!(
                heap.element(heap.element(owner, boundary - 1).unwrap(), 0),
                Some(42)
            );
            assert_eq!(
                heap.element(heap.element(owner, boundary).unwrap(), 0),
                Some(84)
            );
            assert_eq!(
                heap.fields(heap.element(owner, boundary + 1).unwrap()),
                Some((12, 14))
            );
        }
    }

    #[test]
    fn fresh_growth_and_reuse_preserve_tagged_addresses() {
        let mut heap = ConsSpace::new(4);
        for count in [4096, 17, 8192] {
            let first = heap.vector(2, 0).unwrap();
            let hash = heap.identity_hash(first).unwrap();
            let mut last = 0;
            for i in 1..=count {
                last = heap.vector(1, i * 2).unwrap();
            }
            assert!(heap.store_element(first, 0, last));
            assert!(heap.store_element(first, 1, first));
            let mut roots = [first, first];
            for major in [false, false, true] {
                heap.collect(&mut roots, major).unwrap();
                assert_eq!(roots[0], roots[1]);
                assert_eq!(heap.identity_hash(roots[0]), Some(hash));
                assert_eq!(heap.element(roots[0], 1), Some(roots[0]));
                let child = heap.element(roots[0], 0).unwrap();
                assert_eq!(heap.element(child, 0), Some(count * 2));
                assert!(heap.objects.fresh.owners.is_empty());
                assert!(heap.objects.fresh.index.is_empty());
            }
        }
    }

    #[test]
    fn colliding_layouts_keep_exact_sizes_in_each_allocator() {
        use super::{FIRST_INSTANCE_LAYOUT, LocalObjects};
        let mut heap = crate::heap::ConsSpace::new(1024);
        let objects = &mut heap.objects;
        let a = FIRST_INSTANCE_LAYOUT;
        let b = a + objects.sizes.recent.len() as u32;
        let mut local = LocalObjects::default();
        objects.refill(&mut local);
        assert!(objects.instance(a, &[2, 4]).is_some());
        assert!(objects.instance_with_raw(b, &[2, 4], 1).is_some());
        assert!(local.instance(a, &[2, 4], 0).is_none());
        local.learn(objects, a);
        local.learn(objects, b);
        for _ in 0..2 {
            assert!(objects.instance(a, &[2]).is_none());
            assert!(objects.instance(b, &[2, 4]).is_none());
            assert!(local.instance(a, &[2, 4], 1).is_none());
            assert!(local.instance(b, &[2, 4], 0).is_none());
            assert!(local.instance(a, &[2, 4], 0).is_some());
            assert!(local.instance(b, &[2, 4], 1).is_some());
        }
        objects.adopt(&mut local);
    }

    #[test]
    fn ready_allocations_initialize_storage_and_arm_the_same_poll() {
        use super::{Block, FIRST_INSTANCE_LAYOUT, Objects};
        let mut objects = Objects::default();
        objects.configure_compiler();
        assert!(objects.ready_zero_string(3).is_none());
        let layout = FIRST_INSTANCE_LAYOUT;
        objects.instance(layout, &[2, 4, 6, 8]).unwrap();
        let bytes = size_of::<Block>();
        for len in [0usize, 1, 2, 3, 4, 5, 16, 17] {
            let blocks = 1 + len.div_ceil(4);
            let start = objects.eden.next;
            objects.eden.space[start..start + blocks].fill(Block([usize::MAX; 2]));
            objects.nursery_budget = objects.allocated + blocks * bytes;
            let (value, due) = objects.ready_zero_string(len).unwrap();
            assert!(due && objects.due());
            assert_eq!(objects.allocated, objects.nursery_budget);
            assert_eq!(objects.eden.next, start + blocks);
            assert!(objects.eden.contains(value));
            let words = &objects.eden.space[start..start + blocks];
            assert_eq!(words[0].0[1], len << 1);
            assert!(words[1..].iter().all(|block| block.0 == [0, 0]));
        }
        let start = objects.eden.next;
        objects.nursery_budget = objects.allocated + 3 * bytes + 1;
        let (value, due) = objects.ready_instance(layout, &[10, 12, 14, 16]).unwrap();
        assert!(!due && !objects.due());
        assert!(objects.eden.contains(value));
        assert_eq!(objects.allocated + 1, objects.nursery_budget);
        let words = &objects.eden.space[start..objects.eden.next];
        assert_eq!(words[0].0[1], 10);
        assert_eq!(words[1].0, [12, 14]);
        assert_eq!(words[2].0, [16, 0]);
    }

    #[test]
    fn stream_reservation_matches_the_separate_allocations() {
        use super::{Block, FIRST_INSTANCE_LAYOUT, Objects};
        let mut objects = Objects::default();
        objects.configure_compiler();
        let layout = FIRST_INSTANCE_LAYOUT;
        let nil = 0x1001;
        assert!(objects.ready_stream(layout, nil).is_none());
        let buffer = objects.filled_string(16, '\0').unwrap();
        let ordinary = objects.instance(layout, &[nil, 0, nil, nil, buffer, 0, 32, nil]).unwrap();
        let start = objects.eden.next;
        let bytes = size_of::<Block>();
        assert_eq!(start, 10);
        let before = objects.allocated;
        objects.eden.space[start..start + 10].fill(Block([usize::MAX; 2]));
        assert!(objects.ready_stream(layout + 1, nil).is_none());
        objects.nursery_budget = before + 5 * bytes;
        assert!(objects.ready_stream(layout, nil).is_none());
        assert_eq!((objects.allocated, objects.eden.next), (before, start));
        objects.nursery_budget = before + 10 * bytes;
        let (combined, due) = objects.ready_stream(layout, nil).unwrap();
        assert!(due && objects.eden.contains(combined));
        assert_eq!(objects.allocated, objects.nursery_budget);
        assert_eq!(combined, ordinary + 10 * bytes);
        assert_eq!(objects.eden.next, start + 10);
        for i in 0..10 {
            let mut expected = objects.eden.space[i].0;
            if i == 7 {
                expected[1] = buffer + 10 * bytes;
            }
            assert_eq!(objects.eden.space[start + i].0, expected);
        }
    }

    #[test]
    fn short_instance_constructors_match_the_general_allocator() {
        use super::{Block, FIRST_INSTANCE_LAYOUT, Objects};
        let mut objects = Objects::default();
        objects.configure_compiler();
        for len in 1..=9 {
            let layout = FIRST_INSTANCE_LAYOUT + len as u32;
            let slots = &[2, 4, 6, 8, 10, 12, 14, 16, 18][..len];
            let first = objects.eden.next;
            objects.instance(layout, slots).unwrap();
            let start = objects.eden.next;
            let blocks = start - first;
            objects.eden.space[start..start + blocks].fill(Block([usize::MAX; 2]));
            objects.nursery_budget = objects.allocated + blocks * size_of::<Block>();
            let (value, due) = objects.ready_instance(layout, slots).unwrap();
            assert!(due && objects.eden.contains(value));
            assert_eq!(objects.allocated, objects.nursery_budget);
            assert_eq!(objects.eden.next, start + blocks);
            for i in 0..blocks {
                assert_eq!(objects.eden.space[start + i].0, objects.eden.space[first + i].0);
            }
        }
    }

    #[test]
    fn copied_strings_clear_unused_character_lanes() {
        use super::{Block, FIRST_INSTANCE_LAYOUT, Objects};
        let mut objects = Objects::default();
        objects.configure_compiler();
        assert!(objects.ready_string_copy(&[65]).is_none());
        objects.instance(FIRST_INSTANCE_LAYOUT, &[2, 4, 6, 8]).unwrap();
        for len in [0usize, 1, 2, 3, 4, 5, 63, 64] {
            let start = objects.eden.next;
            let blocks = 1 + len.div_ceil(4);
            objects.eden.space[start..start + blocks].fill(Block([usize::MAX; 2]));
            let (value, _) = objects.ready_string_copy(&[0x03bb; 64][..len]).unwrap();
            assert!(objects.eden.contains(value));
            assert_eq!(objects.eden.next, start + blocks);
            let payload = &objects.eden.space[start + 1..start + blocks];
            for (i, lane) in payload.iter().flat_map(|b| b.0).flat_map(usize::to_ne_bytes)
                .collect::<Vec<_>>().chunks_exact(4).enumerate()
            {
                let expected: u32 = if i < len { 0x03bb } else { 0 };
                assert_eq!(lane, expected.to_ne_bytes());
            }
        }
        assert!(objects.ready_string_copy(&[65; 65]).is_none());
    }

    #[test]
    fn ready_allocation_misses_leave_the_nursery_unchanged() {
        use super::{EDEN_OBJECT_BLOCKS, FIRST_INSTANCE_LAYOUT, Objects};
        let mut objects = Objects::default();
        objects.configure_compiler();
        let a = FIRST_INSTANCE_LAYOUT;
        let b = a + objects.sizes.recent.len() as u32;
        objects.instance(a, &[2, 4]).unwrap();
        objects.instance_with_raw(b, &[2, 4], 1).unwrap();
        let before = (objects.eden.next, objects.allocated);
        assert!(objects.ready_instance(a, &[2, 4]).is_none());
        assert!(objects.ready_instance(b, &[2, 4]).is_none());
        assert!(objects.ready_zero_string(4 * (EDEN_OBJECT_BLOCKS - 1) + 1).is_none());
        assert_eq!(before, (objects.eden.next, objects.allocated));
        objects.instance(a, &[2, 4]).unwrap();
        let before = (objects.eden.next, objects.allocated);
        assert!(objects.ready_instance(a, &[2]).is_none());
        assert_eq!(before, (objects.eden.next, objects.allocated));
        objects.allocated = usize::MAX;
        assert!(objects.ready_zero_string(1).is_none());
        assert!(objects.ready_instance(a, &[2, 4]).is_none());
        assert_eq!(before.0, objects.eden.next);
        objects.allocated = before.1;
        objects.eden.next = objects.eden.space.len();
        assert!(objects.ready_zero_string(1).is_none());
        assert!(objects.ready_instance(a, &[2, 4]).is_none());
        assert_eq!(before.1, objects.allocated);
        assert_eq!(objects.eden.next, objects.eden.space.len());
    }

    #[test]
    fn printed_digits_match_packed_strings_in_reused_storage() {
        use super::{Block, Objects, PackedString, Results};
        let mut objects = Objects::default();
        objects.eden.ensure(256);
        objects.eden.space.fill(Block([usize::MAX; 2]));
        let digits = "1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ".repeat(2);
        for len in [1, 2, 3, 4, 5, 7, 8, 9, 19, 20, 63, 64, 65] {
            let text = &digits[..len];
            let expected = PackedString::new(text).unwrap();
            let start = objects.eden.next;
            let word = objects.digits(text.as_bytes()).unwrap();
            assert!(objects.eden.contains(word));
            let stored = &objects.eden.space[start..objects.eden.next];
            assert_eq!(stored.len(), expected.0.len());
            for (a, b) in stored.iter().zip(expected.0.iter()) {
                assert_eq!(a.0, b.0);
            }
            assert_eq!(objects.text(word).as_deref(), Some(text));
        }
    }

    #[test]
    fn printed_digits_respect_heap_limit_and_survive_boxed_fallback() {
        use super::{Block, Results};
        let mut heap = ConsSpace::new(4);
        let objects = &mut heap.objects;
        objects.eden.ensure(2);
        objects.over_limit = true;
        assert_eq!(objects.digits(b"42"), None);
        assert!(objects.limit_grace);
        assert_eq!((objects.eden.next, objects.allocated), (0, 0));
        let mut roots = [
            objects.digits(b"42").unwrap(),
            objects.digits(b"42").unwrap(),
        ];
        assert!(objects.eden.contains(roots[0]));
        assert!(!objects.eden.contains(roots[1]));
        assert_eq!(objects.allocated, 4 * size_of::<Block>());
        for major in [false, true] {
            heap.collect(&mut roots, major).unwrap();
            assert_ne!(roots[0], roots[1]);
            for &word in &roots {
                assert_eq!(heap.objects.text(word).as_deref(), Some("42"));
            }
        }
    }

    #[test]
    fn printed_digits_use_the_thread_buffer_or_retry_without_consuming_it() {
        use super::{LocalObjects, Results};
        let mut heap = ConsSpace::new(16);
        let mut local = LocalObjects::default();
        assert_eq!(local.digits(b"123"), None);
        heap.objects.refill(&mut local);
        let before = local.tlab;
        assert_eq!(local.digits(&vec![b'1'; before.1 - before.0]), None);
        assert_eq!(local.tlab, before);
        let mut roots = [local.digits(b"-12345").unwrap()];
        assert!(heap.objects.eden.contains(roots[0]));
        heap.objects.adopt(&mut local);
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(heap.objects.text(roots[0]).as_deref(), Some("-12345"));
    }

    #[test]
    fn instance_initializes_reused_blocks_including_padding() {
        use super::{Block, FIRST_INSTANCE_LAYOUT, Place, instance_count, place_instance};
        struct Reused;
        impl Place for Reused {
            fn place(&mut self, blocks: usize, _: u32, fill: impl FnOnce(&mut [Block])) -> Option<usize> {
                let mut storage = vec![Block([usize::MAX; 2]); blocks];
                fill(&mut storage);
                assert!(storage.iter().all(|b| !b.0.contains(&usize::MAX)));
                Some(storage.last()?.0[1])
            }
        }
        for n in 0..=4 {
            let layout = FIRST_INSTANCE_LAYOUT;
            let count = instance_count(layout, n, 0).unwrap();
            let last = place_instance(&mut Reused, layout, count, &vec![42; n]);
            assert_eq!(last, Some(if n % 2 == 0 { 0 } else { 42 }));
        }
    }

    #[test]
    fn trace_only_tagged_prefix_of_mixed_instances() {
        use super::{FIRST_INSTANCE_LAYOUT, Object};
        let mut heap = crate::heap::ConsSpace::new(16);
        let layout = FIRST_INSTANCE_LAYOUT;
        let ptr = heap.cons(42, 84).unwrap();
        // Identical bits in a traced slot and a raw double. Only one moves.
        let nan = 0x7ff8_0000_0000_0007;
        let mut roots = [heap.objects.instance_with_raw(layout, &[ptr, ptr, nan], 2).unwrap()];
        assert!(heap.objects.instance_with_raw(layout, &[ptr, ptr, nan], 1).is_none());
        assert!(heap.objects.instance_with_raw(layout + 1, &[ptr], 2).is_none());
        assert!(heap.objects.instance_with_raw(layout + 1, &[ptr], 1).is_some());
        assert!(!heap.store_slot(roots[0], 1, 0));
        for major in [false, true] {
            heap.collect(&mut roots, major).unwrap();
            let child = heap.slot(roots[0], 0).unwrap();
            assert_ne!(child, ptr);
            assert_eq!(heap.fields(child), Some((42, 84)));
            assert_eq!(heap.slot(roots[0], 1), None);
            let Object::Slots(s) = heap.objects.get(roots[0]).unwrap() else {
                panic!()
            };
            assert_eq!(s[1].0, [ptr, nan]);
        }
        let young = heap.cons(6, 8).unwrap();
        assert!(heap.store_slot(roots[0], 0, young));
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(heap.fields(heap.slot(roots[0], 0).unwrap()), Some((6, 8)));
    }

    #[test]
    fn aligned_addresses_mix_bucket_and_control_bits() {
        use std::hash::BuildHasher;

        let mut map = super::AddressMap::default();
        for stride in [16, 64, 4096] {
            let mut buckets = [false; 256];
            let mut controls = [false; 128];
            for i in 0..4096 {
                let address = 0x1000_0000 + i * stride + super::HEAP_TAG as usize;
                let hash = map.hasher().hash_one(address);
                buckets[hash as u8 as usize] = true;
                controls[(hash >> 57) as usize] = true;
                map.insert(address, i);
            }
            assert!(buckets.into_iter().all(|seen| seen));
            assert!(controls.into_iter().all(|seen| seen));
            for (address, &index) in &map {
                assert_eq!(map.get(address), Some(&index));
            }
            map.clear();
        }
    }

    #[test]
    fn program_doubles_use_eden_without_delaying_other_collections() {
        let mut heap = ConsSpace::new(16);
        let half = heap.objects.eden_capacity() / 2;
        for _ in 1..half {
            heap.objects.double(0).unwrap();
        }
        assert!(!heap.objects.due());
        heap.objects.double(0).unwrap();
        assert!(heap.objects.due());
        heap.collect(&mut [], false).unwrap();
        assert_eq!(heap.objects.eden_double_bytes, 0);
        assert!(!heap.objects.due());

        heap.objects.double(0).unwrap();
        heap.objects.allocated += super::BUDGET;
        assert!(heap.objects.due());
        heap.objects.allocated -= super::BUDGET;
        heap.objects.promoted = heap.objects.promotion_budget();
        assert!(heap.objects.due());
    }

    #[test]
    fn compiler_nursery_respects_small_and_unknown_limits() {
        use super::{LARGE_NURSERY, MEDIUM_NURSERY, SMALL_NURSERY, nursery_budget};
        assert_eq!(nursery_budget(0), SMALL_NURSERY);
        assert_eq!(nursery_budget(256 << 20), SMALL_NURSERY);
        assert_eq!(nursery_budget(30 * MEDIUM_NURSERY - 1), SMALL_NURSERY);
        assert_eq!(nursery_budget(30 * MEDIUM_NURSERY), MEDIUM_NURSERY);
        assert_eq!(nursery_budget(30 * LARGE_NURSERY - 1), MEDIUM_NURSERY);
        assert_eq!(nursery_budget(30 * LARGE_NURSERY), LARGE_NURSERY);
        assert_eq!(nursery_budget(usize::MAX), LARGE_NURSERY);
    }

    #[test]
    fn compiler_separates_allocation_from_promotion_pressure() {
        let mut objects = super::Objects::default();
        objects.configure_compiler();
        objects.allocated = objects.nursery_budget - 1;
        assert!(!objects.due());
        objects.allocated += 1;
        assert!(objects.due());
        assert!(!objects.major_due());
        objects.allocated = 0;
        for live in [0, 64 << 20, 256 << 20, 0] {
            objects.sweep(&Default::default(), live, false);
            let limit = live.clamp(super::MIN_PROMOTION, super::MAX_PROMOTION);
            objects.account_promoted_conses(limit / super::super::STRIDE - 1, false);
            assert!(!objects.due());
            objects.account_promoted_conses(1, false);
            assert!(objects.major_due());
        }
    }

    #[test]
    fn compiler_sweeps_at_next_collection_without_aging_new_survivors_twice() {
        let mut heap = ConsSpace::new(16);
        heap.objects.configure_compiler();
        let mut roots = [heap.cons(2, 4).unwrap(), heap.nil()];
        heap.collect(&mut roots, false).unwrap();
        heap.objects.compiler_promotion_budget = Some(super::super::STRIDE);
        roots[1] = heap.cons(6, 8).unwrap();
        let report = heap.collect(&mut roots, false).unwrap();
        assert_eq!((report.promoted, report.copied), (1, 1));
        assert!(heap.objects.major_due());
        assert!(!heap.objects.due());

        // The transient pair dies between polls. Only the old pair is
        // rooted when fresh variable-sized allocations fill the nursery.
        let transient = roots[1];
        roots[1] = heap.nil();
        heap.objects.allocated = heap.objects.nursery_budget;
        assert!(heap.objects.due());
        let report = heap.collect(&mut roots, false).unwrap();
        assert!(!heap.objects.major_due());
        assert_eq!(report.promoted, 0);
        assert_eq!(heap.fields(roots[0]), Some((2, 4)));
        assert_eq!(heap.fields(transient), None);
    }

    #[test]
    fn symbol_traces_strings_and_preserves_raw_linkage() {
        let mut heap = ConsSpace::new(4);
        let raw = heap.cons(2, 4).unwrap();
        let name = heap.string("name").unwrap();
        let home = heap.string("home").unwrap();
        let mut roots = [heap.objects.symbol(raw, name, home, heap.nil()).unwrap()];
        let hash = heap.identity_hash(roots[0]).unwrap();
        for pass in 0..3 {
            let report = heap.collect(&mut roots, pass == 2).unwrap();
            assert_eq!(report.copied + report.promoted, 0);
            assert_eq!(report.symbol_moves, usize::from(pass < 2));
            let sym = roots[0];
            assert_eq!(heap.identity_hash(sym), Some(hash));
            assert_eq!(heap.element(sym, 0), None);
            assert!(!heap.store_element(sym, 0, raw));
            let Object::Slots(words) = heap.objects.get(sym).unwrap() else {
                panic!()
            };
            assert_eq!(words[0].0[1], raw);
            assert_eq!(heap.string_value(words[1].0[0]).as_deref(), Some("name"));
            assert_eq!(heap.string_value(words[1].0[1]).as_deref(), Some("home"));
        }
        assert_eq!(heap.objects.symbol_plist(roots[0]), Some(heap.nil()));
        // Test each barrier alone so a dirty value slot cannot mask
        // a missing barrier on the adjacent property list.
        let tail = heap.cons(8, heap.nil()).unwrap();
        let plist = heap.cons(2, tail).unwrap();
        assert!(heap.store_symbol_plist(roots[0], plist));
        for cards in [1, 1, 0] {
            let report = heap.collect(&mut roots, false).unwrap();
            assert_eq!(report.scanned_cards, cards);
            let moved = heap.objects.symbol_plist(roots[0]).unwrap();
            assert_ne!(moved, plist);
            let (key, rest) = heap.fields(moved).unwrap();
            assert_eq!(key, 2);
            assert_eq!(heap.fields(rest), Some((8, heap.nil())));
        }
        let young = heap.cons(6, 8).unwrap();
        assert!(heap.store_symbol_value(roots[0], young));
        assert!(!heap.store_element(roots[0], 2, raw));
        for cards in [1, 1, 0] {
            let report = heap.collect(&mut roots, false).unwrap();
            assert_eq!(report.scanned_cards, cards);
            let value = heap.objects.symbol_value(roots[0]).unwrap();
            assert_ne!(value, young);
            assert_eq!(heap.fields(value), Some((6, 8)));
        }
        let pair = heap.objects.symbol_value(roots[0]).unwrap();
        heap.collect(&mut [], true).unwrap();
        assert!(heap.objects.get(roots[0]).is_none());
        assert!(heap.fields(pair).is_none());
    }

    #[test]
    fn identity_hash_requires_a_closure_owned_by_this_heap() {
        let mut heap = ConsSpace::new(16);
        let mut other = ConsSpace::new(16);
        let foreign = other.objects.closure(1, 2, 3, 4).unwrap();
        assert_eq!(heap.identity_hash(foreign), None);
        let local = heap.objects.closure(1, 2, 3, 4).unwrap();
        assert!(heap.identity_hash(local).is_some());
        heap.collect(&mut [], true).unwrap();
        assert_eq!(heap.identity_hash(local), None);
    }

    #[test]
    fn closure_reuse_resets_forwarding_and_identity() {
        let mut heap = ConsSpace::new(16);
        let first = heap.objects.closure(1, 2, 3, 4).unwrap();
        let dead = heap.objects.closure(5, 6, 7, 8).unwrap();
        let hash = heap.identity_hash(first).unwrap();
        let dead_hash = heap.identity_hash(dead).unwrap();
        let mut roots = [first, first, heap.vector(1, 0).unwrap()];
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(roots[0], roots[1]);
        assert_ne!(roots[0], first);
        assert_eq!(heap.identity_hash(roots[0]), Some(hash));
        // Eden is reset: new closures reuse the addresses, never the hashes.
        let next = heap.objects.closure(9, 10, 11, 12).unwrap();
        assert_eq!(next, first);
        assert_ne!(heap.identity_hash(next), Some(hash));
        let reused = heap.objects.closure(13, 14, 15, 16).unwrap();
        assert_eq!(reused, dead);
        assert_ne!(heap.identity_hash(reused), Some(dead_hash));
        roots[1] = next;
        heap.collect(&mut roots, false).unwrap();
        assert_eq!(heap.objects.read(roots[0], 0), Some(2));
        assert_eq!(heap.objects.read(roots[1], 0), Some(10));
        let env = heap.cons(22, 24).unwrap();
        let young = heap.objects.closure(17, env, 19, 20).unwrap();
        assert!(heap.store_element(roots[2], 0, young));
        for major in [false, false, true] {
            heap.collect(&mut roots, major).unwrap();
            let closure = heap.element(roots[2], 0).unwrap();
            assert_eq!(
                heap.fields(heap.objects.read(closure, 0).unwrap()),
                Some((22, 24))
            );
        }
    }

    #[test]
    fn closure_traces_only_the_environment() {
        let mut heap = ConsSpace::new(4);
        let raw = heap.cons(2, 4).unwrap();
        let env = heap.cons(6, 8).unwrap();
        // Make every opaque field look exactly like a live nursery pointer.
        let mut roots = [heap.objects.closure(raw, env, raw, raw).unwrap()];
        assert_eq!(heap.objects.closure_body(roots[0]), Some(raw));
        for pass in 0..3 {
            let report = heap.collect(&mut roots, pass == 2).unwrap();
            assert_eq!(report.copied + report.promoted, usize::from(pass < 2));
            let Object::Slots(words) = heap.objects.get(roots[0]).unwrap() else {
                panic!()
            };
            assert_eq!(heap.objects.closure_body(roots[0]), Some(raw));
            assert_eq!([words[0].0[1], words[1].0[1], words[2].0[0]], [raw; 3]);
            assert_eq!(heap.fields(words[1].0[0]), Some((6, 8)));
        }
    }

    #[test]
    fn complex_parts_move_with_an_immutable_box() {
        let mut heap = ConsSpace::new(4);
        let a = heap.objects.double(0x8000000000000000).unwrap();
        let b = heap.objects.double(0x7ff0000000000011).unwrap();
        let mut roots = [heap.objects.complex(a, b).unwrap()];
        let mut previous = [a, b];
        let expected = unsafe { crate::data::complex_key(roots[0]) }.unwrap();
        let hash = heap.identity_hash(roots[0]).unwrap();
        for pass in 0..3 {
            let prior = roots[0];
            heap.collect(&mut roots, pass == 2).unwrap();
            if pass < 2 {
                assert_ne!(roots[0], prior);
            }
            assert_eq!(heap.identity_hash(roots[0]), Some(hash));
            let fields: Vec<_> = heap.objects.view(roots[0]).unwrap().fields().collect();
            assert_eq!(fields.len(), 2);
            // Older allocations can be reused after a collection. Compare
            // only against the source of this particular evacuation.
            if pass < 2 {
                assert_ne!(fields[0], previous[0]);
                assert_ne!(fields[1], previous[1]);
            } else {
                assert_eq!(fields, previous);
            }
            previous.copy_from_slice(&fields);
            assert!(fields.iter().all(|&v| heap.objects.owns(v)));
            assert!(unsafe { crate::data::complex_key(roots[0]) } == Some(expected.clone()));
            assert_eq!(heap.element(roots[0], 0), None);
            assert!(!heap.store_element(roots[0], 1, 0));
        }
    }

    #[test]
    fn computed_fixnum_ratio_is_counted_and_collectible() {
        use crate::bignum::{Int, Rat};
        let mut heap = ConsSpace::new(4);
        let r = Rat::new(Int::from_i128(-5), Int::from_i128(7)).unwrap();
        let before = heap.allocated_bytes();
        let mut roots = [crate::data::rational_value(&mut heap.objects, None, &r).unwrap()];
        assert_eq!(heap.allocated_bytes() - before, 2 * size_of::<super::Block>());
        for _ in 0..2 {
            let old = roots[0];
            heap.collect(&mut roots, false).unwrap();
            assert_ne!(roots[0], old);
            assert_eq!(unsafe { crate::data::exact(roots[0]) }, Some(r.clone()));
        }
        heap.collect(&mut [], true).unwrap();
        assert!(!heap.objects.owns(roots[0]));
    }

    /// A ratio traces its bignum components. The bignum payload is a
    /// leaf, so limb words that look like tagged pointers are never roots.
    #[test]
    fn bignum_ratio_survives_moving_collections() {
        use crate::bignum::{Int, Rat};
        let mut heap = super::super::ConsSpace::new(0);
        let num = Int::new(true, vec![0x7, 0x17, 1]);
        let den = Int::new(false, vec![0x2_0000_0001, 0x5]);
        let value = Rat::new(num, den).unwrap();
        let mut numbers = crate::data::Numbers::default();
        let ratio = crate::data::rational_value(&mut heap.objects, Some(&mut numbers), &value);
        let mut roots = [ratio.unwrap()];
        for pass in 0..3 {
            let prior = roots[0];
            heap.collect(&mut roots, pass == 2).unwrap();
            if pass < 2 {
                assert_ne!(roots[0], prior);
            }
            assert_eq!(unsafe { crate::data::exact(roots[0]) }, Some(value.clone()));
            assert!(unsafe { crate::data::boxed_exact(roots[0]) });
            assert_eq!(heap.element(roots[0], 0), None);
        }
        let fixnum = crate::data::integer_value(&mut heap.objects, &Int::from_i128((1 << 62) - 1));
        assert_eq!(fixnum, Some(((1usize << 62) - 1) << 1));
        let big = crate::data::integer_value(&mut heap.objects, &Int::from_i128(1 << 62)).unwrap();
        assert_eq!(unsafe { crate::data::integer(big) }, Some(Int::from_i128(1 << 62)));
    }

    #[test]
    fn doubles_fill_eden_then_box_without_moving_the_buffer() {
        let mut heap = ConsSpace::new(4);
        let eden = &mut heap.objects.eden;
        assert!(eden.space.is_empty());
        eden.ensure(1);
        let base = eden.base();
        let bits = [0x8000_0000_0000_0000, 0x7ff8_0000_0000_0123];
        let mut roots = bits.map(|word| heap.objects.double(word).unwrap());
        assert!(heap.objects.eden.contains(roots[0]));
        assert!(!heap.objects.eden.contains(roots[1]));
        assert_eq!(heap.objects.eden.base(), base);
        assert_eq!(heap.objects.eden.next, 1);
        assert_eq!(heap.objects.allocated, 32);
        heap.collect(&mut roots, false).unwrap();
        for (root, word) in roots.into_iter().zip(bits) {
            assert_eq!(unsafe { crate::data::double_bits(root) }, Some(word));
        }
        assert_eq!(heap.objects.double(0).unwrap(), base + super::HEAP_TAG as usize);
    }

    #[test]
    fn double_payload_is_not_a_root() {
        let mut heap = ConsSpace::new(4);
        let dead = heap.cons(10, 12).unwrap();
        let mut roots = [heap.objects.double(dead as u64).unwrap()];
        let hash = heap.identity_hash(roots[0]).unwrap();
        for pass in 0..3 {
            let prior = roots[0];
            let report = heap.collect(&mut roots, pass == 2).unwrap();
            assert_eq!(report.copied + report.promoted, 0);
            if pass < 2 {
                assert_ne!(prior, roots[0]);
            }
            assert_eq!(heap.identity_hash(roots[0]), Some(hash));
            assert_eq!(
                unsafe { crate::data::double_bits(roots[0]) },
                Some(dead as u64)
            );
            assert!(!heap.store_element(roots[0], 0, 2));
        }
        heap.collect(&mut [], true).unwrap();
        assert_eq!(heap.identity_hash(roots[0]), None);
    }

    #[test]
    fn zero_packed_vectors_clear_reused_storage_and_large_buffers() {
        use super::{Block, EDEN_OBJECT_BLOCKS, Objects, View};
        let mut objects = Objects::default();
        objects.octets(1, 42).unwrap();
        for width in [1usize, 8, 16] {
            let limit = (EDEN_OBJECT_BLOCKS - 1) * 128 / width;
            for len in [0, 1, 7, 8, 9, 63, 64, 65, limit, limit + 1] {
                let blocks = 1 + (len * width).div_ceil(128);
                let start = objects.eden.next;
                objects.eden.space[start..start + blocks].fill(Block([usize::MAX; 2]));
                let before = objects.allocated;
                let value = match width {
                    1 => objects.bits(len, false),
                    8 => objects.octets(len, 0),
                    _ => objects.u16s(len, 0),
                }
                .unwrap();
                assert_eq!(objects.eden.contains(value), len <= limit);
                assert_eq!(objects.allocated - before, blocks * size_of::<Block>());
                let View::PackedVector(words) = objects.view(value).unwrap() else {
                    panic!()
                };
                assert_eq!(words.len(), blocks);
                assert_eq!(words[0].0[1], len << 1);
                assert!(words[1..].iter().all(|block| block.0 == [0, 0]));
            }
        }
    }

    #[test]
    fn packed_payloads_are_never_traced_or_rewritten() {
        for width in [1, 8, 16] {
            let mut heap = ConsSpace::new(4);
            let mut roots = [match width {
                1 => heap.objects.bits(129, true),
                8 => heap.objects.octets(17, 0xff),
                _ => heap.objects.u16s(9, 0xffff),
            }
            .unwrap()];
            let hash = heap.identity_hash(roots[0]).unwrap();
            let dead = heap.cons(10, 12).unwrap();
            // Small objects start in eden, with no owner of their own.
            let mut young = heap.objects.eden.object(roots[0]).unwrap();
            let Object::PackedVector(words) = &mut young else {
                panic!()
            };
            assert_eq!(words.len(), 3);
            words[1].0[0] = dead;
            for pass in 0..3 {
                let report = heap.collect(&mut roots, pass == 2).unwrap();
                assert_eq!(report.vector_moves, usize::from(pass != 2));
                assert_eq!(report.copied + report.promoted, 0);
                assert_eq!(heap.identity_hash(roots[0]), Some(hash));
                let super::View::PackedVector(data) = heap.objects.view(roots[0]).unwrap() else {
                    panic!()
                };
                assert_eq!(data[1].0, [dead, usize::MAX]);
                // Only the first lane of the final word survives.
                let mut bytes = [0; 8];
                bytes[0] = if width == 1 { 1 } else { 255 };
                if width == 16 {
                    bytes[1] = 255;
                }
                let first = usize::from_ne_bytes(bytes);
                assert_eq!(data[2].0, [first, 0]);
                assert!(!heap.store_element(roots[0], 0, 2));
            }
            heap.collect(&mut [], true).unwrap();
            assert_eq!(heap.identity_hash(roots[0]), None);
        }
    }
}
