// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Generational cons spans and variable-sized objects. Keep all managed references
//! as tagged words and pass writable roots at every collection.
mod grove;
mod paused;
mod parallel;
pub(crate) use parallel::{ConsView, PublishedHeap};
mod retention;
#[cfg(any(target_family = "wasm", target_os = "linux", target_os = "android", all(target_os = "macos", target_arch = "aarch64"), all(windows, target_arch = "x86_64")))]
pub(crate) mod image;
pub(crate) mod objects;
pub use objects::prefer_small_nursery;
pub(crate) mod storage;
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use crate::abi::{ALIGNMENT, CHARACTER_TAG, HEAP_TAG, INSTANCE_TAG, LIST_TAG, TAG_MASK};
use std::sync::atomic::{AtomicU8, AtomicUsize, Ordering};

// Keep the native and mapped two-word layout. Mutators access one
// atomic word at a time. Only a stopped collector or image loader gets
// exclusive access to the underlying words.
#[derive(Default)]
#[repr(C, align(16))]
struct Pair(AtomicUsize, AtomicUsize);

impl Pair {
    fn new(car: usize, cdr: usize) -> Self {
        Self(AtomicUsize::new(car), AtomicUsize::new(cdr))
    }

    fn field(&self, cdr: bool) -> &AtomicUsize {
        if cdr { &self.1 } else { &self.0 }
    }

    fn words(&self) -> (usize, usize) {
        (self.0.load(Ordering::Relaxed), self.1.load(Ordering::Relaxed))
    }
}

impl Clone for Pair {
    fn clone(&self) -> Self {
        let (a, d) = self.words();
        Self::new(a, d)
    }
}

const STRIDE: usize = size_of::<Pair>();
const PER_CARD: usize = 512 / STRIDE;
const _: () = assert!(STRIDE == ALIGNMENT as usize);

fn semispace(capacity: usize) -> Vec<Pair> {
    // Let the allocator use demand-zero pages for unused nursery space.
    // SAFETY: Pair contains only two usize words. All-zero bits represent
    // Pair(0, 0), and no cell is live until allocation writes both fields.
    unsafe { Box::<[Pair]>::new_zeroed_slice(capacity).assume_init().into_vec() }
}

