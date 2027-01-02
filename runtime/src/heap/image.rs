// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Trusted, build-local heap snapshot. Tables use tagged ordinals. Large
//! Linux x64 heaps also encode internal fields at a preferred file address,
//! including a self-referential NIL before the pairs. The remaining pinned
//! prefix comes from the newly linked code window. No original process
//! addresses survive a dump.
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::{
    objects::{Block, Object, OwnerEntries, Span, SpanKind, View},
    storage::Mapping,
    *,
};
use crate::abi::*;
use std::sync::Arc;
use std::{
    collections::{HashMap, HashSet},
    fs::File,
    hash::{DefaultHasher, Hasher},
    io::{Seek, SeekFrom, Write},
};

fn pointer(v: usize) -> bool {
    matches!(
        (v & 15) as u32,
        LIST_TAG | CALLABLE_TAG | INSTANCE_TAG | HEAP_TAG
    )
}
pub(crate) fn checksum(bytes: &[u8]) -> usize {
    // Hash fixed-size chunks on all cores, then the chunk hashes in order,
    // so the value does not depend on the core count. Checking a whole
    // image at startup was a tenth of it.
    const CHUNK: usize = 8 << 20;
    let hash = |part: &[u8]| {
        let mut h = DefaultHasher::new();
        h.write(part);
        h.finish()
    };
    let chunks: Vec<&[u8]> = bytes.chunks(CHUNK).collect();
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get()).min(chunks.len()).max(1);
    let parts: Vec<u64> = if threads == 1 {
        chunks.iter().map(|c| hash(c)).collect()
    } else {
        std::thread::scope(|scope| {
            let workers: Vec<_> = chunks
                .chunks(chunks.len().div_ceil(threads))
                .map(|group| scope.spawn(move || group.iter().map(|c| hash(c)).collect::<Vec<_>>()))
                .collect();
            workers.into_iter().flat_map(|w| w.join().expect("checksum worker")).collect()
        })
    };
    let mut h = DefaultHasher::new();
    h.write_usize(bytes.len());
    for part in parts {
        h.write_u64(part);
    }
    h.finish() as usize
}
// Large images include the identity and collector directories. The
// serial word also carries the preferred symbol prefix in its high half.
const COMPACT: usize = usize::from_le_bytes(*b"EGHEAP09");
const DIRECT: usize = usize::from_le_bytes(*b"EGHEAP07");
const MAGIC: usize = usize::from_le_bytes(*b"EGHEAP03");
pub(crate) const HEADER: usize = 12;

/// Saved objects by kind, for the size report.
#[derive(Default)]
struct Census {
    kinds: HashMap<&'static str, [usize; 2]>,
    copies: HashMap<&'static str, [usize; 2]>,
    seen: HashSet<(u32, u64)>,
}

impl Census {
    /// One object as saved: its header word, then its fields or contents.
    fn object(&mut self, words: &[usize]) {
        let layout = words[0] as u32;
        let (kind, copies) = match layout {
            CALLABLE_LAYOUT => ("closures", None),
            SYMBOL_LAYOUT => ("symbols", None),
            SIMPLE_VECTOR_LAYOUT => ("general vectors", None),
            ADJUSTABLE_VECTOR_LAYOUT => ("adjustable vectors", None),
            RATIO_LAYOUT | COMPLEX_LAYOUT | DOUBLE_LAYOUT | BIGNUM_LAYOUT => ("numbers", None),
            STRING_LAYOUT => ("strings, 4 bytes per character", Some("strings with the text of another")),
            BMP_STRING_LAYOUT => ("strings, 2 bytes per character", Some("strings with the text of another")),
            LATIN1_STRING_LAYOUT => ("strings, 1 byte per character", Some("strings with the text of another")),
            OCTET_VECTOR_LAYOUT => ("octet vectors", Some("octet vectors with the contents of another")),
            U16_VECTOR_LAYOUT | I16_VECTOR_LAYOUT | PACKED_VECTOR_LAYOUT | BIT_VECTOR_LAYOUT
            | DOUBLE_VECTOR_LAYOUT => ("other packed vectors", None),
            _ => ("instances", None),
        };
        let bytes = size_of_val(words);
        let entry = self.kinds.entry(kind).or_default();
        entry[0] += bytes;
        entry[1] += 1;
        if let Some(copies) = copies {
            // SAFETY: initialized words, read as the bytes they occupy.
            let content = unsafe { std::slice::from_raw_parts(words.as_ptr().cast::<u8>(), bytes) };
            if !self.seen.insert((layout, crate::size::key(content))) {
                let entry = self.copies.entry(copies).or_default();
                entry[0] += bytes;
                entry[1] += 1;
            }
        }
    }

    fn report(self, report: &mut crate::size::Report) {
        for (kind, [bytes, count]) in self.kinds {
            report.section("heap objects", kind, bytes, Some(count));
        }
        for (kind, [bytes, count]) in self.copies {
            report.detail("heap objects", kind, bytes, Some(count));
        }
    }
}

/// Both paths require a matching runtime. Only the running application
/// may rely on the integrity checks performed by its writer.
pub(crate) enum Source<'a> {
    Checked(&'a str),
    Embedded(&'a str),
}

// A decoded image has its own NIL, mapped objects and collector metadata.
// It needs no allocation space until the window accepts the saved roots.
pub(crate) struct Restored {
    heap: ConsSpace,
    // The prefix consumed by the linker stays backed by the original file.
    linked: Arc<storage::Storage<u8>>,
}

impl Restored {
    pub(crate) fn heap(&self) -> &ConsSpace {
        &self.heap
    }

    pub(crate) fn install(self, current: &mut ConsSpace) -> Arc<storage::Storage<u8>> {
        let mut heap = self.heap;
        // Both semispaces start empty. Allocation and copying overwrite each
        // pair before it enters the live prefix. No old card indices survive.
        heap.young = std::mem::take(&mut current.young);
        heap.spare = std::mem::take(&mut current.spare);
        heap.old = std::mem::take(&mut current.old);
        heap.old.clear();
        heap.grove = super::grove::Collector::configured();
        *current = heap;
        self.linked
    }
}

impl ConsSpace {
    /// # Safety
    /// No other writer may modify the temporary file during this check.
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub unsafe fn check_saved_heap(file: &File, start: u64, end: u64) -> Result<(), String> {
        let len = end.checked_sub(start).ok_or("invalid saved heap")? as usize;
        let mapping = unsafe { Mapping::open(file)? };
        let bytes = unsafe { mapping.range::<u8>(start as usize, len)? };
        if len < HEADER * 8 || bytes[8..16] != checksum(&bytes[16..]).to_le_bytes() {
            return Err("damaged core".into());
        }
        Ok(())
    }

    #[cfg(test)]
    pub(crate) fn dump(
        &self,
        file: &mut File,
        build: &str,
        unit: &[u8],
        pins: &[usize],
        roots: &[usize],
    ) -> Result<(), String> {
        self.dump_image(file, build, unit, pins, roots, false, None)
    }

    /// The caller reports the bytes of `unit`. This adds the rest.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn dump_image(
        &self,
        file: &mut File,
        build: &str,
        unit: &[u8],
        pins: &[usize],
        roots: &[usize],
        embedded: bool,
        report: Option<&mut crate::size::Report>,
    ) -> Result<(), String> {
        let mut seen: HashSet<_> = pins.iter().copied().collect();
        let mut work = roots.to_vec();
        let mut pairs = Vec::new();
        let mut other = Vec::new();
        while let Some(v) = work.pop() {
            if !pointer(v) || !seen.insert(v) {
                continue;
            }
            if let Some((car, cdr)) = self.fields(v) {
                pairs.push(v);
                work.extend([car, cdr]); // Pack each CDR spine first.
            } else if let Some(obj) = self.objects.view(v) {
                other.push(v);
                work.extend(obj.fields());
            } else {
                return Err(format!(
                    "unsupported external core reference (tag {})",
                    v & 15
                ));
            }
        }
        // Put pointer-bearing objects before packed leaves, grouped by layout.
        other.sort_by_key(|&v| match self.objects.view(v).unwrap() {
            View::Slots(b) => (0, b[0].0[0] as u32),
            View::PackedVector(b) => (3, b[0].0[0] as u32),
            View::String(_) => (2, STRING_LAYOUT),
            View::Double(_) => (1, DOUBLE_LAYOUT),
        });
        let direct = storage::PREFERRED != 0 && pairs.len() + other.len() >= 65536;
        // The core pin order is NIL, then the contiguous symbol array.
        // A mapping conflict at save time leaves the usual ordinal format.
        let symbols = if direct {
            pins.iter().skip(1).enumerate().take_while(|(i, pin)| {
                **pin == storage::SYMBOL_BASE + i * STRIDE + HEAP_TAG as usize
            }).count()
        } else { 0 };
        let mut fixups = [0; 2];
        // Group the pages that will still need writes. Preserve the order
        // within each group, including the weak link directory.
        if direct {
            let external: HashSet<_> = pins.iter().skip(1 + symbols).copied().collect();
            let outside = |v: usize| external.contains(&v);
            let repair_pair = |&v: &usize| {
                let (a, d) = self.fields(v).unwrap();
                outside(a) || outside(d)
            };
            let repair_object = |&v: &usize| {
                let obj = self.objects.view(v).unwrap();
                matches!(obj, View::Slots(b) if b[0].0[0] as u32 == CALLABLE_LAYOUT)
                    || obj.fields().any(outside)
            };
            pairs.sort_by_cached_key(|v| !repair_pair(v));
            other.sort_by_cached_key(|v| !repair_object(v));
            fixups = [pairs.partition_point(repair_pair), other.partition_point(repair_object)];
        }
        let ids: HashMap<_, _> = pins
            .iter()
            .chain(&pairs)
            .chain(&other)
            .enumerate()
            .map(|(i, &v)| (v, i << 4 | v & 15))
            .collect();
        let encode = |v: usize| {
            if pointer(v) {
                ids.get(&v).copied().ok_or("unsupported core pointer")
            } else {
                Ok(v)
            }
        };
        let mut out = vec![
            if direct { DIRECT } else { MAGIC },
            0,
            checksum(build.as_bytes()),
            unit.len(),
            pins.len(),
            roots.len(),
            pairs.len(),
            other.len(),
            self.identity.serial() as usize | (symbols << 32),
            0,
            0,
            0,
        ];
        out.resize(HEADER + unit.len().div_ceil(8), 0);
        unsafe {
            std::ptr::copy_nonoverlapping(
                unit.as_ptr(),
                out.as_mut_ptr().add(HEADER).cast(),
                unit.len(),
            )
        };
        let unit_end = out.len();
        for &root in roots {
            out.push(encode(root)?)
        }
        let roots_end = out.len();
        // Pinned keys are ordinals. The following keys use one block
        // per pin followed by the actual byte layout of the mapped heap.
        let mut ranks = BlockRanks::default();
        let mut rank = 0;
        let mut relative = 0;
        for &v in pins.iter().chain(&pairs).chain(&other) {
            if let Some(hash) = self.identity.get(v) {
                out.extend([relative | (v & 15), hash as usize]);
                if direct && relative >= pins.len() * STRIDE {
                    ranks.append(relative, rank);
                    rank += 1;
                }
                out[9] += 1
            }
            relative += if relative < (pins.len() + pairs.len()) * STRIDE {
                STRIDE
            } else {
                let blocks = match self.objects.view(v).unwrap() {
                    View::Double(b) | View::PackedVector(b) | View::Slots(b) => b.len(),
                    View::String(s) => s.len(),
                };
                blocks * STRIDE
            };
        }
        // All tagged offsets are below the final, block-aligned extent.
        // Pack in place after the walk so oversized heaps need no retry.
        if direct && embedded && relative <= u32::MAX as usize {
            out[0] = COMPACT;
            let start = out.len() - 2 * out[9];
            for i in 0..out[9] {
                out[start + i] = out[start + 2 * i] | (out[start + 2 * i + 1] << 32);
            }
            out.truncate(start + out[9]);
        }
        let identity_end = out.len();
        // Walk the strong graph first. Save weak links only if both
        // endpoints already have ordinals. Pair order is deterministic.
        for &token in &pairs {
            if let Some(value) = self.weak_value(token)
                && let Some(&target) = ids.get(&value)
            {
                out.extend([encode(token)?, target]);
                out[11] += 1;
            }
        }
        if !out.len().is_multiple_of(2) {
            out.push(0)
        }
        let weak_end = out.len();
        for [bits, start] in ranks.0 {
            out.extend([bits as usize, start as usize]);
        }
        // Tables above retain their ordinals. Only the pointer fields below
        // can use the preferred addresses. Compute those once, at save time.
        let mut addresses = Vec::new();
        let mut nil = 0;
        let mut strings = 0;
        let mut packed = 0;
        if direct {
            let base = storage::PREFERRED + file.stream_position().map_err(|e| e.to_string())? as usize;
            nil = base + 8 * out.len() + LIST_TAG as usize;
            // NIL is reconstructed in place. Its two words can carry the
            // lengths of the two prefixes with external references on disk.
            out.extend(fixups);
            let mut cursor = base + 8 * out.len();
            addresses.reserve(pairs.len() + other.len());
            for _ in &pairs {
                addresses.push(cursor + LIST_TAG as usize);
                cursor += STRIDE;
            }
            for &v in &other {
                addresses.push(cursor | (v & 15));
                let blocks = match self.objects.view(v).unwrap() {
                    View::String(w) => {
                        strings += 1;
                        w.len()
                    }
                    View::PackedVector(w) => {
                        packed += 1;
                        w.len()
                    }
                    View::Slots(w) | View::Double(w) => w.len(),
                };
                cursor += blocks * STRIDE;
            }
        }
        let encode = |v: usize| -> Result<usize, String> {
            let encoded = encode(v)?;
            if !direct || !pointer(v) {
                return Ok(encoded);
            }
            let i = encoded >> 4;
            Ok(match i {
                0 => nil,
                _ if i <= symbols => pins[i],
                _ if i < pins.len() => encoded,
                _ => addresses[i - pins.len()],
            })
        };
        let (pairs_start, pair_count) = (out.len(), pairs.len());
        for v in pairs {
            let (a, d) = self.fields(v).unwrap();
            out.extend([encode(a)?, encode(d)?])
        }
        let objects_start = out.len();
        let mut census = report.is_some().then(Census::default);
        for v in other {
            let object = self.objects.view(v).unwrap();
            let start = out.len();
            match object {
                View::String(s) => out.extend(s.iter().flat_map(|w| w.0)),
                View::Double(b) => out.extend(b[0].0),
                View::PackedVector(b) => out.extend(b.iter().flat_map(|w| w.0)),
                View::Slots(b) => {
                    out.extend(b.iter().flat_map(|w| w.0));
                    for i in object.bounds() {
                        out[start + i] = encode(out[start + i])?
                    }
                    match out[start] as u32 {
                        CALLABLE_LAYOUT => {
                            out[start + 1] = 0;
                            out[start + 3] = 0;
                            out[start + 4] = encode(out[start + 4])?
                        }
                        // The link word addresses a function cell outside
                        // the heap. The window saves the cell by symbol and
                        // rewrites the word on restore.
                        SYMBOL_LAYOUT => out[start + 1] = 0,
                        _ => {}
                    }
                }
            }
            if let Some(census) = census.as_mut() {
                census.object(&out[start..]);
            }
        }
        let objects_end = out.len();
        // Store the collector's directory separately from mutable objects.
        // The footer sizes the masks without trusting a saved address.
        if direct && out[7] != 0 {
            let mut groups = BlockRanks::default();
            let objects = &addresses[out[6]..];
            let first = objects[0] & !15;
            for (ordinal, &address) in objects.iter().enumerate() {
                let delta = address - first;
                if out[0] != COMPACT {
                    out.push(address);
                } else if ordinal.is_multiple_of(2) {
                    out.push(delta);
                } else {
                    *out.last_mut().unwrap() |= delta << 32;
                }
                groups.append(delta, ordinal);
            }
            if !out.len().is_multiple_of(2) {
                out.push(0);
            }
            let count = groups.0.len();
            for [bits, start] in groups.0 {
                out.extend([bits as usize, start as usize]);
            }
            // Strings and packed vectors have no pointer fields. Record
            // the boundaries so their pages can stay untouched at launch.
            let first_packed = objects.len() - packed;
            out.extend([first_packed - strings, first_packed, count, objects.len()]);
        }
        out[10] = out.len() * 8;
        fn bytes(words: &[usize]) -> &[u8] {
            // Every word, including alignment padding, has been initialized.
            unsafe { std::slice::from_raw_parts(words.as_ptr().cast::<u8>(), size_of_val(words)) }
        }
        out[1] = checksum(&bytes(&out)[16..]);
        if let (Some(report), Some(census)) = (report, census) {
            report.section("heap tables", "header", 8 * HEADER, None);
            report.section("heap tables", "alignment", 8 * (unit_end - HEADER) - unit.len(), None);
            report.section("heap tables", "roots", 8 * (roots_end - unit_end), Some(roots.len()));
            report.section("heap tables", "identity hashes", 8 * (identity_end - roots_end), Some(out[9]));
            report.section("heap tables", "weak links", 8 * (weak_end - identity_end), Some(out[11]));
            report.section("heap tables", "identity ranks", 8 * (pairs_start - weak_end), None);
            report.section("heap tables", "collector directory", 8 * (out.len() - objects_end), None);
            report.section("heap objects", "cons cells", 8 * (objects_start - pairs_start), Some(pair_count));
            census.report(report);
        }
        file.write_all(bytes(&out)).map_err(|e| e.to_string())
    }

    // The caller supplies the matching code and guarantees a trusted,
    // immutable backing file. Construct privately before publishing any root.
    pub(crate) unsafe fn restore(
        &self,
        file: &mut File,
        source: Source<'_>,
        mut pins: Vec<usize>,
        stub: usize,
        mut versions: Vec<usize>,
        link: impl FnOnce(&Arc<storage::Storage<u8>>, &mut &[u8], &mut Vec<usize>, &mut Vec<usize>) -> Result<(), String>,
    ) -> Result<(Restored, Vec<usize>, Vec<u8>), String> {
        let (build, embedded_app) = match source {
            Source::Checked(build) => (build, false),
            Source::Embedded(build) => (build, true),
        };
        let mapping = unsafe { Mapping::open(file)? };
        let base = file.stream_position().map_err(|e| e.to_string())? as usize;
        if !base.is_multiple_of(16) {
            return Err("unaligned core".into());
        }
        let len = unsafe { mapping.range::<usize>(base, HEADER)? }[10];
        if len < HEADER * 8 || !len.is_multiple_of(8) {
            return Err("truncated core".into());
        }
        let words = unsafe { mapping.range::<usize>(base, len / 8)? };
        let bytes = unsafe { std::slice::from_raw_parts(words.as_ptr().cast::<u8>(), len) };
        let compact = words[0] == COMPACT;
        let direct = (compact || words[0] == DIRECT) && storage::PREFERRED != 0;
        let symbols = if direct { words[8] >> 32 } else { 0 };
        if symbols != 0 && (symbols >= pins.len() || symbols >= words[4]) {
            return Err("invalid symbol table".into());
        }
        if (!direct && words[0] != MAGIC) || words[2] != checksum(build.as_bytes()) {
            return Err("incompatible core".into());
        }
        if !embedded_app && words[1] != checksum(&bytes[16..]) {
            return Err("damaged core".into());
        }
        let unit_len = words[3];
        let pinned = words[4];
        if unit_len > len - HEADER * 8 {
            return Err("invalid core unit".into());
        }
        let (nr, np, no, nh) = (words[5], words[6], words[7], words[9]);
        let weak = words[11];
        if [nr, np, no, nh, weak].iter().any(|&n| n > words.len()) {
            return Err("invalid core counts".into());
        }
        let start = HEADER + unit_len.div_ceil(8);
        let width = if compact { 1 } else { 2 };
        let table_end = start + nr + width * nh + 2 * weak;
        if table_end > words.len() {
            return Err("invalid core table".into());
        }
        let mut offset = base + table_end.next_multiple_of(2) * 8;
        let mut heap = Self::new(0);
        if self.objects.compiler_heap() {
            heap.objects.configure_compiler();
        }
        heap.identity.set_serial(words[8] as u32);
        let pinned_hashes = words[start + nr..start + nr + width * nh]
            .chunks_exact(width)
            .take_while(|h| HashRows::unpack(h).0 >> 4 < pinned)
            .count();
        let hash_start = base + (start + nr) * 8;
        let directory_bytes = no.div_ceil(if compact { 4 } else { 2 }) * STRIDE;
        let (end, masks, strings, packed) = if direct && no != 0 {
            let strings = words[words.len() - 4];
            let packed = words[words.len() - 3];
            let masks = words[words.len() - 2];
            if !len.is_multiple_of(STRIDE) || strings > packed || packed > no
                || masks > words.len() || words[words.len() - 1] != no
            {
                return Err("bad owner directory".into());
            }
            let end = (base + len).checked_sub(directory_bytes + (masks + 2) * STRIDE)
                .filter(|&at| at >= offset).ok_or("short owner directory")?;
            (end, masks, strings, packed)
        } else {
            (base + len, 0, no, no)
        };
        drop(words);
        // SAFETY: disjoint pieces of the bounded table preceding the heap.
        let roots = unsafe { mapping.range::<usize>(base + start * 8, nr)? };
        let hashes = |first: usize, count: usize| -> Result<HashRows, String> {
            let at = hash_start + first * width * 8;
            let words = unsafe { mapping.range::<usize>(at, count * width)? };
            Ok(HashRows { words, width })
        };
        let external = hashes(0, pinned_hashes)?;
        let entries = hashes(pinned_hashes, nh - pinned_hashes)?;
        let links = unsafe { mapping.range::<[usize; 2]>(hash_start + nh * width * 8, weak)? };
        // The rank table ends with the group of the last non-pinned hash.
        // Its offsets are independent of the actual mapping address.
        let saved_ranks = if direct && let Some((last, _)) = entries.iter().next_back() {
            let rows = last / STRIDE / 64 + 1;
            if rows > end.saturating_sub(offset) / STRIDE {
                return Err("invalid hash table length".into());
            }
            let table = unsafe { mapping.range::<[u64; 2]>(offset, rows)? };
            offset += rows * STRIDE;
            Some(table)
        } else {
            None
        };
        let mut source = 0;
        let mut repair = (np, no);
        let mut stationary = false;
        if direct {
            if offset + STRIDE > end {
                return Err("short mapped nil".into());
            }
            // SAFETY: one aligned pair between the tables and payload.
            heap.nil = unsafe { mapping.range(offset, 1)? };
            let (pairs, objects) = heap.nil[0].words();
            if pairs > np || objects > strings {
                return Err("invalid repair prefix".into());
            }
            source = storage::PREFERRED + offset;
            let nil = heap.nil();
            heap.nil[0] = Pair::new(nil, nil);
            stationary = embedded_app && nil == (source | LIST_TAG as usize)
                && pins.iter().skip(1).take(symbols).enumerate().all(|(i, &pin)| {
                    pin == storage::SYMBOL_BASE + i * STRIDE + HEAP_TAG as usize
                });
            if stationary {
                repair = (pairs, objects);
            }
            offset += STRIDE;
        }
        // Bound both allocations by the payload. Each pair or object
        // needs at least one block, even when it has no slots.
        if np + no > end.saturating_sub(offset) / STRIDE {
            return Err("invalid core object count".into());
        }
        // Each task reads a disjoint range. Only relocation needs the final
        // addresses of the external symbols and helper functions.
        let code = Arc::new(unsafe { mapping.range::<u8>(base + HEADER * 8, unit_len)? });
        let mut unit = &code[..];
        // Full validation for separate files, diagnostic launches and
        // address conflicts. A stationary executable needs only its external
        // references fixed, skipping the other fields during relocation.
        // Zero marks interior blocks and cannot match a pointer tag.
        let mut tags = if direct && !stationary {
            vec![0u8; (base + len - offset) / STRIDE + 1]
        } else {
            Vec::new()
        };
        let mut prepare = || -> Result<(), String> {
            heap.mapped = unsafe { mapping.range(offset, np)? };
            offset += np * STRIDE;
            heap.occupied.resize(np, true);
            heap.cards
                .resize_with(heap.occupied.len().div_ceil(PER_CARD), || AtomicU8::new(0));
            if !tags.is_empty() {
                tags[..=np].fill(LIST_TAG as u8);
            }
            let directory = if direct && no != 0 {
                // SAFETY: the bounded suffix follows the last payload block.
                Some(unsafe {
                    let keys = if compact {
                        if end - offset > u32::MAX as usize {
                            return Err("oversized compact directory".into());
                        }
                        OwnerEntries::Offsets {
                            base: storage::PREFERRED + offset,
                            words: mapping.range::<u32>(end, no)?,
                        }
                    } else {
                        OwnerEntries::Addresses(mapping.range::<usize>(end, no)?)
                    };
                    (keys, mapping.range::<[u64; 2]>(end + directory_bytes, masks)?)
                })
            } else {
                None
            };
            let mut starts = Vec::with_capacity(if stationary { 0 } else { no });
            let mut groups = BlockRanks::default();
            let first = offset;
            // Mapped objects never escape the old owner table. Evacuation
            // makes independent copies. Retain the backing file just once.
            heap.objects.old.image = Some(mapping.clone());
            // SAFETY: each span below consumes a distinct, checked borrow
            // of the table's mapping, in strictly increasing file order.
            heap.objects.old.saved.reserve(no);
            for ordinal in 0..no {
                if offset >= end {
                    return Err("short image object".into());
                }
                if stationary && ordinal >= strings {
                    let (entries, _) = directory.as_ref().ok_or("missing leaf directory")?;
                    if entries.get(ordinal) != Some(storage::PREFERRED + offset + HEAP_TAG as usize) {
                        return Err("bad owner address".into());
                    }
                    let next = match entries.get(ordinal + 1) {
                        Some(key) => (key & !15).checked_sub(storage::PREFERRED)
                            .filter(|&at| at > offset && at <= end).ok_or("bad leaf extent")?,
                        None => end,
                    };
                    let n = (next - offset) / STRIDE;
                    let kind = if ordinal < packed { SpanKind::String } else { SpanKind::Packed };
                    let base = mapping.address::<Block>(offset, n)?;
                    // SAFETY: consecutive aligned starts bound a disjoint span.
                    // The writer grouped leaves by their storage type.
                    heap.objects.old.saved.push(unsafe { Span::from_image(base, n, kind, 0)? });
                    offset = next;
                    continue;
                }
                // SAFETY: the next header is past all previously claimed blocks.
                let header = unsafe { mapping.word(offset)? };
                let layout = header as u32;
                let count = header >> SIZE_SHIFT;
                let n = super::objects::object_words(header)
                    .ok_or("bad core object size")?
                    .div_ceil(2);
                // Each object gets exactly one exclusive range, consumed in file order.
                if n > (end - offset) / STRIDE {
                    return Err("short image object".into());
                }
                let kind = match layout {
                    STRING_LAYOUT | BMP_STRING_LAYOUT | LATIN1_STRING_LAYOUT => {
                        SpanKind::String
                    }
                    OCTET_VECTOR_LAYOUT | U16_VECTOR_LAYOUT | I16_VECTOR_LAYOUT | PACKED_VECTOR_LAYOUT | BIT_VECTOR_LAYOUT
                    | DOUBLE_VECTOR_LAYOUT | BIGNUM_LAYOUT => {
                        SpanKind::Packed
                    }
                    DOUBLE_LAYOUT if count == 2 => {
                        SpanKind::Double
                    }
                    CALLABLE_LAYOUT if count != 5 => return Err("bad closure".into()),
                    SYMBOL_LAYOUT if count != 6 => return Err("bad symbol".into()),
                    ADJUSTABLE_VECTOR_LAYOUT if count != 6 => {
                        return Err("bad vector descriptor".into());
                    }
                    _ => {
                        if (layout >= FIRST_INSTANCE_LAYOUT || layout == ADJUSTABLE_VECTOR_LAYOUT)
                            && heap.objects.sizes.insert(layout, count as u32)
                                .is_some_and(|previous| previous != count as u32)
                        {
                            return Err("inconsistent instance layout".into());
                        }
                        SpanKind::Slots
                    }
                };
                if direct && ((kind == SpanKind::String) != (strings..packed).contains(&ordinal)
                    || (kind == SpanKind::Packed) != (ordinal >= packed))
                {
                    return Err("bad leaf group".into());
                }
                // Fixups only change fields. The tag, address and slot ranges
                // are already final, so build the GC index directly in file order.
                let base = mapping.address::<Block>(offset, n)?;
                // SAFETY: the extent is checked and consumed in file order.
                let span = unsafe { Span::from_image(base, n, kind, layout)? };
                let key = span.tagged();
                if !tags.is_empty() {
                    tags[(storage::PREFERRED + offset - source) / STRIDE] = (key & 15) as u8;
                }
                if let Some((entries, _)) = &directory
                    && entries.get(ordinal) != Some(storage::PREFERRED + offset + (key & 15))
                {
                    return Err("bad owner address".into());
                }
                if !stationary {
                    starts.push(key);
                    groups.append(offset - first, ordinal);
                }
                if kind == SpanKind::Slots {
                    heap.objects.slot_cards.register_slots(ordinal, base, header);
                }
                heap.objects.old.saved.push(span);
                offset += n * STRIDE;
            }
            if offset != end {
                return Err("trailing core data".into());
            }
            match directory {
                Some((entries, ranks)) if stationary => {
                    if ranks.is_empty() || ranks.len() > (end - first).div_ceil(64 * STRIDE) {
                        return Err("invalid object ranks".into());
                    }
                    heap.objects.old.index.index_mapping(entries, ranks);
                }
                other => {
                    if let Some((_, ranks)) = other && *ranks != groups.0[..] {
                        return Err("invalid object ranks".into());
                    }
                    heap.objects.old.index.index_mapping(
                        OwnerEntries::Addresses(starts.into_boxed_slice().into()), groups.0.into_boxed_slice().into());
                }
            }
            Ok(())
        };
        if np + no >= 65536 && std::thread::available_parallelism().is_ok_and(|n| n.get() > 1) {
            std::thread::scope(|scope| -> Result<(), String> {
                let worker = scope.spawn(prepare);
                let result = link(&code, &mut unit, &mut pins, &mut versions);
                worker.join().expect("heap index worker")?;
                result
            })?;
        } else {
            link(&code, &mut unit, &mut pins, &mut versions)?;
            prepare()?;
        }
        if pinned == 0 || pinned != pins.len() {
            return Err("core pinned count mismatch".into());
        }
        pins[0] = heap.nil();
        let linked_len = unit_len.checked_sub(unit.len()).ok_or("invalid linked unit")?;
        let unit = unit.to_vec();
        let linked = if linked_len == unit_len {
            code
        } else {
            let code = Arc::try_unwrap(code).map_err(|_| "retained partial image")?;
            drop(code);
            unsafe { mapping.range(base + HEADER * 8, linked_len).map(Arc::new)? }
        };
        // Pairs have a fixed stride. Variable-size objects already have
        // file-ordered addresses in the collector's index. Neither needs
        // another full-size vector just to decode the saved references.
        let first = heap.mapped.as_ptr().expose_provenance();
        let pairs = first + LIST_TAG as usize;
        let starts = &heap.objects.old.index;
        if !entries.words.is_empty() {
            let base = first.checked_sub(pinned * STRIDE).ok_or("bad hash base")?;
            let groups = match (embedded_app, saved_ranks) {
                (true, Some(ranks)) => ranks,
                (_, saved_ranks) => {
                    let mut keys = (0..np).map(|i| pairs + i * STRIDE)
                        .chain((0..no).filter_map(|i| starts.initial_key(i)));
                    let mut groups = BlockRanks::default();
                    for (i, (offset, hash)) in entries.iter().enumerate() {
                        let address = base.checked_add(offset).ok_or("bad hash offset")?;
                        if hash == 0 || hash > u32::MAX as usize || !keys.any(|v| v == address) {
                            return Err("invalid saved identity".into());
                        }
                        groups.append(offset, i);
                    }
                    if let Some(table) = saved_ranks {
                        if *table != groups.0[..] {
                            return Err("invalid hash ranks".into());
                        }
                        table
                    } else {
                        groups.0.into_boxed_slice().into()
                    }
                }
            };
            heap.identity.saved = Some(Box::new(SavedHashes { base, groups, entries }));
        }
        let actual = pins[0] & !15;
        let objects = &mut heap.objects.old.saved[..repair.1];
        let cells = &mut heap.mapped[..repair.0];
        let decode = |v: usize| {
            if pointer(v) {
                let i = v >> 4;
                let value = if i < pinned {
                    pins.get(i).copied()
                } else if i - pinned < np {
                    Some(pairs + (i - pinned) * STRIDE)
                } else {
                    starts.initial_key(i - pinned - np)
                };
                value
                    .filter(|id| id & 15 == v & 15)
                    .ok_or("bad core reference")
            } else {
                Ok(v)
            }
        };
        // Avoid copy-on-write faults for runs of immediate values.
        let relocate = |word: &mut usize| -> Result<(), String> {
            let v = *word;
            if pointer(v) {
                if direct && v >= storage::PREFERRED {
                    if stationary {
                        return Ok(());
                    }
                    let delta = v.checked_sub(source).ok_or("bad mapped address")?;
                    if tags.get(delta / STRIDE) != Some(&((v & 15) as u8)) {
                        return Err("bad mapped reference".into());
                    }
                    if source != actual {
                        *word = actual + delta;
                    }
                } else if symbols != 0 && v >= storage::SYMBOL_BASE {
                    let delta = v - storage::SYMBOL_BASE;
                    if delta / STRIDE >= symbols || delta % STRIDE != HEAP_TAG as usize {
                        return Err("invalid pinned symbol".into());
                    }
                    if !stationary {
                        *word = decode(delta + STRIDE)?;
                    }
                } else {
                    if direct && v >> 4 >= pinned {
                        return Err("invalid external reference".into());
                    }
                    *word = decode(v)?
                }
            }
            Ok(())
        };
        // Preferred mappings may leave only short prefixes to repair.
        // Avoid starting a pair of threads per CPU for a few pages each.
        const MIN_CHUNK: usize = 16 * 1024;
        let threads = if cells.len() + objects.len() <= MIN_CHUNK {
            1
        } else {
            std::thread::available_parallelism().map_or(1, |n| n.get())
        };
        let first_body = pinned.checked_sub(versions.len()).ok_or("invalid body count")?;
        let fix_object = |span: &mut Span| -> Result<(), String> {
            if let Some(b) = span.slots_mut() {
                for i in Object::slot_bounds(b[0].0[0]) {
                    let x = &mut b[i / 2].0[i % 2];
                    relocate(x)?;
                }
                if b[0].0[0] as u32 == CALLABLE_LAYOUT {
                    // Saved closure bodies are pinned ordinals even in
                    // direct images. Check the tag and the callable suffix.
                    let encoded = b[2].0[0];
                    let body = decode(encoded)?;
                    if encoded & 15 != CALLABLE_TAG as usize {
                        return Err("unknown closure body".into());
                    }
                    let index = (encoded >> 4).checked_sub(first_body).ok_or("unknown closure body")?;
                    b[0].0[1] = stub;
                    b[1].0[1] = *versions.get(index).ok_or("unknown closure body")?;
                    b[2].0[0] = body;
                }
            }
            Ok(())
        };
        if threads == 1 {
            for pair in cells.iter_mut() {
                relocate(pair.0.get_mut())?;
                relocate(pair.1.get_mut())?;
            }
            objects.iter_mut().try_for_each(fix_object)?;
        } else {
            std::thread::scope(|scope| -> Result<(), String> {
                let pairs = cells.len().div_ceil(threads).max(MIN_CHUNK);
                let per = objects.len().div_ceil(threads).max(MIN_CHUNK);
                let mut workers = Vec::new();
                for chunk in cells.chunks_mut(pairs) {
                    let relocate = &relocate;
                    workers.push(scope.spawn(move || {
                        chunk.iter_mut().try_for_each(|p| {
                            relocate(p.0.get_mut())?;
                            relocate(p.1.get_mut())
                        })
                    }));
                }
                for chunk in objects.chunks_mut(per) {
                    let fix_object = &fix_object;
                    workers.push(scope.spawn(move || chunk.iter_mut().try_for_each(fix_object)));
                }
                workers.into_iter().try_for_each(|w| w.join().expect("relocation worker"))
            })?;
        }
        for (key, hash) in external.iter() {
            heap.identity.insert(decode(key)?, hash as u32);
        }
        for pair in links.iter() {
            heap.weak.insert(decode(pair[0])?, decode(pair[1])?);
        }
        let roots = roots
            .iter()
            .copied()
            .map(decode)
            .collect::<Result<_, _>>()?;
        file.seek(SeekFrom::Start((base + len) as u64))
            .map_err(|e| e.to_string())?;
        Ok((Restored { heap, linked }, roots, unit))
    }
}