fn word(pair: &Pair) -> usize {
    std::ptr::from_ref(pair).expose_provenance() + LIST_TAG as usize
}
fn index(span: &[Pair], v: usize) -> Option<usize> {
    let delta = v.checked_sub(span.as_ptr().addr() + LIST_TAG as usize)?;
    (delta.is_multiple_of(STRIDE) && delta / STRIDE < span.len()).then_some(delta / STRIDE)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Collection {
    pub copied: usize,
    pub promoted: usize,
    pub scanned_cards: usize,
    pub string_moves: usize,
    pub instance_moves: usize,
    pub closure_moves: usize,
    pub vector_moves: usize,
    pub symbol_moves: usize,
}

impl Collection {
    pub fn moved(&self) -> usize {
        self.copied
            + self.promoted
            + self.string_moves
            + self.instance_moves
            + self.closure_moves
            + self.vector_moves
            + self.symbol_moves
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PromotionFailure;

/// Identity hashes, sharded by address so threads hashing different
/// objects take different locks. Readers share a shard's read lock; the
/// first hash of an object takes its write lock. The collector, which
/// runs with every other thread stopped, uses `get_mut` and no locks.
#[derive(Default)]
struct Identity {
    saved: Option<Box<SavedHashes>>,
    shards: [std::sync::RwLock<Shard>; 16],
    serial: std::sync::atomic::AtomicU32,
}

#[derive(Default)]
struct Shard {
    map: objects::AddressMap<u32>,
    // Hashed since the last collection, not yet classified young or old.
    pending: Vec<usize>,
}

// Map a block start to its rank in a file-ordered table. Callers
// validate the low tag and liveness against the selected entry.
#[derive(Default)]
struct BlockRanks(Vec<[u64; 2]>);

impl BlockRanks {
    fn append(&mut self, offset: usize, rank: usize) {
        let block = offset / STRIDE;
        let group = block / 64;
        if group >= self.0.len() {
            self.0.resize(group + 1, [0, rank as u64]);
        }
        self.0[group][0] |= 1 << (block % 64);
    }

    fn lookup(rows: &[[u64; 2]], offset: usize) -> Option<usize> {
        let block = offset / STRIDE;
        let &[bits, start] = rows.get(block / 64)?;
        let mark = 1u64 << (block % 64);
        if bits & mark == 0 {
            return None;
        }
        (start as usize).checked_add((bits & (mark - 1)).count_ones() as usize)
    }
}

// A saved hash is keyed by byte offset, independent of where the heap
// landed. Each mask ranks the hashed blocks in one KiB. The record
// itself checks the tag. Cleared entries retain their rank after sweep.
struct SavedHashes {
    base: usize,
    groups: storage::Storage<[u64; 2]>,
    entries: HashRows,
}

// Large standalone images with 32-bit offsets keep each identity in a
// single word. Wide images keep separate words for the offset and hash.
struct HashRows {
    words: storage::Storage<usize>,
    width: usize,
}

impl HashRows {
    fn unpack(row: &[usize]) -> (usize, usize) {
        match row {
            &[both] => (both & u32::MAX as usize, both >> 32),
            &[key, hash] => (key, hash),
            _ => unreachable!(),
        }
    }

    fn iter(&self) -> impl DoubleEndedIterator<Item = (usize, usize)> + ExactSizeIterator + '_ {
        self.words.chunks_exact(self.width).map(Self::unpack)
    }

    fn clear(row: &mut [usize]) {
        if row.len() == 1 {
            row[0] &= u32::MAX as usize;
        } else {
            row[1] = 0;
        }
    }
}

impl SavedHashes {
    fn lookup(&self, key: usize) -> Option<(usize, u32)> {
        let offset = key.wrapping_sub(self.base);
        let i = BlockRanks::lookup(&self.groups, offset)?;
        let width = self.entries.width;
        let at = i.checked_mul(width)?;
        let row = self.entries.words.get(at..)?.get(..width)?;
        let (key, hash) = HashRows::unpack(row);
        (key == offset && hash != 0).then_some((i, hash as u32))
    }
}

impl Identity {
    fn shard(v: usize) -> usize {
        (v >> 4) % 16
    }

    fn get(&self, v: usize) -> Option<u32> {
        if let Some(saved) = &self.saved
            && let Some((_, hash)) = saved.lookup(v)
        {
            return Some(hash);
        }
        self.shards[Self::shard(v)].read().unwrap().map.get(&v).copied()
    }

    fn assign(&self, v: usize) -> u32 {
        if let Some(hash) = self.get(v) {
            return hash;
        }
        let mut shard = self.shards[Self::shard(v)].write().unwrap();
        if let Some(&hash) = shard.map.get(&v) {
            return hash;
        }
        let serial = self
            .serial
            .fetch_add(1, Ordering::Relaxed)
            .wrapping_add(1)
            .max(1);
        let hash = serial.wrapping_mul(0x9e3779b9);
        shard.map.insert(v, hash);
        shard.pending.push(v);
        hash
    }

    fn map_mut(&mut self, v: usize) -> &mut objects::AddressMap<u32> {
        &mut self.shards[Self::shard(v)].get_mut().unwrap().map
    }

    fn remove(&mut self, v: usize) -> Option<u32> {
        if let Some(saved) = &mut self.saved
            && let Some((i, hash)) = saved.lookup(v)
        {
            let width = saved.entries.width;
            HashRows::clear(&mut saved.entries.words[i * width..(i + 1) * width]);
            return Some(hash);
        }
        self.map_mut(v).remove(&v)
    }

    fn insert(&mut self, v: usize, hash: u32) {
        self.map_mut(v).insert(v, hash);
    }

    fn take_pending(&mut self) -> Vec<usize> {
        self.shards
            .iter_mut()
            .flat_map(|s| std::mem::take(&mut s.get_mut().unwrap().pending))
            .collect()
    }

    fn serial(&self) -> u32 {
        self.serial.load(Ordering::Relaxed)
    }

    fn set_serial(&mut self, serial: u32) {
        *self.serial.get_mut() = serial;
    }
}

pub struct ConsSpace {
    rassoc_key: std::sync::Arc<AtomicUsize>,
    rassoc_ascii: u128,
    pub(crate) objects: objects::Objects,
    grove: Option<grove::Collector>,
    nil: storage::Storage<Pair>,
    young: Vec<Pair>,
    spare: Vec<Pair>,
    next: usize,
    // Survivors occupy the first part of the nursery, before fresh cells.
    survivors: usize,
    old: Vec<Pair>,
    // Mapped cells precede promoted cells in the logical index. Only the
    // used prefix has cards and occupancy bits. Never grow old past its
    // reserved capacity, since that would move live tagged addresses.
    mapped: storage::Storage<Pair>,
    occupied: Vec<bool>,
    free: Vec<usize>,
    cards: Vec<AtomicU8>,
    // The address selects a bucket only. The assigned identity moves with
    // the object and is the only hash persisted in an image.
    // Identity hashes. Readers on any thread share the read lock; the
    // first hash of an object takes the write lock. The collector, which
    // runs with every other thread stopped, uses `get_mut`.
    identity: Identity,
    // A lone mutator can reuse the final hash of a symbol without
    // locking its identity shard. These addresses are never roots.
    symbol_hashes: [(usize, usize); 32],
    // Weak keys in from-space. Track each on first assignment only.
    // Old, mapped and pinned keys stay in the main table across minors.
    young_hashes: Vec<usize>,
    // Neither the Lisp token nor its referent keeps the other alive.
    weak: objects::AddressMap<usize>,
    completed_bytes: usize,
    pub(crate) collections: usize,
    pub(crate) gc_pause: std::time::Duration,
}

impl ConsSpace {
    #[cfg(target_os = "linux")]
    pub(crate) fn leave_objects_to_process_exit(&mut self) {
        // The promoted suffix can hold many independent allocations.
        // Keep the collector's own Drop (including its worker join) intact.
        std::mem::forget(std::mem::take(&mut self.objects.old.owners));
    }

    pub(crate) fn program(cells: usize) -> Self {
        #[cfg(not(target_family = "wasm"))]
        let old = 1usize << 30;
        // A session has two heaps and two code windows. All four must leave
        // room for objects when the memory can have only 4 GiB.
        #[cfg(target_family = "wasm")]
        let old = (crate::code::wasm::memory_limit() / 16).min(1 << 30);
        let mut heap = Self::with_old_capacity(cells, (old / STRIDE).max(2 * cells));
        heap.grove = grove::Collector::configured();
        heap
    }

    pub(crate) fn compiler(minimum: usize) -> Self {
        let cells = minimum.max(objects::nursery_budget(objects::heap_limit()) / 2 / STRIDE);
        let mut heap = Self::program(cells);
        heap.objects.configure_compiler();
        heap
    }

    pub fn new(capacity: usize) -> Self {
        Self::with_old_capacity(capacity, capacity.saturating_mul(2))
    }

    pub fn with_old_capacity(capacity: usize, old_size: usize) -> Self {
        let mut nil = vec![Pair::default()].into_boxed_slice();
        let address = word(&nil[0]);
        nil[0] = Pair::new(address, address);
        Self {
            rassoc_key: Default::default(),
            rassoc_ascii: 0,
            objects: objects::Objects::default(),
            grove: None,
            nil: nil.into(),
            young: semispace(capacity),
            spare: semispace(capacity),
            next: 0,
            survivors: 0,
            mapped: Vec::new().into_boxed_slice().into(),
            old: Vec::with_capacity(old_size),
            occupied: Vec::new(),
            free: Vec::new(),
            cards: Vec::new(),
            identity: Default::default(),
            symbol_hashes: Default::default(),
            young_hashes: Vec::new(),
            weak: Default::default(),
            completed_bytes: 0,
            collections: 0,
            gc_pause: std::time::Duration::ZERO,
        }
    }

    // Logical arena commitment is the prefix handed to the allocator,
    // including free-list cells. It is neither RSS nor the sum of all
    // separately boxed allocations.
    pub(crate) fn memory_summary(&self) -> [usize; 7] {
        let (used, capacity) = self.objects.arena_bytes();
        let old = self.mapped.len() + self.old.len();
        let reserved = self.mapped.len() + self.old.capacity() + self.young.len() + self.spare.len();
        [self.allocated_bytes(), used + (old + self.next) * STRIDE,
         capacity + reserved * STRIDE, self.objects.live_after_major,
         self.collections, self.objects.majors, self.gc_pause.as_micros() as usize]
    }

    pub(crate) fn old_histogram(&self) -> [usize; 8] {
        let mut bytes = [0; 8];
        bytes[0] = (self.occupied.len() - self.free.len()) * STRIDE;
        bytes[1..].copy_from_slice(&self.objects.old_histogram());
        bytes
    }

    pub fn old_capacity_bytes(&self) -> usize {
        self.old.capacity() * STRIDE
    }

    fn available(&self) -> usize {
        self.free.len() + (self.old.capacity() - self.old.len())
    }

    fn promote(&mut self, pair: Pair) -> usize {
        if let Some(i) = self.free.pop() {
            *self.old_pair_mut(i) = pair;
            self.occupied[i] = true;
            return i;
        }
        assert!(
            self.old.len() < self.old.capacity(),
            "preflight reserved old space"
        );
        let i = self.occupied.len();
        self.old.push(pair);
        self.occupied.push(true);
        if i.is_multiple_of(PER_CARD) {
            self.cards.push(AtomicU8::new(0));
        }
        i
    }

    /// Managed object allocation since the last collection, excluding conses.
    pub fn object_bytes_since_gc(&self) -> usize {
        // The run reserved for doubles counts in full when it is taken.
        // Report only the part that compiled code has filled.
        let [next, end] = self.objects.double_chunk;
        self.objects.allocated.saturating_sub(end - next)
    }

    pub fn nursery_bytes(&self) -> usize {
        self.next * STRIDE
    }

    pub fn nil(&self) -> usize {
        word(&self.nil[0])
    }
    pub fn cons(&mut self, car: usize, cdr: usize) -> Option<usize> {
        let pair = self.young.get(self.next)?;
        pair.0.store(car, Ordering::Relaxed);
        pair.1.store(cdr, Ordering::Relaxed);
        self.next += 1;
        Some(word(pair))
    }

    fn nursery(&self, v: usize) -> Option<usize> {
        index(&self.young[..self.next], v)
    }
    fn tenured(&self, v: usize) -> Option<usize> {
        index(&self.mapped, v)
            .or_else(|| index(&self.old, v).map(|i| self.mapped.len() + i))
            .filter(|&i| self.occupied[i])
    }

    fn old_pair(&self, i: usize) -> &Pair {
        if i < self.mapped.len() {
            &self.mapped[i]
        } else {
            &self.old[i - self.mapped.len()]
        }
    }
    fn old_pair_mut(&mut self, i: usize) -> &mut Pair {
        if i < self.mapped.len() {
            &mut self.mapped[i]
        } else {
            &mut self.old[i - self.mapped.len()]
        }
    }
    pub fn fields(&self, v: usize) -> Option<(usize, usize)> {
        if v == self.nil() {
            Some(self.nil[0].words())
        } else if let Some(i) = self.nursery(v) {
            Some(self.young[i].words())
        } else {
            Some(self.old_pair(self.tenured(v)?).words())
        }
    }

    /// Include private grants for a lone mutator with an unpublished cursor.
    pub(crate) fn fields_unlocked(&self, v: usize) -> Option<(usize, usize)> {
        self.cons_view().fields(v)
    }

    pub fn double(&mut self, value: f64) -> Option<usize> {
        self.objects.double(value.to_bits())
    }
    /// The canonical Lisp value of an exact rational.
    pub fn exact(
        &mut self,
        numbers: &mut crate::data::Numbers,
        r: &crate::bignum::Rat,
    ) -> Option<usize> {
        crate::data::rational_value(&mut self.objects, Some(numbers), r)
    }
    pub fn string(&mut self, text: &str) -> Option<usize> {
        self.objects.string(text)
    }
    pub fn string_value(&self, value: usize) -> Option<String> {
        self.objects.text(value)
    }
    pub fn string_bytes(&self) -> usize {
        self.objects.string_bytes()
    }
    pub fn string_moves(&self) -> usize {
        self.objects.string_moves
    }

    /// Allocate an instance whose payload consists entirely of tagged fields.
    pub fn instance(&mut self, layout: u32, slots: &[usize]) -> Option<usize> {
        self.objects.instance(layout, slots)
    }

    pub fn instance_layout(&self, value: usize) -> Option<u32> {
        self.objects
            .layout(value)
            .filter(|_| value & TAG_MASK as usize == INSTANCE_TAG as usize)
    }

    pub fn slot(&self, value: usize, index: usize) -> Option<usize> {
        self.instance_layout(value)?;
        self.objects.read(value, index)
    }

    pub fn store_slot(&mut self, value: usize, index: usize, new: usize) -> bool {
        value & TAG_MASK as usize == INSTANCE_TAG as usize && self.store_field(value, index, new)
    }

    pub fn vector(&mut self, len: usize, initial: usize) -> Option<usize> {
        self.objects.vector(std::iter::repeat_n(initial, len))
    }

    pub fn octets(&mut self, len: usize, initial: u8) -> Option<usize> {
        self.objects.octets(len, initial)
    }

    pub fn element(&self, value: usize, index: usize) -> Option<usize> {
        if value & TAG_MASK as usize != HEAP_TAG as usize {
            return None;
        }
        self.objects.read(value, index)
    }

    pub fn store_element(&mut self, value: usize, index: usize, new: usize) -> bool {
        value & TAG_MASK as usize == HEAP_TAG as usize && self.store_field(value, index, new)
    }

    fn store_field(&mut self, value: usize, index: usize, new: usize) -> bool {
        let nursery = self.nursery(new).is_some();
        self.objects
            .write(value, objects::Field::Element(index), new, nursery)
            .is_some()
    }

    pub(crate) fn store_symbol_value(&mut self, symbol: usize, value: usize) -> bool {
        let nursery = self.nursery(value).is_some();
        self.objects
            .write(symbol, objects::Field::SymbolValue, value, nursery)
            .is_some()
    }

    pub(crate) fn store_symbol_plist(&mut self, symbol: usize, value: usize) -> bool {
        let nursery = self.nursery(value).is_some();
        self.objects
            .write(symbol, objects::Field::SymbolPlist, value, nursery)
            .is_some()
    }

    pub(crate) fn store_symbol_home(&mut self, symbol: usize, home: usize) -> bool {
        let nursery = self.nursery(home).is_some();
        self.objects
            .write(symbol, objects::Field::SymbolHome, home, nursery)
            .is_some()
    }

    fn young_reference(&self, word: usize) -> bool {
        self.nursery(word).is_some() || self.objects.is_young(word) || self.objects.unregistered(word)
    }

    pub(crate) fn register_weak(&mut self, token: usize, value: usize) -> bool {
        if token == self.nil()
            || value == self.nil()
            || self.fields(token).is_none()
            // Pinned callables have no heap owner. Their keys expire
            // at code retirement. Movable closures follow the heap.
            || (value & TAG_MASK as usize != crate::abi::CALLABLE_TAG as usize
                && self.objects.view(value).is_none() && self.fields(value).is_none())
        {
            return false;
        }
        self.ensure_hash(value);
        self.ensure_hash(token);
        self.weak.insert(token, value);
        true
    }

    #[cfg(test)]
    pub(crate) fn has_identity(&self, value: usize) -> bool { self.identity.get(value).is_some() }

    pub(crate) fn forget_callables(&mut self, dead: &std::collections::HashSet<usize>) {
        self.weak.retain(|_, v| !dead.contains(v));
        for &v in dead {
            self.identity.remove(v);
        }
    }

    pub(crate) fn weak_value(&self, token: usize) -> Option<usize> {
        self.weak.get(&token).copied()
    }

    pub fn identity_hash(&mut self, v: usize) -> Option<u32> {
        if !self.objects.owns(v) {
            self.fields(v)?;
        }
        Some(self.ensure_hash(v))
    }
    pub(crate) fn ensure_hash(&mut self, v: usize) -> u32 {
        self.assign_hash(v)
    }

    /// The identity hash of a heap object, assigning one on first use.
    /// Safe to call from any thread running Lisp. Whether the object is
    /// young is decided at the next collection, when it is safe to ask.
    pub(crate) fn assign_hash(&self, v: usize) -> u32 {
        self.identity.assign(v)
    }

    pub(crate) fn symbol_hash(&self, key: usize) -> usize {
        use std::hash::{DefaultHasher, Hash, Hasher};
        let mut hash = DefaultHasher::new();
        self.assign_hash(key).hash(&mut hash);
        (hash.finish() as u32 as usize + 1) << 1
    }

    #[inline]
    pub(crate) fn cached_symbol_hash(&mut self, key: usize) -> usize {
        let index = ((key >> 4) ^ (key >> 10)) % self.symbol_hashes.len();
        let (symbol, hash) = self.symbol_hashes[index];
        if symbol == key {
            return hash;
        }
        let hash = self.symbol_hash(key);
        self.symbol_hashes[index] = (key, hash);
        hash
    }

    /// Track newly hashed young keys so a minor collection forwards them.
    /// Run at the start of a collection, before anything moves.
    fn classify_new_hashes(&mut self) {
        let pending = self.identity.take_pending();
        for v in pending {
            if index(&self.young[..self.next], v).is_some() || self.objects.is_young(v) {
                self.young_hashes.push(v);
            }
        }
    }



    /// Both words of an aligned pair lie on the same logical 512-byte card.
    #[inline]
    pub fn store(&mut self, v: usize, cdr: bool, new: usize) -> bool {
        // The nursery has no old-to-young edges to record. Check its
        // published prefix before searching the two old spaces.
        if let Some(i) = self.nursery(v) {
            self.young[i].field(cdr).store(new, Ordering::Relaxed);
            return true;
        }
        self.store_old(v, cdr, new)
    }

    // A negative test only. No pointers are followed on a hit.
    // Admit only old conses so nursery writes need no extra barrier.
    // All old stores, CAS and reclamation invalidate the unrooted key.
    pub(crate) fn excludes_char(&mut self, list: usize, code: usize) -> bool {
        if code >= 128 || list == 0 || list == self.nil() {
            return false;
        }
        if self.rassoc_key.load(Ordering::Acquire) != list {
            return self.fill_rassoc(list, code);
        }
        self.rassoc_ascii & (1 << code) == 0
    }

    #[inline(never)]
    fn fill_rassoc(&mut self, list: usize, code: usize) -> bool {
        let mut rest = list;
        let mut chars = 0u128;
        for _ in 0..32 {
            let Some(i) = self.tenured(rest) else { return false };
            let (entry, next) = self.old_pair(i).words();
            let Some(j) = self.tenured(entry) else { return false };
            let c = self.old_pair(j).1.load(Ordering::Relaxed);
            if c & TAG_MASK as usize == CHARACTER_TAG as usize && c >> 4 < 128 {
                chars |= 1 << (c >> 4);
            }
            if next == self.nil() {
                self.rassoc_ascii = chars;
                self.rassoc_key.store(list, Ordering::Release);
                return chars & (1 << code) == 0;
            }
            rest = next;
        }
        false
    }

    #[inline(never)]
    fn store_old(&mut self, v: usize, cdr: bool, new: usize) -> bool {
        let Some(i) = self.tenured(v) else {
            return false;
        };
        self.rassoc_key.store(0, Ordering::Release);
        let dirty = self.objects.marking || self.young_reference(new);
        let previous = self.old_pair(i).field(cdr).load(Ordering::Relaxed);
        self.objects.satb.record(previous);
        self.old_pair(i).field(cdr).store(new, Ordering::Relaxed);
        if dirty {
            self.cards[i / PER_CARD].store(1, Ordering::Relaxed);
        }
        true
    }

    /// Compare-and-swap the car or cdr of a cons, returning the value
    /// observed. A success applies the barriers of `store`.
    pub fn compare_exchange_cons(&mut self, v: usize, cdr: bool, expected: usize, new: usize) -> Option<usize> {
        let view = self.cons_view();
        let (observed, changed_old) = view.exchange(v, cdr, expected, new, self.objects.marking)?;
        if changed_old {
            self.objects.satb.record(observed);
        }
        Some(observed)
    }

    /// Compare-and-swap an instance slot or vector element.
    pub fn compare_exchange_field(&mut self, value: usize, index: usize, expected: usize, new: usize) -> Option<usize> {
        let tag = value & TAG_MASK as usize;
        if tag != INSTANCE_TAG as usize && tag != HEAP_TAG as usize {
            return None;
        }
        let nursery = self.nursery(new).is_some();
        self.objects
            .exchange(value, objects::Field::Element(index), Some(expected), new, nursery)
    }

    /// Trace both generations before sweeping old space. A dead young
    /// cell cannot keep an otherwise unreachable old cycle alive.
    fn trace(&self, roots: &[usize], marks: &mut grove::Marks) -> usize {
        self.trace_work::<false, false>(roots.to_vec(), marks, |_, _| {})
    }

    pub(crate) fn trace_callables(&self, roots: Vec<usize>, visit: impl FnMut(usize, &mut Vec<usize>)) {
        let mut marks = grove::Marks::new(self.occupied.len());
        self.trace_work::<false, true>(roots, &mut marks, visit);
    }

    // Keep the paused oracle independent of the concurrent tag filter.
    fn trace_work<const REMARK: bool, const CODE: bool>(
        &self,
        mut work: Vec<usize>,
        marks: &mut grove::Marks,
        mut callable: impl FnMut(usize, &mut Vec<usize>),
    ) -> usize {
        let grove::Marks { objects, marked } = marks;
        let mut seen = vec![false; self.next];
        while let Some(v) = work.pop() {
            if REMARK && v & 1 == 0 {
                continue;
            }
            let (a, d) = if let Some(i) = self.nursery(v) {
                if std::mem::replace(&mut seen[i], true) {
                    continue;
                }
                self.young[i].words()
            } else if let Some(i) = self.tenured(v) {
                if std::mem::replace(&mut marked[i], true) {
                    continue;
                }
                self.old_pair(i).words()
            } else {
                // Shared objects need owner resolution only on their first
                // visit. A tagged address alone does not establish ownership.
                if objects::Objects::object_tag(v) && objects.insert(v) {
                    if CODE && v & TAG_MASK as usize == crate::abi::CALLABLE_TAG as usize {
                        callable(self.objects.closure_body(v).unwrap_or(v), &mut work);
                    }
                    let Some(object) = self.objects.view(v) else {
                        objects.remove(&v);
                        continue;
                    };
                    if REMARK {
                        // Use the tagged interval directly in this hot loop.
                        // Header, raw suffix and padding are outside it.
                        if let objects::View::Slots(words) = &object {
                            let slots = object.bounds().map(|i| words[i / 2].0[i % 2]);
                            work.extend(grove::references(slots));
                        }
                    } else {
                        work.extend(object.fields());
                    }
                }
                continue;
            };
            work.extend([a, d]);
        }
        seen[..self.survivors].iter().filter(|&&x| x).count()
    }

    fn reclaim(&mut self, marks: grove::Marks, trace: bool) -> u128 {
        self.rassoc_key.store(0, Ordering::Release);
        let grove::Marks { objects, marked } = marks;
        for card in &self.cards {
            card.store(0, Ordering::Relaxed);
        }
        // Only assigned hashes can become stale. Keep young entries until
        // forwarding, including unmarked keys that young_hashes will remove.
        let live = |v: usize| {
            if let Some(i) = index(&self.mapped, v) {
                marked[i]
            } else if let Some(i) = index(&self.old, v) {
                marked[self.mapped.len() + i]
            } else {
                objects.contains(&v) || !self.objects.old.index.contains_key(&v)
            }
        };
        if let Some(saved) = &mut self.identity.saved {
            for row in saved.entries.words.chunks_exact_mut(saved.entries.width) {
                let (key, hash) = HashRows::unpack(row);
                if hash != 0 && !live(saved.base + key) {
                    HashRows::clear(row);
                }
            }
        }
        for shard in &mut self.identity.shards {
            shard.get_mut().unwrap().map.retain(|&v, _| live(v));
        }
        let count = paused::workers(marked.len());
        if count > 1 {
            self.parallel_sweep_conses(&marked, count);
        } else {
            for (i, live) in marked.into_iter().enumerate() {
                if live {
                    let (a, d) = self.old_pair(i).words();
                    if self.young_reference(a) || self.young_reference(d) {
                        self.cards[i / PER_CARD].store(1, Ordering::Relaxed);
                    }
                } else if self.occupied[i] {
                    self.occupied[i] = false;
                    self.free.push(i);
                }
            }
        }
        let live_cons_bytes = (self.occupied.len() - self.free.len()) * STRIDE;
        let elapsed = self
            .objects
            .sweep(&objects, live_cons_bytes, trace);
        if let Some(gc) = &mut self.grove {
            gc.swept();
        }
        // The weak identity index drops swept addresses before any reuse.
        let identity = &self.identity;
        self.weak
            .retain(|k, v| identity.get(*k).is_some() && identity.get(*v).is_some());
        elapsed
    }

    fn sweep(&mut self, roots: &[usize]) -> usize {
        let count = paused::workers(self.occupied.len() + self.objects.old.len() + self.next);
        if count == 1 {
            let mut marks = grove::Marks::new(self.occupied.len());
            let needed = self.trace(roots, &mut marks);
            self.reclaim(marks, false);
            return needed;
        }
        let start = crate::time::Instant::now();
        let (marks, needed) = self.parallel_trace(roots, count);
        let mark = start.elapsed();
        if std::env::var_os("EGCL_GC_VERIFY_PARALLEL").is_some() {
            let mut exact = grove::Marks::new(self.occupied.len());
            assert_eq!(needed, self.trace(roots, &mut exact));
            assert_eq!(exact.marked, marks.marked);
            assert_eq!(exact.objects, marks.objects);
        }
        let sweep = crate::time::Instant::now();
        self.reclaim(marks, false);
        if std::env::var_os("EGCL_GC_TRACE").is_some() {
            eprintln!("gc paused_workers={count} parallel_mark_us={} parallel_sweep_us={}",
                mark.as_micros(), sweep.elapsed().as_micros());
        }
        needed
    }

    // Exclude the copied prefix and promotions. Only bytes created by
    // the mutator count, including conses bumped directly by native code.
    pub(crate) fn allocated_bytes(&self) -> usize {
        self.completed_bytes
            .saturating_add((self.next - self.survivors) * STRIDE)
            .saturating_add(self.object_bytes_since_gc())
    }

    pub fn collect(
        &mut self,
        roots: &mut [usize],
        major: bool,
    ) -> Result<Collection, PromotionFailure> {
        static TRACE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        let trace = *TRACE.get_or_init(|| std::env::var_os("EGCL_GC_TRACE").is_some());
        let start = crate::time::Instant::now();
        // A minor can move a symbol or reuse its address. Only the
        // identity table follows objects through collection and restore.
        self.symbol_hashes.fill((0, 0));
        // Pinned bytes leave the nursery budget before the sweep.
        self.completed_bytes = self.completed_bytes.saturating_add(self.objects.adopt_pinned());
        self.classify_new_hashes();
        // No forwarding or root mutation until every possible promotion fits.
        // Near the heap limit every collection is full: only a sweep
        // measures the live heap that decides STORAGE-CONDITION.
        let forced = if major {
            Some("explicit_full")
        } else if self.available() < self.survivors {
            Some("cons_reserve")
        } else if self.objects.limit_pressure() {
            Some("heap_limit")
        } else {
            None
        };
        let cycle = self.finish_mark(roots, forced);
        if forced.is_some() || (self.grove.is_none() && self.objects.major_due()) {
            let needed = self.sweep(roots);
            if needed > self.available() {
                if trace {
                    eprintln!("gc promotion_failure=1 needed={needed} available={}", self.available());
                }
                self.record_pause(start, trace, "");
                return Err(PromotionFailure);
            }
        }
        let previous_moves = self.objects.string_moves;
        let mut evacuation = Evacuation {
            objects: objects::Copies::new(&mut self.objects),
            forward: vec![0; self.next],
            work: Vec::with_capacity(roots.len().min(self.next)),
            stats: Collection {
                copied: 0,
                promoted: 0,
                scanned_cards: 0,
                string_moves: 0,
                instance_moves: 0,
                closure_moves: 0,
                vector_moves: 0,
                symbol_moves: 0,
            },
        };
        for slot in roots.iter_mut() {
            evacuation.forward_slot(self, slot);
        }
        for i in 0..self.cards.len() {
            if self.cards[i].swap(0, Ordering::Relaxed) == 0 {
                continue;
            }
            if self.objects.marking {
                self.grove.as_mut().unwrap().cons_cards.insert(i);
            }
            evacuation.stats.scanned_cards += 1;
            for j in i * PER_CARD..((i + 1) * PER_CARD).min(self.occupied.len()) {
                if self.occupied[j] {
                    evacuation.scan_old(self, j);
                }
            }
        }
        // Forwarding probes only young sources. Borrow the old owners
        // separately to visit marked slots in allocation order, once each.
        let mut old = std::mem::take(&mut self.objects.old);
        let mut cards: Vec<_> = self
            .objects
            .dirty
            .drain()
            .map(|(value, card)| (old.index.get(&value).unwrap(), card))
            .collect();
        self.objects.slot_cards.drain(&mut cards);
        cards.sort_unstable();
        cards.dedup();
        if self.objects.marking {
            self.grove
                .as_mut()
                .unwrap()
                .object_cards
                .extend(cards.iter().copied());
        }
        for (index, card) in cards {
            evacuation.stats.scanned_cards += 1;
            let value = old.key(index);
            let words = old.slots_mut(index).expect("only slot objects have dirty cards");
            evacuation.trace_slots(self, value, words, true, Some(card));
        }
        // Leaf promotions during this pass landed in the temporary table.
        for obj in std::mem::take(&mut self.objects.old).owners {
            old.insert(obj.tagged(), obj);
        }
        self.objects.old = old;
        while let Some(dest) = evacuation.work.pop() {
            match dest {
                Destination::Young(i) => {
                    let mut pair = self.spare[i].clone();
                    evacuation.scan(self, &mut pair);
                    self.spare[i] = pair;
                }
                Destination::Old(i) => evacuation.scan_old(self, i),
                Destination::Slots { obj, old } => {
                    evacuation.scan_slots(self, obj, old);
                }
            }
        }
        // Drop dead hash entries before any address can be reused.
        // All destinations are published and all sources still exist.
        // A promoted key keeps its hash but leaves the young set.
        // The graph is closed. Consult forwarding addresses without ever
        // evacuating an object just because a weak handle points to it.
        if !self.weak.is_empty() {
            let mut moved = |v| {
                if let Some(i) = index(&self.young[..self.next], v) {
                    let dest = evacuation.forward[i];
                    (dest != 0).then_some(dest)
                } else if self.objects.is_young(v) {
                    self.objects.forwarded(v)
                } else {
                    Some(v)
                }
            };
            self.weak = self
                .weak
                .drain()
                .filter_map(|(k, v)| Some((moved(k)?, moved(v)?)))
                .collect();
        }
        let identity = &mut self.identity;
        self.young_hashes.retain_mut(|key| {
            let hash = identity.remove(*key).expect("assigned young hash");
            let dest = match index(&self.young[..self.next], *key) {
                Some(i) => evacuation.forward[i],
                None => self.objects.forwarded(*key).unwrap_or(0),
            };
            if dest == 0 {
                return false;
            }
            identity.insert(dest, hash);
            *key = dest;
            index(&self.spare[..evacuation.stats.copied], dest).is_some()
                || evacuation.objects.contains(dest)
        });
        evacuation.stats.vector_moves += evacuation.objects.packed_moves;
        self.objects
            .account_promoted_conses(evacuation.stats.promoted, self.grove.is_some());
        self.completed_bytes = self.allocated_bytes();
        evacuation.objects.finish(&mut self.objects);
        std::mem::swap(&mut self.young, &mut self.spare);
        #[cfg(debug_assertions)]
        self.spare[..self.next].fill(Pair::new(usize::MAX, usize::MAX));
        self.survivors = evacuation.stats.copied;
        self.next = self.survivors;
        evacuation.stats.string_moves = self.objects.string_moves - previous_moves;
        self.after_minor(roots, cycle, &mut evacuation.stats, start);
        self.collections += 1;
        self.record_pause(start, trace, "");
        Ok(evacuation.stats)
    }

    fn record_pause(&mut self, start: crate::time::Instant, trace: bool, suffix: &str) {
        let elapsed = start.elapsed();
        self.gc_pause += elapsed;
        if trace {
            static ORIGIN: std::sync::OnceLock<crate::time::Instant> = std::sync::OnceLock::new();
            let origin = *ORIGIN.get_or_init(|| start);
            eprintln!("gc start_us={} duration_ns={}", start.saturating_duration_since(origin).as_micros(), elapsed.as_nanos());
            eprintln!("gc pause_us={}{suffix}", elapsed.as_micros());
        }
    }

    pub(crate) fn allocation_range(&mut self) -> (usize, usize) {
        let range = self.young.as_ptr_range();
        (
            range.start.wrapping_add(self.next).expose_provenance(),
            range.end.addr(),
        )
    }

    /// Whether a minor collection left too little nursery to allocate in,
    /// so its survivors must be promoted now. A lone thread needs one free
    /// cell. Parallel threads each need a grant, so an eighth must be free:
    /// with less, some thread's grant fails and it would collect again.
    pub(crate) fn starved(&self, parallel: bool) -> bool {
        let free = self.young.len() - self.next;
        if parallel { free < self.young.len() / 8 } else { free == 0 }
    }

    /// Publish an inline cursor. With parallel threads each cursor lies in
    /// a granted buffer already below `next`, so only a later cursor moves it.
    pub(crate) fn advance(&mut self, next: usize) {
        let (start, end) = self.allocation_range();
        let base = self.young.as_ptr().addr();
        assert!((base..=end).contains(&next) && next.is_multiple_of(STRIDE));
        if next > start {
            self.next += (next - start) / STRIDE;
        }
    }

    /// Reserve up to `cells` nursery cells for one thread's inline cursor.
    /// Keep each grant small relative to the nursery, so short-lived
    /// threads do not exhaust it for load-time allocation.
    pub(crate) fn grant(&mut self, cells: usize) -> Option<(usize, usize)> {
        let available = self.young.len() - self.next;
        if available == 0 {
            return None;
        }
        let cells = cells.min(available).min((self.young.len() / 64).max(1));
        let (start, _) = self.allocation_range();
        self.next += cells;
        Some((start, start + cells * STRIDE))
    }

    /// Give back the unused tail of a cursor's range when it is the most
    /// recent reservation. Otherwise publish the cursor as usual.
    pub(crate) fn retire(&mut self, cursor: usize, end: usize) {
        let base = self.young.as_ptr().addr();
        if end == base + self.next * STRIDE && (base..=end).contains(&cursor) {
            self.next = (cursor - base) / STRIDE;
        } else {
            self.advance(cursor);
        }
    }
}

enum Destination {
    Young(usize),
    Old(usize),
    Slots { obj: objects::Object, old: bool },
}
struct Evacuation {
    objects: objects::Copies,
    forward: Vec<usize>,
    work: Vec<Destination>,
    stats: Collection,
}

impl Evacuation {
    // Report a move to survivor space, including on forwarding hits.
    // A promoted pair on a dirty card may be scanned again from the
    // worklist. That second scan never clears the first scan's mark.
    fn forward_slot(&mut self, h: &mut ConsSpace, slot: &mut usize) -> bool {
        let Some(i) = h.nursery(*slot) else {
            return self.objects.forward_slot(
                &mut h.objects,
                h.grove.as_mut().map(|g| &mut g.arena),
                slot,
                &mut self.work,
            );
        };
        if self.forward[i] != 0 {
            *slot = self.forward[i];
            return i >= h.survivors;
        }
        let target = if i < h.survivors {
            let j = h.promote(h.young[i].clone());
            if h.objects.marking {
                let key = word(h.old_pair(j));
                h.grove.as_mut().unwrap().promoted(j, key);
            }
            self.stats.promoted += 1;
            self.work.push(Destination::Old(j));
            word(h.old_pair(j))
        } else {
            let j = self.stats.copied;
            h.spare[j] = h.young[i].clone();
            self.stats.copied += 1;
            self.work.push(Destination::Young(j));
            word(&h.spare[j])
        };
        self.forward[i] = target;
        *slot = target;
        i >= h.survivors
    }

    fn scan(&mut self, h: &mut ConsSpace, pair: &mut Pair) -> bool {
        let car_young = self.forward_slot(h, pair.0.get_mut());
        let cdr_young = self.forward_slot(h, pair.1.get_mut());
        car_young || cdr_young
    }

    fn scan_old(&mut self, h: &mut ConsSpace, i: usize) {
        let mut pair = h.old_pair(i).clone();
        let remember = self.scan(h, &mut pair);
        let (a, d) = pair.words();
        let dest = h.old_pair_mut(i);
        *dest = pair;
        let key = word(dest);
        if let Some(index) = h.grove.as_mut().and_then(|gc| gc.incoming.as_mut()) {
            index.record(key, 0, a);
            index.record(key, 0, d);
        }
        if remember {
            h.cards[i / PER_CARD].store(1, Ordering::Relaxed);
        }
    }
}

#[cfg(test)]
mod reservation_tests {
    use super::*;

    #[test]
    fn symbol_hash_cache_follows_identity_not_reused_addresses() {
        let mut heap = ConsSpace::new(16);
        let nil = heap.nil();
        let symbol = |heap: &mut ConsSpace| heap.objects.symbol(0, nil, nil, nil).unwrap();
        let first = symbol(&mut heap);
        let hash = heap.cached_symbol_hash(first);
        assert_eq!(hash, heap.symbol_hash(first));
        let mut roots = [first];
        heap.collect(&mut roots, false).unwrap();
        assert_ne!(roots[0], first);
        let second = symbol(&mut heap);
        assert_eq!(second, first);
        assert_eq!(heap.cached_symbol_hash(second), heap.symbol_hash(second));
        assert_eq!(heap.cached_symbol_hash(roots[0]), hash);
        heap.collect(&mut roots, true).unwrap();
        assert_eq!(heap.cached_symbol_hash(roots[0]), hash);
    }

    #[test]
    fn alist_rejection_tracks_mutation_and_reclamation() {
        let mut heap = ConsSpace::program(128);
        let ch = |c: u8| ((c as usize) << 4) | CHARACTER_TAG as usize;
        let pair = heap.cons(2, ch(b'a')).unwrap();
        let list = heap.cons(pair, heap.nil()).unwrap();
        let mut roots = [list, pair];
        assert!(!heap.excludes_char(list, 98));
        // The first minor collection copies to survivor space.
        heap.collect(&mut roots, false).unwrap();
        heap.collect(&mut roots, false).unwrap();
        let [list, pair] = roots;
        assert!(heap.excludes_char(list, 98));
        assert!(!heap.excludes_char(list, 97));
        assert!(!heap.excludes_char(list, 128));
        assert!(heap.store(pair, true, ch(b'b')));
        assert!(!heap.excludes_char(list, 98));
        assert!(heap.excludes_char(list, 97));
        assert_eq!(heap.compare_exchange_cons(pair, true, ch(b'b'), ch(b'a')), Some(ch(b'b')));
        assert!(!heap.excludes_char(list, 97));
        assert!(heap.excludes_char(list, 98));
        assert!(heap.store(list, true, list));
        assert!(!heap.excludes_char(list, 98));
        assert!(heap.store(list, true, 12));
        assert!(!heap.excludes_char(list, 98));
        assert!(heap.store(list, true, heap.nil()));
        assert!(heap.excludes_char(list, 98));
        let young = heap.cons(2, ch(b'b')).unwrap();
        assert!(heap.store(list, false, young));
        assert!(!heap.excludes_char(list, 97));
        // The first minor collection copies to survivor space.
        heap.collect(&mut roots, false).unwrap();
        heap.collect(&mut roots, false).unwrap();
        assert!(heap.excludes_char(roots[0], 97));
        heap.collect(&mut [], true).unwrap();
        assert_eq!(heap.rassoc_key.load(Ordering::Relaxed), 0);
    }

    #[test]
    fn tracing_shared_cycles_marks_only_owned_objects() {
        let mut heap = ConsSpace::program(128);
        let child = heap.vector(1, 0).unwrap();
        let root = heap.vector(2, child).unwrap();
        assert!(heap.store_element(child, 0, root));
        let mut roots = [root, root];
        for major in [false, false, true] {
            heap.collect(&mut roots, major).unwrap();
            assert_eq!(roots[0], roots[1]);
            let child = heap.element(roots[0], 0).unwrap();
            assert_eq!(heap.element(roots[0], 1), Some(child));
            assert_eq!(heap.element(child, 0), Some(roots[0]));

            // A heap tag without a backing object is not a live owner.
            let absent = crate::abi::HEAP_TAG as usize;
            let mut marks = grove::Marks::new(heap.occupied.len());
            heap.trace(&[roots[0], roots[1], absent, absent], &mut marks);
            assert_eq!(marks.objects.len(), 2);
            assert!(marks.objects.contains(&roots[0]));
            assert!(marks.objects.contains(&child));
        }
    }

    #[test]
    fn allocation_clock_counts_new_bytes_once_across_promotion() {
        let mut heap = ConsSpace::program(128);
        let initial = heap.allocated_bytes();
        let mut roots = [heap.cons(0, 0).unwrap()];
        assert_eq!(heap.allocated_bytes(), initial + STRIDE);
        roots[0] = heap.objects.vector(roots.into_iter()).unwrap();
        let total = heap.allocated_bytes();
        assert!(total > initial + STRIDE);
        for major in [false, false, true] {
            heap.collect(&mut roots, major).unwrap();
            assert_eq!(heap.allocated_bytes(), total);
        }
        heap.cons(0, 0).unwrap();
        heap.collect(&mut [], true).unwrap();
        assert_eq!(heap.allocated_bytes(), total + STRIDE);
    }

    #[test]
    fn major_collection_prunes_only_dead_identity_hashes() {
        let mut heap = ConsSpace::program(128);
        let mut roots = [
            heap.cons(2, 0).unwrap(),
            heap.objects.vector([4].into_iter()).unwrap(),
            heap.cons(6, 0).unwrap(),
            heap.objects.vector([8].into_iter()).unwrap(),
        ];
        let hashes = roots.map(|v| heap.ensure_hash(v));
        for _ in 0..2 {
            heap.collect(&mut roots, false).unwrap();
        }
        let dead = [roots[2], roots[3]];
        assert!(heap.tenured(dead[0]).is_some());
        assert!(heap.objects.old.index.contains_key(&dead[1]));
        roots[2] = heap.cons(10, 0).unwrap();
        roots[3] = heap.objects.vector([12].into_iter()).unwrap();
        let young = [heap.ensure_hash(roots[2]), heap.ensure_hash(roots[3])];
        let garbage = heap.cons(14, 0).unwrap();
        let discarded = heap.ensure_hash(garbage);
        heap.collect(&mut roots, true).unwrap();
        // A forwarded object can immediately reuse a swept address.
        for (key, hash) in [(dead[0], hashes[2]), (dead[1], hashes[3]), (garbage, discarded)] {
            assert_ne!(heap.identity.get(key), Some(hash));
            if !roots.contains(&key) {
                assert_eq!(heap.identity.get(key), None);
            }
        }
        assert_eq!(
            roots.map(|v| heap.identity.get(v)),
            [hashes[0], hashes[1], young[0], young[1]].map(Some)
        );
    }

    #[test]
    fn weak_handles_follow_moves_and_expire_before_reuse() {
        let mut heap = ConsSpace::program(128);
        let token = heap.cons(0, 0).unwrap();
        let cons = heap.cons(42, 0).unwrap();
        let other = heap.cons(0, 0).unwrap();
        let vector = heap.objects.vector([42].into_iter()).unwrap();
        assert!(heap.register_weak(token, cons));
        assert!(heap.register_weak(other, vector));
        let mut roots = [token, other, cons, vector];
        for full in [false, false, true] {
            heap.collect(&mut roots, full).unwrap();
            assert_eq!(heap.weak_value(roots[0]), Some(roots[2]));
            assert_eq!(heap.weak_value(roots[1]), Some(roots[3]));
        }
        heap.collect(&mut roots[..2], true).unwrap();
        assert!(heap.weak.is_empty());
        let dead = heap.cons(10, 0).unwrap();
        assert!(heap.register_weak(roots[0], dead));
        heap.collect(&mut roots[..2], false).unwrap();
        assert!(heap.weak.is_empty());
        assert!(heap.register_weak(roots[0], roots[1]));
        heap.collect(&mut roots[1..2], true).unwrap();
        assert!(heap.weak.is_empty());
    }

    #[test]
    fn reserve_old_space_without_materializing_unused_cells() {
        for mut heap in [ConsSpace::program(128), ConsSpace::compiler(128)] {
            let capacity = heap.old_capacity_bytes();
            assert!(capacity >= 1 << 30);
            assert!(heap.old.is_empty() && heap.cards.is_empty() && heap.free.is_empty());
            let mut roots = vec![heap.cons(42, heap.nil()).unwrap(); 1];
            heap.collect(&mut roots, false).unwrap();
            heap.collect(&mut roots, false).unwrap();
            let original = roots[0];
            for _ in 0..PER_CARD {
                roots.push(heap.cons(original, heap.nil()).unwrap());
            }
            heap.collect(&mut roots, false).unwrap();
            heap.collect(&mut roots, true).unwrap();
            assert_eq!(roots[0], original);
            assert_eq!(heap.fields(roots[PER_CARD]).unwrap().0, original);
            assert_eq!(heap.cards.len(), 2);
            heap.collect(&mut [], true).unwrap();
            assert_eq!(heap.free.len(), PER_CARD + 1);
            assert_eq!(heap.available() * STRIDE, capacity);
        }
    }
}