#[cfg(test)]
mod tests {
    #[cfg(target_family = "wasm")]
    use crate::host as std;
    use super::*;

    #[test]
    fn saved_hashes_clear_without_changing_their_keys() {
        for mut row in [vec![0xffff_ffff_ffff_fff3], vec![0x1_0000_0003, 0xffff_ffff]] {
            let (key, hash) = HashRows::unpack(&row);
            assert_eq!(hash, u32::MAX as usize);
            HashRows::clear(&mut row);
            assert_eq!(HashRows::unpack(&row), (key, 0));
        }
    }

    #[test]
    fn reject_identity_at_interior_block_even_with_valid_checksum() {
        use std::io::Read;
        let path = std::env::temp_dir().join(format!("egcl-hash-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut heap = ConsSpace::new(32);
        let vector = heap.vector(8, 0).unwrap();
        heap.identity_hash(vector).unwrap();
        heap.dump(&mut file, "same", &[], &[heap.nil()], &[vector]).unwrap();
        file.rewind().unwrap();
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes).unwrap();
        let at = (HEADER + 1) * 8;
        let key = usize::from_le_bytes(bytes[at..at + 8].try_into().unwrap());
        bytes[at..at + 8].copy_from_slice(&(key + STRIDE).to_le_bytes());
        let sum = checksum(&bytes[16..]);
        bytes[8..16].copy_from_slice(&sum.to_le_bytes());
        file.rewind().unwrap();
        file.write_all(&bytes).unwrap();
        file.rewind().unwrap();
        let result = unsafe {
            heap.restore(&mut file, Source::Checked("same"), vec![heap.nil()], 0, Vec::new(), |_, _, _, _| Ok(()))
        };
        assert_eq!(result.err().as_deref(), Some("invalid saved identity"));
    }

    #[test]
    fn large_heap_waits_for_final_pins_and_propagates_link_errors() {
        let path = std::env::temp_dir().join(format!("egcl-overlap-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut h = ConsSpace::new(65536);
        let mut root = h.nil();
        for _ in 0..65536 {
            root = h.cons(0x1007, root).unwrap();
        }
        h.dump(&mut file, "same", b"body", &[h.nil(), 0x1007], &[root]).unwrap();
        file.rewind().unwrap();
        let failed = unsafe {
            h.restore(&mut file, Source::Checked("same"), vec![h.nil()], 0, Vec::new(),
                |_, _, _, _| Err("link failed".into()))
        };
        assert_eq!(failed.err().as_deref(), Some("link failed"));
        assert_eq!(h.fields(root).unwrap().0, 0x1007);
        file.rewind().unwrap();
        let (image, roots, unit) = unsafe {
            h.restore(&mut file, Source::Checked("same"), vec![h.nil()], 0, Vec::new(), |_, code, pins, _| {
                assert_eq!(*code, b"body");
                pins.push(0x3007);
                *code = &code[1..];
                Ok(())
            })
        }.unwrap();
        assert_eq!(unit, b"ody");
        // Keep both images alive. At least one has to move. Check every
        // internal pointer, the final NIL and the external reference.
        file.rewind().unwrap();
        let (second, other, _) = unsafe {
            h.restore(&mut file, Source::Embedded("same"), vec![h.nil(), 0x5007], 0, Vec::new(),
                |_, _, _, _| Ok(()))
        }.unwrap();
        assert_ne!(image.heap().nil(), second.heap().nil());
        for (heap, mut list, pin) in [(image.heap(), roots[0], 0x3007), (second.heap(), other[0], 0x5007)] {
            assert_eq!(heap.fields(heap.nil()), Some((heap.nil(), heap.nil())));
            for _ in 0..65536 {
                let (car, cdr) = heap.fields(list).unwrap();
                assert_eq!(car, pin);
                list = cdr;
            }
            assert_eq!(list, heap.nil());
        }
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn relocate_saved_symbols_and_reject_out_of_range_indices() {
        use std::io::Read;
        let path = std::env::temp_dir().join(format!("egcl-symbols-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut heap = ConsSpace::new(65536);
        // Pins are opaque words. Simulate a symbol at its preferred address.
        let symbol = storage::SYMBOL_BASE + HEAP_TAG as usize;
        let mut root = heap.nil();
        for _ in 0..65536 {
            root = heap.cons(symbol, root).unwrap();
        }
        heap.dump(&mut file, "same", &[], &[heap.nil(), symbol], &[root]).unwrap();
        file.rewind().unwrap();
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes[..8], DIRECT.to_le_bytes());
        let counts = HEADER * 8 + STRIDE;
        assert_eq!(bytes[counts..counts + STRIDE], [0; STRIDE]);
        for (source, pin) in [(Source::Embedded("same"), 0x4007), (Source::Checked("same"), symbol)] {
            file.rewind().unwrap();
            let (image, roots, _) = unsafe {
                heap.restore(&mut file, source, vec![heap.nil(), pin], 0,
                    Vec::new(), |_, _, _, _| Ok(()))
            }.unwrap();
            let mut list = roots[0];
            for _ in 0..65536 {
                let (car, cdr) = image.heap().fields(list).unwrap();
                assert_eq!(car, pin);
                list = cdr;
            }
            assert_eq!(list, image.heap().nil());
        }
        let at = counts + STRIDE;
        assert_eq!(bytes[at..at + 8], symbol.to_le_bytes());
        bytes[at..at + 8].copy_from_slice(&(symbol + STRIDE).to_le_bytes());
        let sum = checksum(&bytes[16..]);
        bytes[8..16].copy_from_slice(&sum.to_le_bytes());
        file.rewind().unwrap();
        file.write_all(&bytes).unwrap();
        file.rewind().unwrap();
        let result = unsafe {
            heap.restore(&mut file, Source::Checked("same"), vec![heap.nil(), symbol], 0,
                Vec::new(), |_, _, _, _| Ok(()))
        };
        assert_eq!(result.err().as_deref(), Some("invalid pinned symbol"));
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn reject_prelinked_interior_pointer_even_with_valid_checksum() {
        use std::io::Read;
        let path = std::env::temp_dir().join(format!("egcl-direct-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut heap = ConsSpace::new(65536);
        let vector = heap.vector(8, 0).unwrap();
        let mut root = heap.nil();
        for _ in 0..65536 {
            root = heap.cons(vector, root).unwrap();
        }
        heap.dump(&mut file, "same", &[], &[heap.nil()], &[root]).unwrap();
        file.rewind().unwrap();
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes[..8], DIRECT.to_le_bytes());
        // Only internal pointers. The loader can leave every field alone
        // on exact placement. A second live mapping forces full relocation.
        let mut images = Vec::new();
        for _ in 0..2 {
            file.rewind().unwrap();
            let (image, roots, _) = unsafe {
                heap.restore(&mut file, Source::Embedded("same"), vec![heap.nil()], 0, Vec::new(), |_, _, _, _| Ok(()))
            }.unwrap();
            let h = image.heap();
            let mut list = roots[0];
            for _ in 0..65536 {
                let (car, cdr) = h.fields(list).unwrap();
                assert_eq!(h.element(car, 7), Some(0));
                list = cdr;
            }
            assert_eq!(list, h.nil());
            images.push(image);
        }
        drop(images);
        // Even the embedded path must bound the fixup ranges before
        // slicing. The list and vector have no external references.
        let counts = HEADER * 8 + STRIDE;
        assert_eq!(bytes[counts..counts + STRIDE], [0; STRIDE]);
        for offset in [counts, counts + 8] {
            file.seek(SeekFrom::Start(offset as u64)).unwrap();
            file.write_all(&usize::MAX.to_le_bytes()).unwrap();
            file.rewind().unwrap();
            let result = unsafe {
                heap.restore(&mut file, Source::Embedded("same"), vec![heap.nil()], 0,
                    Vec::new(), |_, _, _, _| Ok(()))
            };
            assert_eq!(result.err().as_deref(), Some("invalid repair prefix"));
            file.seek(SeekFrom::Start(offset as u64)).unwrap();
            file.write_all(&0usize.to_le_bytes()).unwrap();
        }
        // One root, padding, then NIL. Move the first CAR inside the vector.
        let at = HEADER * 8 + 2 * STRIDE;
        let car = usize::from_le_bytes(bytes[at..at + 8].try_into().unwrap());
        assert!(car >= storage::PREFERRED);
        bytes[at..at + 8].copy_from_slice(&(car + STRIDE).to_le_bytes());
        let sum = checksum(&bytes[16..]);
        bytes[8..16].copy_from_slice(&sum.to_le_bytes());
        file.rewind().unwrap();
        file.write_all(&bytes).unwrap();
        file.rewind().unwrap();
        let result = unsafe {
            heap.restore(&mut file, Source::Checked("same"), vec![heap.nil()], 0, Vec::new(), |_, _, _, _| Ok(()))
        };
        assert_eq!(result.err().as_deref(), Some("bad mapped reference"));
    }

    #[test]
    fn mapped_starts_survive_compaction_and_reject_interior_addresses() {
        check_compaction(150, Source::Checked("same"));
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn saved_directories_survive_compaction() {
        check_compaction(65536, Source::Embedded("same"));
        // An odd row count leaves both the last half-word and the final
        // block of the owner directory partially filled.
        check_compaction(65537, Source::Checked("same"));
    }

    fn check_compaction(n: usize, source: Source<'_>) {
        let path = std::env::temp_dir().join(format!("egcl-index-{n}-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut h = ConsSpace::new(16);
        let roots: Vec<_> = (0..n)
            .map(|i| h.vector(if i == 80 { 512 } else { 6 }, i * 2).unwrap())
            .collect();
        let hashes: Vec<_> = roots.iter().map(|&v| h.identity_hash(v).unwrap()).collect();
        h.dump_image(&mut file, "same", &[], &[h.nil()], &roots, true, None).unwrap();
        if n >= 65536 {
            use std::io::Read;
            file.rewind().unwrap();
            let mut magic = [0; 8];
            file.read_exact(&mut magic).unwrap();
            assert_eq!(magic, COMPACT.to_le_bytes());
        }
        file.rewind().unwrap();
        let (image, roots, _) = unsafe {
            h.restore(&mut file, source, vec![h.nil()], 0, Vec::new(), |_, _, _, _| Ok(()))
        }.unwrap();
        image.install(&mut h);
        for &key in &roots {
            assert!(!h.objects.old.index.contains_key(&(key + STRIDE)));
            assert!(!h.objects.old.index.contains_key(&(key ^ 2)));
            assert_eq!(h.identity.get(key + STRIDE), None);
            assert_eq!(h.identity.get(key ^ 2), None);
        }
        // Promote a new vector after the saved prefix. An earlier deletion
        // must renumber the suffix as well as the surviving image objects.
        let mut all = roots.clone();
        all.push(h.vector(8, 0).unwrap());
        h.collect(&mut all, false).unwrap();
        h.collect(&mut all, false).unwrap();
        let promoted = all.pop().unwrap();
        assert_eq!(h.objects.old.index.get(&promoted), Some(n));
        let mut keep: Vec<_> = roots.iter().copied().enumerate()
            .filter_map(|(i, key)| (i % 3 != 0).then_some(key)).collect();
        keep.push(promoted);
        h.collect(&mut keep, true).unwrap();
        for (i, &key) in roots.iter().enumerate() {
            assert_eq!(h.objects.old.index.contains_key(&key), i % 3 != 0);
            assert_eq!(h.identity.get(key), (i % 3 != 0).then_some(hashes[i]));
            if i % 3 != 0 {
                assert!(!h.objects.old.index.contains_key(&(key + STRIDE)));
                assert!(!h.objects.old.index.contains_key(&(key ^ 8)));
                assert_eq!(h.element(key, 0), Some(i * 2));
                assert_eq!(h.objects.old.key(h.objects.old.index.get(&key).unwrap()), key);
            }
        }
        let last = keep.len() - 1;
        assert_eq!(h.objects.old.index.get(&promoted), Some(last));
        // Simulate native writes on either side of the boundary. The card
        // index must repair both references when the young pair moves.
        let young = h.cons(42, h.nil()).unwrap();
        for i in [0, last] {
            let slot = &mut h.objects.old.slots_mut(i).unwrap()[1].0[0];
            *slot = young;
            let card = (std::ptr::from_mut(slot).addr() >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
            unsafe { *h.objects.slot_cards.base().add(card) = 1 };
        }
        h.collect(&mut keep, false).unwrap();
        let moved = h.element(promoted, 0).unwrap();
        assert_ne!(moved, young);
        assert_eq!(h.fields(moved).unwrap().0, 42);
        assert_eq!(h.element(h.objects.old.key(0), 0), Some(moved));
        h.collect(&mut [promoted], true).unwrap();
        assert_eq!(h.objects.old.index.get(&promoted), Some(0));
        assert_eq!(h.fields(h.element(promoted, 0).unwrap()).unwrap().0, 42);
        h.collect(&mut [], true).unwrap();
        assert!(roots.iter().all(|key| !h.objects.old.index.contains_key(key)));
        assert!(roots.iter().all(|&key| h.identity.get(key).is_none()));
    }

    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    #[test]
    fn reject_corrupt_directories_even_with_valid_checksums() {
        use std::io::Read;
        let path = std::env::temp_dir().join(format!("egcl-directory-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let mut h = ConsSpace::new(65536);
        let vector = h.vector(8, 0).unwrap();
        h.identity_hash(vector).unwrap();
        let mut root = h.nil();
        for _ in 0..65536 {
            root = h.cons(vector, root).unwrap();
        }
        h.dump(&mut file, "same", &[], &[h.nil()], &[root]).unwrap();
        file.rewind().unwrap();
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes).unwrap();
        // One root, one hash, padding, then hash ranks. One object,
        // one row of object ranks and a two-block footer end the image.
        for (at, expected) in [
            (HEADER * 8 + 2 * STRIDE, "invalid hash ranks"),
            (bytes.len() - 4 * STRIDE, "bad owner address"),
            (bytes.len() - 3 * STRIDE, "invalid object ranks"),
            (bytes.len() - 2 * STRIDE, "bad leaf group"),
            (bytes.len() - 2 * STRIDE + 8, "bad owner directory"),
            (bytes.len() - 8, "bad owner directory"),
        ] {
            bytes[at] ^= 1;
            let sum = checksum(&bytes[16..]);
            bytes[8..16].copy_from_slice(&sum.to_le_bytes());
            file.rewind().unwrap();
            file.write_all(&bytes).unwrap();
            file.rewind().unwrap();
            let result = unsafe {
                h.restore(&mut file, Source::Checked("same"), vec![h.nil()], 0,
                    Vec::new(), |_, _, _, _| Ok(()))
            };
            assert_eq!(result.err().as_deref(), Some(expected));
            bytes[at] ^= 1;
        }
    }

    #[test]
    fn reject_objects_without_room_for_their_headers() {
        let path = std::env::temp_dir().join(format!("egcl-count-{}", std::process::id()));
        let mut file = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        let h = ConsSpace::new(16);
        // A valid checksum and one pinned NIL, but zero payload blocks.
        for (pairs, objects) in [(1, 0), (0, 1)] {
            let header = [
                MAGIC, 0, checksum(b"same"), 0, 1, 0, pairs, objects, 0, 0, HEADER * 8, 0,
            ];
            let mut bytes: Vec<u8> = header.into_iter().flat_map(usize::to_ne_bytes).collect();
            let sum = checksum(&bytes[16..]);
            bytes[8..16].copy_from_slice(&sum.to_ne_bytes());
            file.rewind().unwrap();
            file.write_all(&bytes).unwrap();
            file.rewind().unwrap();
            let result = unsafe {
                h.restore(&mut file, Source::Checked("same"), vec![h.nil()], 0, Vec::new(), |_, _, _, _| Ok(()))
            };
            assert_eq!(result.err().as_deref(), Some("invalid core object count"));
        }
    }

    #[test]
    fn private_mappings_preserve_cycles_hashes_and_remember_young_edges() {
        let path = std::env::temp_dir().join(format!("egcl-image-{}", std::process::id()));
        let mut file = File::options()
            .create_new(true)
            .read(true)
            .write(true)
            .open(&path)
            .unwrap();
        std::fs::remove_file(path).unwrap();
        let mut h = ConsSpace::new(16);
        h.objects.configure_compiler();
        let text = h.string("Evergreen").unwrap();
        let cell = h.cons(text, h.nil()).unwrap();
        let vector = h.vector(2, cell).unwrap();
        let object = h.instance(FIRST_INSTANCE_LAYOUT, &[vector]).unwrap();
        assert!(h.store(cell, true, object));
        let id = h.identity_hash(cell).unwrap();
        let vector_id = h.identity_hash(vector).unwrap();
        let pinned = 0x1007;
        let pin_hash = h.ensure_hash(pinned);
        let nil_hash = h.identity_hash(h.nil()).unwrap();
        let closure = h.objects.closure(1234, cell, 42, 0x2003).unwrap();
        let octets = h.objects.octets(16, 0x17).unwrap();
        let doubles = h.objects.doubles(3, cell as u64).unwrap();
        let mixed = h.objects.instance_with_raw(FIRST_INSTANCE_LAYOUT + 1, &[cell, cell], 1).unwrap();
        let words = h.objects.u16s(5, 0xabcd).unwrap();
        let roots = [
            cell,
            vector,
            object,
            closure,
            octets,
            pinned,
            h.nil(),
            doubles,
            mixed,
            words,
            h.objects.i16s(9, i16::MIN).unwrap(),
        ];
        // A reachable token must not pull its referent into the image.
        let dead = h.vector(1, 42).unwrap();
        let token = h.cons(h.nil(), h.nil()).unwrap();
        assert!(h.register_weak(cell, vector));
        assert!(h.register_weak(token, dead));
        let mut roots = roots.to_vec();
        roots.push(token);
        h.dump(
            &mut file,
            "same",
            b"code",
            &[h.nil(), pinned, 0x2003],
            &roots,
        )
        .unwrap();
        file.rewind().unwrap();
        // The last pin is tagged as a callable but has no version entry.
        let missing = unsafe {
            h.restore(&mut file, Source::Checked("same"), vec![h.nil(), 0x4007, 0x3003],
                9876, Vec::new(), |_, _, _, _| Ok(()))
        };
        assert_eq!(missing.err().as_deref(), Some("unknown closure body"));
        let mut load = |pin, build| {
            file.rewind().unwrap();
            unsafe {
                h.restore(
                    &mut file,
                    Source::Checked(build),
                    vec![h.nil(), pin, 0x3003],
                    9876,
                    vec![55],
                    |_, _, _, _| Ok(()),
                )
            }
        };
        assert!(load(0x4007, "different").is_err());
        let (image, mut a, code) = load(0x4007, "same").unwrap();
        let (second, b, _) = load(0x5007, "same").unwrap();
        let other = second.heap();
        assert_eq!(h.fields(cell), Some((text, object)));
        assert_eq!(image.heap().old_capacity_bytes(), 0);
        let mut first = h;
        let old = first.promote(Pair::default());
        assert!(first.store(word(first.old_pair(old)), false, cell));
        assert_eq!(first.cards[0].load(Ordering::Relaxed), 1);
        let buffers = |h: &ConsSpace| {
            (
                h.young.as_ptr(),
                h.spare.as_ptr(),
                h.old.as_ptr(),
                h.old.capacity(),
            )
        };
        let reserved = buffers(&first);
        image.install(&mut first);
        assert_eq!(buffers(&first), reserved);
        assert!(first.old.is_empty());
        assert_eq!(first.nursery_bytes(), 0);
        assert_eq!(first.occupied.len(), first.mapped.len());
        assert_eq!(first.cards[0].load(Ordering::Relaxed), 0);
        assert!(first.objects.compiler_heap());
        assert!(first.young_hashes.is_empty());
        assert_eq!(code, b"code");
        assert_ne!(a[0], b[0]);
        assert_ne!(a[1], b[1]);
        // Check both independent mappings before any lookup can assign
        // a missing identity. No bucket from the dumping heap is reusable.
        for (heap, roots) in [(&first, &a), (other, &b)] {
            assert_eq!(heap.weak_value(roots[0]), Some(roots[1]));
            assert_eq!(heap.weak_value(*roots.last().unwrap()), None);
            assert_eq!(heap.identity.get(roots[0]), Some(id));
            assert_eq!(heap.identity.get(roots[1]), Some(vector_id));
            assert_eq!(heap.identity.get(roots[5]), Some(pin_hash));
            assert_eq!(heap.identity.get(roots[6]), Some(nil_hash));
        }
        assert_eq!(first.identity_hash(a[0]), Some(id));
        assert_eq!(first.identity_hash(first.nil()), Some(nil_hash));
        assert_eq!(first.ensure_hash(a[5]), pin_hash);
        assert_eq!((a[5], b[5]), (0x4007, 0x5007));
        assert_eq!(first.fields(a[0]).unwrap().1, a[2]);
        assert_eq!(first.slot(a[2], 0), Some(a[1]));
        assert_eq!(first.element(a[1], 1), Some(a[0]));
        let View::Slots(c) = first.objects.view(a[3]).unwrap() else {
            panic!()
        };
        assert_eq!((c[0].0[1], c[1].0, c[2].0[0]), (9876, [a[0], 55], 0x3003));
        let View::PackedVector(v) = first.objects.view(a[4]).unwrap() else {
            panic!()
        };
        assert_eq!(v[1].0, [usize::from_ne_bytes([0x17; 8]); 2]);
        let View::PackedVector(d) = first.objects.view(a[7]).unwrap() else {
            panic!()
        };
        // Raw payloads that look exactly like old cons pointers must not relocate.
        assert_eq!(d[1].0, [cell; 2]);
        assert_eq!(d[2].0, [cell, 0]);
        let View::PackedVector(words) = first.objects.view(a[9]).unwrap() else {
            panic!()
        };
        assert_eq!(words[0].0[1], 5 << 1);
        assert_eq!(words[1].0[0], 0xabcd_abcd_abcd_abcd);
        assert_eq!(words[1].0[1].to_ne_bytes()[..2], 0xabcdu16.to_ne_bytes());
        let View::PackedVector(samples) = first.objects.view(a[10]).unwrap() else {
            panic!()
        };
        assert_eq!(samples.len(), 3); // One header block and two blocks of eight halfwords.
        assert_eq!(samples[0].0[0] as u32, I16_VECTOR_LAYOUT);
        assert_eq!(samples[0].0[1], 9 << 1);
        assert_eq!(samples[1].0, [0x8000_8000_8000_8000; 2]);
        assert_eq!(samples[2].0[0].to_ne_bytes()[..2], i16::MIN.to_ne_bytes());
        let View::Slots(s) = first.objects.view(a[8]).unwrap() else {
            panic!()
        };
        assert_eq!(s[0].0[1], a[0]);
        assert_eq!(s[1].0[0], cell);
        assert!(first.instance(FIRST_INSTANCE_LAYOUT + 1, &[0, 0]).is_none());
        let young = first.cons(84, first.nil()).unwrap();
        assert!(first.store(a[0], false, young));
        // Simulate a generated store into the restored private mapping.
        let i = first.objects.old.index.get(&a[1]).unwrap();
        let slot = &mut first.objects.old.slots_mut(i).unwrap()[1].0[0];
        *slot = young;
        let card = (std::ptr::from_mut(slot).addr() >> SLOT_CARD_SHIFT) & SLOT_CARD_MASK as usize;
        unsafe { *first.objects.slot_cards.base().add(card) = 1 };
        assert!(first.collect(&mut a, false).unwrap().scanned_cards >= 2);
        let moved = first.fields(a[0]).unwrap().0;
        assert_ne!(moved, young);
        assert_eq!(first.element(a[1], 0), Some(moved));
        first.collect(&mut a, true).unwrap();
        let promoted = first.fields(a[0]).unwrap().0;
        assert_eq!(first.tenured(promoted), Some(first.mapped.len()));
        assert_eq!(first.element(a[1], 0), Some(promoted));
        assert_eq!(first.fields(promoted), Some((84, first.nil())));
        first.collect(&mut [], true).unwrap();
        assert_eq!(first.fields(a[0]), None);
        assert_eq!(first.identity.get(a[0]), None);
        assert_eq!(first.identity.get(a[1]), None);
        assert_eq!(other.identity.get(b[0]), Some(id));
        assert_eq!(other.identity.get(b[1]), Some(vector_id));
        assert_eq!(first.identity_hash(a[1]), None);
        drop(first);
        assert_eq!(other.element(b[1], 0), Some(b[0]));
        assert_eq!(
            other.string_value(other.fields(b[0]).unwrap().0).as_deref(),
            Some("Evergreen")
        );
    }
}
