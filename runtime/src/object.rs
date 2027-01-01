// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Internal bootstrap object transport, distinct from the persistent FASL.
use crate::{
    abi::*,
    verify::{self, Frame, Location, Map, Site, Target},
};
use std::collections::{HashMap, HashSet};

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
pub(crate) mod saved;
mod arm64;
pub(crate) use arm64::relative_branch as arm64_branch;
mod ppc64le;
mod risc;
mod s390x;
#[cfg_attr(not(target_family = "wasm"), allow(dead_code))]
pub(crate) mod wasm64;

#[derive(Debug, PartialEq, Eq)]
pub enum LoadError {
    Format,
    Bounds,
    Abi(verify::Error),
    Fixup,
    Resume,
    Memory,
    Undefined(u32),
    Stale,
}

pub(crate) enum Destination {
    Local(u32),
    Slot(u32),
    Symbol(u32),
    String(u32),
    Literal(u32),
    Resume(u32, Phase, Option<u32>),
    ReturnBarrier(u32),
    Inline(InlineTarget),
    Expected(u32, u32),
    Profile { kind: u32, operation: u32 },
}

#[derive(Debug, Clone, Copy, Hash, PartialEq, Eq)]
pub enum Phase {
    Before,
    AfterCall,
    AfterPoll,
}

// Most operations are numbered densely. Size the mask by the verified
// record count, never by an operation supplied by the object.
struct ResumeKeys {
    masks: Vec<u8>,
    sparse: HashSet<(u32, Phase)>,
}

impl ResumeKeys {
    fn new(states: u32) -> Self {
        Self {
            masks: vec![0; states as usize + 1],
            sparse: HashSet::new(),
        }
    }

    fn insert(&mut self, operation: u32, phase: Phase) -> bool {
        let Some(mask) = self.masks.get_mut(operation as usize) else {
            return self.sparse.insert((operation, phase));
        };
        let bit = 1 << phase as u8;
        let fresh = *mask & bit == 0;
        *mask |= bit;
        fresh
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Resume {
    pub operation: u32,
    pub phase: Phase,
    pub pc: u32,
    /// An assigned continuation with no canonical primary-result store.
    pub primary_register: Option<u8>,
    pub(crate) packet: bool,
    pub(crate) direct_bind: bool,
    pub(crate) live_results: bool,
    #[cfg(target_arch = "aarch64")]
    pub(crate) slot: Option<u32>,
    pub(crate) direct_call: Option<(u32, u32)>,
}

#[derive(Debug, PartialEq)]
pub(crate) struct Checkpoint {
    pub operation: u32,
    pub phase: Phase,
    pub return_pc: u32,
    pub landing: u32,
}

/// A logical activation at an exact poll return address. Equal PCs
/// form a chain from the physical caller to the innermost callee.
/// Diagnostic only: never used for root enumeration or control transfer.
#[derive(PartialEq)]
pub(crate) struct InlineSite {
    pub pc: u32,
    pub definition: u32,
    pub operation: u32,
}

impl Metadata {
    /// The private helper arena can read its records directly from a saved
    /// image. Normal verified objects keep the original vector interface.
    pub fn resume_points(&self) -> impl Iterator<Item = Resume> + '_ {
        let iter = self.resumes.iter().copied();
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let iter = iter.chain(self.saved_resumes.iter().flat_map(|r| r.iter()));
        iter
    }
}

#[derive(PartialEq)]
pub struct Metadata {
    pub(crate) inline_polls: Vec<InlineSite>,
    pub osr_sources: Vec<crate::osr::Entry>,
    pub osr_entries: Vec<crate::osr::Entry>,
    pub(crate) checkpoints: Vec<Checkpoint>,
    pub definition: u32,
    pub revision: u32,
    pub arity: std::ops::RangeInclusive<u32>,
    pub rest_start: Option<u32>,
    pub frame: Frame,
    pub returns: Vec<u32>,
    /// Empty for dense frames, otherwise one tagged-home bitmap per return PC.
    pub return_masks: Vec<u64>,
    /// Empty for dense frames, otherwise one physical slot bitmap per poll PC.
    pub poll_masks: Vec<u64>,
    pub polls: Vec<u32>,
    pub resumes: Vec<Resume>,
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub(crate) saved_resumes: Option<Box<saved::Records>>,
}

fn read_inline_polls(
    r: &mut Reader<'_>,
    rows: usize,
    polls: &[u32],
) -> Result<Vec<InlineSite>, LoadError> {
    let mut chain = Vec::new();
    let mut previous = None;
    let mut depth = 0;
    for _ in 0..rows {
        let pc = r.word()?;
        let definition = r.word()?;
        let operation = r.word()?;
        if previous != Some(pc) {
            if depth == 1
                || previous.is_some_and(|last| last > pc)
                || polls.binary_search(&pc).is_err()
            {
                return Err(LoadError::Format);
            }
            previous = Some(pc);
            depth = 0;
        }
        depth += 1;
        if depth > 16 || definition == 0 || operation == 0 {
            return Err(LoadError::Format);
        }
        chain.push(InlineSite {
            pc,
            definition,
            operation,
        });
    }
    if depth == 1 {
        return Err(LoadError::Format);
    }
    Ok(chain)
}

pub struct Verified<'a> {
    /// The instruction set the text was verified against.
    pub(crate) target: Target,
    pub(crate) metadata: Metadata,
    pub(crate) text: &'a [u8],
    pub(crate) patches: Vec<(u32, Destination)>,
}

struct Reader<'a>(&'a [u8]);
impl Reader<'_> {
    // Fixups and states have the same field widths. Decode both forms
    // before the common relocation and continuation checks.
    #[inline(always)]
    fn record(&mut self, compact: bool) -> Result<(u32, u32, u32), LoadError> {
        if !compact {
            return Ok((self.word()?, self.word()?, self.word()?));
        }
        let (&[a, b, kind, c, d], rest) = self.0.split_first_chunk().ok_or(LoadError::Bounds)?;
        self.0 = rest;
        Ok((
            u16::from_le_bytes([a, b]).into(),
            kind.into(),
            u16::from_le_bytes([c, d]).into(),
        ))
    }

    fn word(&mut self) -> Result<u32, LoadError> {
        let (word, rest) = self.0.split_first_chunk().ok_or(LoadError::Bounds)?;
        self.0 = rest;
        Ok(u32::from_le_bytes(*word))
    }
}

/// Little-endian instruction words. A trailing partial word is dropped.
pub(crate) fn words(text: &[u8]) -> Vec<u32> {
    text.chunks_exact(4)
        .map(|w| u32::from_le_bytes(w.try_into().unwrap()))
        .collect()
}

/// Fixup kinds below those abi/schema.sexp names.
mod fixup {
    /// A PC-relative branch to a local label.
    pub const LOCAL: u32 = 0;
    /// The callable slot of a named call.
    pub const CALL_SLOT: u32 = 1;
    pub const SYMBOL: u32 = 2;
    /// The exact return address passed to poll or runtime_error.
    pub const POLL_RETURN: u32 = 3;
    /// A specialized exit to the Before state of the pinned T1 body.
    pub const DEOPT: u32 = 4;
    /// An inline guard's callee slot, and the expected callable that
    /// must follow it.
    pub const GUARD_SLOT: u32 = 5;
    pub const GUARD_EXPECTED: u32 = 6;
    /// The exact return address passed to a checkpoint probe at a Before
    /// or an AfterCall state.
    pub const CHECKPOINT_BEFORE: u32 = 7;
    pub const CHECKPOINT_AFTER_CALL: u32 = 8;
    pub const STRING: u32 = 9;
    pub const LITERAL: u32 = 10;
}

/// The destination of a root load of KIND.
fn root(kind: u32, value: u32) -> Destination {
    match kind {
        fixup::SYMBOL => Destination::Symbol(value),
        fixup::STRING => Destination::String(value),
        fixup::LITERAL => Destination::Literal(value),
        _ => Destination::Slot(value),
    }
}

/// Resume state kinds.
mod state {
    pub const BEFORE: u32 = 0;
    pub const AFTER_CALL: u32 = 1;
    pub const AFTER_POLL: u32 = 2;
    /// A T1 loop header, an OSR source at its Before state's PC.
    pub const LOOP_HEADER: u32 = 3;
    /// An assigned body's OSR import stub.
    pub const OSR_ENTRY: u32 = 4;
    /// An x86-64 AfterCall whose results stay in registers.
    pub const AFTER_CALL_LIVE: u32 = 32;
}

/// The envelope fields every target shares, through the text length.
struct Header {
    definition: u32,
    revision: u32,
    size: u32,
    homes: u32,
    ranged: bool,
    incoming_words: u32,
    rest_start: Option<u32>,
    /// Bytes of homes, plus the raw count of a ranged entry.
    storage: u32,
    len: u32,
}

impl Header {
    fn read(r: &mut Reader<'_>, target: Target) -> Result<Self, LoadError> {
        if r.word()? != OBJECT_MAGIC {
            return Err(LoadError::Format);
        }
        let named = r.word()?;
        let versions = [r.word()?, r.word()?, r.word()?, r.word()?, r.word()?];
        target
            .check_versions(named, versions)
            .map_err(LoadError::Abi)?;
        let definition = r.word()?;
        let revision = r.word()?;
        let size = r.word()?;
        let layout = r.word()?;
        let homes = layout & 0xffff;
        let ranged = layout & 0x8000_0000 != 0;
        let width = (layout >> 16) & 0x7fff;
        Ok(Self {
            definition,
            revision,
            size,
            homes,
            ranged,
            incoming_words: if ranged { 0 } else { width },
            rest_start: if ranged { width.checked_sub(1) } else { None },
            storage: (homes + u32::from(ranged)) * WORD,
            len: r.word()?,
        })
    }

    /// Whether the identity, homes, incoming words, state count and frame
    /// size agree. A frame reserves EXTRA bytes beyond its storage.
    fn consistent(&self, states: u32, extra: u32) -> bool {
        self.definition != 0
            && self.revision != 0
            && self.homes <= HOME_LIMIT
            && self.incoming_words <= STACK_ARGUMENT_LIMIT - 6
            && (self.incoming_words == 0 || self.incoming_words + 6 <= self.homes)
            && states != 0
            && self.size == self.storage.next_multiple_of(ALIGNMENT) + extra
    }

    /// The counts an entry checking MIN and MAX accepts. The walker finds
    /// a frame's extent from these.
    fn ranged_arity(&self, min: u32, max: u32) -> Result<std::ops::RangeInclusive<u32>, LoadError> {
        let valid = match self.rest_start {
            Some(start) => min <= start && start < self.homes && max == COUNT_LIMIT - 1,
            None => min < max && max < self.homes,
        };
        valid.then_some(min..=max).ok_or(LoadError::Format)
    }

    /// The one count a fixed entry accepts. Beyond the stack argument
    /// limit one word holds the packed vector.
    fn fixed_arity(&self, arity: u32) -> Result<std::ops::RangeInclusive<u32>, LoadError> {
        let stacked = if arity > STACK_ARGUMENT_LIMIT {
            1
        } else {
            arity.saturating_sub(6)
        };
        (arity <= self.homes && stacked == self.incoming_words)
            .then_some(arity..=arity)
            .ok_or(LoadError::Format)
    }
}

impl Verified<'_> {
    pub fn argument_counts(&self) -> std::ops::RangeInclusive<u32> {
        self.metadata.arity.clone()
    }

    /// Assigned exit sites that require a matching T1 body.
    pub fn frame_exits(&self) -> usize {
        self.patches
            .iter()
            .filter(|(_, dest)| matches!(dest, Destination::Resume(_, _, Some(_))))
            .count()
    }

    /// Definitions whose installed callable identities guard inlined sites.
    pub fn guard_definitions(&self) -> impl Iterator<Item = u32> + '_ {
        self.patches.iter().filter_map(|(_, dest)| match dest {
            Destination::Expected(id, _) => Some(*id),
            _ => None,
        })
    }
}

// An outlined poll splits a logical Before/AfterPoll pair. Verify the
// edge from the request byte to the mapped call and the exact return
// to the instruction following JNE. The slow path must round-trip each
// live tagged register through the same distinct frame home.
fn outlined_poll(
    text: &[u8],
    patches: &[(u32, Destination)],
    homes: u32,
    before: u32,
    ret: u32,
    previous: u32,
    mask: Option<u64>,
) -> Option<()> {
    let target = |at: u32| {
        let index = patches.binary_search_by_key(&at, |p| p.0).ok()?;
        match patches[index].1 {
            Destination::Local(pc) => Some(pc),
            _ => None,
        }
    };
    let slow = target(before + 10)?;
    if slow < previous || slow <= before + 14 {
        return None;
    }
    let body = text.get(slow as usize..ret as usize)?;
    let saves = body
        .strip_prefix(&[0x49, 0x8b, 0x47, EXEC_POLL as u8])?
        .strip_suffix(&[
            0x4c, 0x89, 0xff, 0x48, 0x89, 0xee, 0x48, 0x8d, 0x15, 0, 0, 0, 0, 0xff, 0xd0,
        ])?;
    let mut reloads = text.get(ret as usize + 8..)?;
    let mut registers = 0u32;
    let mut slots = [0; 16];
    for store in saves.chunks(7) {
        let [rex @ (0x48 | 0x4c), 0x89, mode, a, b, c, d] = *store else {
            return None;
        };
        let reg = ((rex & 4) << 1) | ((mode >> 3) & 7);
        let offset = u32::from_le_bytes([a, b, c, d]).wrapping_neg();
        if mode & 0xc7 != 0x85
            || X64_ROOT_MASK & (1 << reg) == 0
            || registers & (1 << reg) != 0
            || slots.contains(&offset)
            || !offset.is_multiple_of(WORD)
            || offset / WORD > homes
            || mask.is_some_and(|bits| {
                let slot = offset / WORD - 1;
                slot >= 64 || bits & (1 << slot) == 0
            })
        {
            return None;
        }
        registers |= 1 << reg;
        slots[reg as usize] = offset;
        reloads = reloads.strip_prefix(&[rex, 0x8b, mode, a, b, c, d])?;
    }
    let jump = (text.len() - reloads.len()) as u32;
    (reloads.first() == Some(&0xe9) && target(jump + 1)? == before + 14).then_some(())
}

fn poll_request(code: &[u8]) -> bool {
    code.starts_with(&[0x41, 0x80, 0xbf])
        && code.get(3..7) == Some(&EXEC_POLL_REQUESTED.to_le_bytes())
        && code.get(7..10) == Some(&[0, 0x0f, 0x85])
}

// X64-READER-ENTRY tests the instance tag in R11D, then compares the
// layout through the same base. Both branches must share the exit.
fn reader_guard_width(
    text: &[u8],
    previous: &(u32, Destination),
    pos: u32,
    target: u32,
) -> Option<u32> {
    let (tag, Destination::Local(miss)) = previous else {
        return None;
    };
    let distance = pos.checked_sub(*tag)?;
    if *miss != target || !matches!(distance, 13 | 14) {
        return None;
    }
    let high = distance == 14;
    let offset = 0u8.wrapping_sub(INSTANCE_TAG as u8);
    let prefix = text.get(tag.checked_sub(10)? as usize..*tag as usize)?;
    let low = prefix[2] & 7;
    let base = low + if high { 8 } else { 0 };
    let cmp = text.get((*tag + 4) as usize..pos as usize)?;
    let cmp = if high {
        cmp.strip_prefix(&[0x41])?
    } else {
        cmp
    };
    (matches!(base, 0 | 2 | 6..=10)
        && prefix
            == [
                0x44 + high as u8,
                0x8d,
                0x58 + low,
                offset,
                0x41,
                0xf6,
                0xc3,
                TAG_MASK as u8,
                0x0f,
                0x85,
            ]
        && cmp[..3] == [0x81, 0x78 + low, offset]
        && cmp[7..] == [0x0f, 0x85])
    .then_some(distance + 10)
}

fn callable_home(code: &[u8], opcode: u8, homes: u32) -> bool {
    let [0x48, op, 0x85, a, b, c, d, ..] = code else {
        return false;
    };
    let offset = u32::from_le_bytes([*a, *b, *c, *d]).wrapping_neg();
    *op == opcode && offset > 0 && offset.is_multiple_of(WORD) && offset / WORD <= homes
}

// Follow the six local relocations in the symbol fallback. A successful
// lookup rejoins the original indirect CALL with all arguments intact.
fn symbol_dispatch(
    text: &[u8],
    patches: &[(u32, Destination)],
    start: u32,
    call: u32,
    frame: u32,
) -> Option<()> {
    let mut pc = start as usize;
    let mut index = patches.partition_point(|&(pos, _)| pos < start);
    let mut branch = |bytes: &[u8]| {
        if !text.get(pc..)?.starts_with(bytes) {
            return None;
        }
        pc += bytes.len();
        let (pos, Destination::Local(target)) = patches.get(index)? else {
            return None;
        };
        if *pos as usize != pc {
            return None;
        }
        index += 1;
        pc += 4;
        Some(*target)
    };
    let undefined = branch(&[0x49, 0x3b, 0x47, EXEC_NIL as u8, 0x0f, 0x84])?;
    let invalid = branch(&[0x41, 0x83, 0xfb, HEAP_TAG as u8, 0x0f, 0x85])?;
    if branch(&[0x83, 0x78, 0xf9, SYMBOL_LAYOUT as u8, 0x0f, 0x85])? != invalid
        || branch(&[0x48, 0x8b, 0x40, 1, 0x48, 0x85, 0xc0, 0x0f, 0x84])? != undefined
        || branch(&[0x48, 0x8b, 0x00, 0x48, 0x85, 0xc0, 0x0f, 0x84])? != undefined
        || branch(&[0xe9])? != call
    {
        return None;
    }
    for target in [undefined, invalid] {
        let at = text.get(target as usize..)?;
        let cold = at.get(rsp_below_fp(at, frame)?..)?;
        if target == undefined {
            cold.strip_prefix(&[0x49, 0x8b, 0x87])?
                .strip_prefix(&EXEC_UNDEFINED_FUNCTION.to_le_bytes())?;
        } else {
            cold.strip_prefix(&[0xe9])?;
        }
    }
    (undefined != invalid).then_some(())
}

fn literal_load(before: &[u8], after: &[u8]) -> bool {
    // MOV r64,[RIP+disp32]. Templates materialize a home via RAX.
    // Register-selected code targets an allocatable tagged register.
    let [.., rex @ (0x48 | 0x4c), 0x8b, modrm] = before else {
        return false;
    };
    if modrm & 0xc7 != 5 {
        return false;
    }
    let reg = ((rex & 4) << 1) | ((modrm >> 3) & 7);
    if reg == 0 {
        after.starts_with(&[0x48, 0x89, 0x85])
    } else {
        X64_ROOT_MASK & (1 << reg) != 0
    }
}

#[derive(Debug)]
pub(crate) struct InlineTarget {
    pub definition: u32,
    pub revision: u32,
    pub homes: u32,
    pub arity: u32,
    pub base: u32,
    pub total: u32,
    pub operation: u32,
    pub descend: bool,
    pub packet: bool,
    pub direct_bind: bool,
}

// A chain consists of consecutive cold stubs. Check the slice of
// staging memory, the reconstructed stack extent and the private
// entry address before making any of the jumps executable.
fn inline_target(
    text: &[u8],
    jump: usize,
    operation: u32,
    descend: bool,
    capacity: u32,
    next: &mut Option<(usize, u32, u32)>,
) -> Result<InlineTarget, LoadError> {
    let mut r = Reader(text.get(jump + 4..).ok_or(LoadError::Bounds)?);
    let mut t = InlineTarget {
        definition: r.word()?,
        revision: r.word()?,
        homes: r.word()?,
        arity: r.word()?,
        base: r.word()?,
        total: r.word()?,
        operation,
        descend,
        packet: false,
        direct_bind: false,
    };
    t.packet = t.arity & 0x8000_0000 != 0;
    t.direct_bind = t.arity & 0x4000_0000 != 0;
    if t.direct_bind && t.packet {
        return Err(LoadError::Resume);
    }
    t.packet |= t.direct_bind;
    t.arity &= 0x3fff_ffff;
    if (t.packet && !descend)
        || t.total > capacity
        || t.base > t.total
        || t.homes == 0
        || t.homes > t.total - t.base
        || t.arity > 6
        || t.arity > t.homes
        || t.definition == 0
        || t.revision == 0
    {
        return Err(LoadError::Resume);
    }
    let size = (t.homes * WORD).next_multiple_of(ALIGNMENT);
    let head = if t.base == 0 { 33 } else { 40 };
    let start = jump
        .checked_sub(1 + head + if descend { 21 } else { 0 })
        .ok_or(LoadError::Resume)?;
    if next.take() != (t.base != 0).then_some((start, t.base, t.total)) {
        return Err(LoadError::Resume);
    }
    let mut code = &text[start..jump];
    let mut take = |expected: &[u8]| -> Result<(), LoadError> {
        code = code.strip_prefix(expected).ok_or(LoadError::Resume)?;
        Ok(())
    };
    if t.base == 0 {
        take(&[0x49, 0xff, 0x47, EXEC_DEOPTS as u8, 0x49, 0x8b, 0xbf])?;
        take(&EXEC_INLINE_DATA.to_le_bytes())?;
        take(&[0x48, 0x8d, 0xb5])?;
        take(&(t.total * WORD).wrapping_neg().to_le_bytes())?;
        take(&[0xb9])?;
        take(&t.total.to_le_bytes())?;
        take(&[0xf3, 0x48, 0xa5, 0x48, 0x8d, 0xa5])?;
        take(&size.wrapping_neg().to_le_bytes())?;
    } else {
        take(&[0x55, 0x48, 0x89, 0xe5, 0x48, 0x81, 0xec])?;
        take(&size.to_le_bytes())?;
        take(&[0x49, 0x8b, 0xb7])?;
        take(&EXEC_INLINE_DATA.to_le_bytes())?;
        take(&[0x48, 0x81, 0xc6])?;
        take(&((t.total - t.base - t.homes) * WORD).to_le_bytes())?;
        take(&[0x48, 0x8d, 0xbd])?;
        take(&(t.homes * WORD).wrapping_neg().to_le_bytes())?;
        take(&[0xb9])?;
        take(&t.homes.to_le_bytes())?;
        take(&[0xf3, 0x48, 0xa5])?;
    }
    if descend {
        take(&[0x4c, 0x8d, 0x1d, 43, 0, 0, 0, 0x4d, 0x89, 0x9f])?;
        take(&EXEC_INLINE_ENTRY.to_le_bytes())?;
        take(&[0x49, 0x8d, 0x87])?;
        take(&(EXEC_INLINE_ENTRY - (ENTRY_OFFSET - CALLABLE_TAG)).to_le_bytes())?;
        *next = Some((jump + 28, t.base + size / WORD + 2, t.total));
    }
    take(&[0xe9])?;
    if !code.is_empty() {
        return Err(LoadError::Resume);
    }
    Ok(t)
}

/// LEA RSP,[RBP-SIZE]: disp32, or disp8 when SIZE is at most 128.
/// Returns the instruction length.
pub(super) fn rsp_below_fp(code: &[u8], size: u32) -> Option<usize> {
    let disp = size.wrapping_neg();
    match code.get(..3)? {
        [0x48, 0x8d, 0xa5] => (code.get(3..7)? == disp.to_le_bytes()).then_some(7),
        [0x48, 0x8d, 0x65] if size <= 128 => (*code.get(3)? == disp as u8).then_some(4),
        _ => None,
    }
}

/// SUB RSP,SIZE: imm32, or imm8 when SIZE is below 128. Returns the
/// reserved size and the instruction length.
fn frame_reservation(code: &[u8]) -> Option<(u32, usize)> {
    #[cfg(windows)]
    let (code, probes) = {
        let mut remaining = code;
        let mut pages = 0i32;
        while let [0xf6, 0x84, 0x24, a, b, c, d, 0, rest @ ..] = remaining {
            pages += 1;
            if i32::from_le_bytes([*a, *b, *c, *d]) != pages.checked_mul(-4096)? {
                return None;
            }
            remaining = rest;
        }
        (remaining, pages as usize * 8)
    };
    let (size, len) = match code.get(..3)? {
        [0x48, 0x81, 0xec] => Some((u32::from_le_bytes(code.get(3..7)?.try_into().ok()?), 7)),
        [0x48, 0x83, 0xec] => {
            let size = *code.get(3)?;
            (size < 0x80).then_some((u32::from(size), 4))
        }
        _ => None,
    }?;
    #[cfg(windows)]
    {
        (size as usize / 4096 * 8 == probes).then_some((size, probes + len))
    }
    #[cfg(not(windows))]
    Some((size, len))
}

#[cfg(windows)]
#[test]
fn large_windows_frames_probe_each_page() {
    let mut code = vec![0xf6, 0x84, 0x24, 0, 0xf0, 0xff, 0xff, 0];
    code.extend([0x48, 0x81, 0xec, 0, 0x10, 0, 0]);
    assert_eq!(frame_reservation(&code), Some((4096, 15)));
    assert_eq!(frame_reservation(&code[8..]), None);
    code[4] = 0xe0;
    assert_eq!(frame_reservation(&code), None);
}

// Both OSR and recovery preserve the raw count at [rsp], even when
// alignment leaves the frame size unchanged. Return the verified length.
pub(super) fn frame_adjustment(code: &[u8], ranged: bool, homes: u32) -> Option<usize> {
    check_adjustment(code, ranged, homes, 0x04)
}

fn check_adjustment(code: &[u8], ranged: bool, homes: u32, scratch: u8) -> Option<usize> {
    let size = ((homes + u32::from(ranged)) * WORD).next_multiple_of(ALIGNMENT);
    if ranged {
        if code.get(..4)? != [0x48, 0x8b, scratch, 0x24] {
            return None;
        }
        let lea = rsp_below_fp(code.get(4..)?, size)?;
        (code.get(4 + lea..8 + lea)? == [0x48, 0x89, scratch, 0x24]).then_some(8 + lea)
    } else {
        rsp_below_fp(code, size)
    }
}

// The exit sequence before the JMP is 21 bytes (29 when ranged) with a
// disp32 frame LEA, or 3 fewer with the disp8 form.
fn exit_span(before: &[u8], ranged: bool) -> Option<usize> {
    let long = if ranged { 29 } else { 21 };
    let lea = if ranged { 4 } else { 0 };
    [long, long - 3].into_iter().find(|&n| {
        before
            .len()
            .checked_sub(n)
            .and_then(|start| before.get(start + lea..start + lea + 3))
            .is_some_and(|op| op == [0x48, 0x8d, if n == long { 0xa5 } else { 0x65 }])
    })
}

// Check the complete no-poll stack adjustment ending at a resume fixup.
// The immediate home count distinguishes equally padded frame sizes.
fn exit_extent(before: &[u8], ranged: bool, homes: u32) -> Result<u32, LoadError> {
    let n = exit_span(before, ranged).ok_or(LoadError::Resume)?;
    let start = before.len().checked_sub(n).ok_or(LoadError::Resume)?;
    let code = &before[start..];
    // MOV ESI,homes marks a register-preserving exit. The after-call
    // record and barrier below must independently agree with it.
    let live = code[n - 6] == 0xbe;
    let suffix = [
        0x49,
        0xff,
        0x47,
        EXEC_DEOPTS as u8,
        0x4d,
        0x8d,
        0x5f,
        EXEC_DEOPTS as u8,
        if live { 0xbe } else { 0xb8 },
    ];
    if code[n - 14..n - 5] != suffix || code[n - 1] != 0xe9 {
        return Err(LoadError::Resume);
    }
    let count = u32::from_le_bytes(code[n - 5..n - 1].try_into().unwrap());
    if count > homes
        || check_adjustment(code, ranged, count, if live { 0x34 } else { 0x04 }).is_none()
    {
        return Err(LoadError::Resume);
    }
    Ok(count * WORD)
}

pub(crate) fn x64_prefix(text: &[u8]) -> Result<(&[u8], usize), LoadError> {
    // The call matrix can prefix an execution-local entry counter.
    let body = match text {
        [0x49, 0xff, 0x87, a, b, c, d, rest @ ..]
            if u32::from_le_bytes([*a, *b, *c, *d]) == EXEC_DEOPTS =>
        {
            rest
        }
        _ => text,
    };
    let prefix = frameless_prefix(body)?;
    Ok((body, prefix))
}

/// LEA RSP,[RBP]; POP RBP; JMP [RAX+5]: the callee replaces this frame.
const TAIL_JUMP: [u8; 8] = [
    0x48,
    0x8d,
    0x65,
    0,
    0x5d,
    0xff,
    0x60,
    (ENTRY_OFFSET - CALLABLE_TAG) as u8,
];
/// CMP QWORD [RSP],6; JA past the jump. Extra incoming words would lie
/// between the callee and the surviving frame.
const TAIL_GUARD: [u8; 7] = [0x48, 0x83, 0x3c, 0x24, 6, 0x77, TAIL_JUMP.len() as u8];

/// The length of a named tail jump at the start of CODE, or zero.
pub(crate) fn tail_jump(code: &[u8], ranged: bool) -> usize {
    let guard: &[u8] = if ranged { &TAIL_GUARD } else { &[] };
    match code.strip_prefix(guard) {
        Some(rest) if rest.starts_with(&TAIL_JUMP) => guard.len() + TAIL_JUMP.len(),
        _ => 0,
    }
}

/// Accept exactly the no-frame single-value path. No memory operand
/// except RET, no stack adjustment and no argument mutation on a miss.
fn frameless_prefix(text: &[u8]) -> Result<usize, LoadError> {
    let [0x48, 0x83, 0xf9, arity @ 1..=6, ..] = text else {
        return Ok(0);
    };
    // Unary tagged offset. Each miss must preserve RDI and RCX and
    // branch to the ordinary frame. Only RAX and flags may change.
    if *arity == 1 && text.get(5) == Some(&19) {
        let code = text.get(..25).ok_or(LoadError::Format)?;
        if code[4..16]
            != [
                0x75, 19, 0x40, 0xf6, 0xc7, 1, 0x75, 13, 0x48, 0x89, 0xf8, 0x48,
            ]
            || !matches!(code[16], 0x05 | 0x2d)
            || code[17] & 1 != 0
            || code[21..] != [0x70, 2, 0xf8, 0xc3]
        {
            return Err(LoadError::Format);
        }
        return Ok(25);
    }
    // The same offset with a sign-extended imm8: ADD/SUB RAX,imm8.
    if *arity == 1 && text.get(5) == Some(&17) && text.get(12..15) == Some(&[0x48, 0x89, 0xf8]) {
        let code = text.get(..23).ok_or(LoadError::Format)?;
        if code[4..15] != [0x75, 17, 0x40, 0xf6, 0xc7, 1, 0x75, 11, 0x48, 0x89, 0xf8]
            || code[15..17] != [0x48, 0x83]
            || !matches!(code[17], 0xc0 | 0xe8)
            || code[18] & 1 != 0
            || code[19..] != [0x70, 2, 0xf8, 0xc3]
        {
            return Err(LoadError::Format);
        }
        return Ok(23);
    }
    let end = if *arity == 1 { 23 } else { 28 };
    let code = text.get(..end).ok_or(LoadError::Format)?;
    let regs = [
        X64_ARGS_0, X64_ARGS_1, X64_ARGS_2, X64_ARGS_3, X64_ARGS_4, X64_ARGS_5,
    ];
    let args = &regs[..*arity as usize];
    // The byte TEST needs REX even on low registers for SIL and DIL.
    let checked = args.iter().any(|&reg| {
        let r = reg as u8;
        code[6..10] == [0x40 + (r >> 3), 0xf6, 0xc0 + (r & 7), 1]
            && code[12..15] == [0x48 + (r >> 3), 0x83, 0xf8 + (r & 7)]
    });
    let returned = args.iter().any(|&reg| {
        let r = reg as u8;
        code[18..21] == [0x48 + ((r >> 3) << 2), 0x89, 0xc0 + ((r & 7) << 3)]
    });
    if !checked
        || !returned
        || code[15] & 1 != 0
        || code[4..6] != [0x75, end as u8 - 6]
        || code[10..12] != [0x75, end as u8 - 12]
        || !matches!(code[16], 0x7c | 0x7d)
        || code[17] != end as u8 - 18
        || (*arity != 1 && code[21..26] != [0xb9, 1, 0, 0, 0])
        || code[end - 2..] != [0xf8, 0xc3]
    {
        return Err(LoadError::Format);
    }
    Ok(end)
}

// CMP RCX, count followed by a near conditional branch. The short
// immediate sign-extends, so only its nonnegative half denotes a count.
fn count_guard(code: &[u8]) -> Result<(u32, u8, &[u8]), LoadError> {
    let (count, branch) = match code {
        [0x48, 0x83, 0xf9, n @ 0..=127, rest @ ..] => (u32::from(*n), rest),
        [0x48, 0x81, 0xf9, a, b, c, d, rest @ ..] => (u32::from_le_bytes([*a, *b, *c, *d]), rest),
        _ => return Err(LoadError::Format),
    };
    // A covered frameless body may use JE rel8 (see the fixed-arity check).
    if let [0x74, _, rest @ ..] = branch {
        return Ok((count, 0x84, rest));
    }
    let [0x0f, condition, _, _, _, _, rest @ ..] = branch else {
        return Err(LoadError::Format);
    };
    Ok((count, *condition, rest))
}

/// Check frame and root map bounds. Instruction selection and the
/// completeness of compiler-generated liveness maps are trusted.
pub fn verify(bytes: &[u8]) -> Result<Verified<'_>, LoadError> {
    if bytes.get(4..8) == Some(LINUX_S390X.to_le_bytes().as_slice()) {
        return s390x::verify(bytes);
    }
    if bytes.get(4..8) == Some(LINUX_ARM64.to_le_bytes().as_slice()) {
        return arm64::verify(bytes);
    }
    if bytes.get(4..8) == Some(LINUX_PPC64LE.to_le_bytes().as_slice()) {
        return ppc64le::verify(bytes);
    }
    if bytes.get(4..8) == Some(WASM64.to_le_bytes().as_slice()) {
        return wasm64::verify(bytes);
    }
    verify_x64(bytes, None)
}

// Linked helper text lives in a separate region. Its displacement fields
// must be checked against the final targets before publication.
pub(crate) fn verify_x64<'a>(bytes: &'a [u8], linked: Option<&'a [u8]>) -> Result<Verified<'a>, LoadError> {
    let mut r = Reader(bytes);
    let header = Header::read(&mut r, Target::X64)?;
    let Header {
        definition,
        revision,
        size,
        homes,
        ranged,
        incoming_words,
        rest_start,
        storage,
        len,
    } = header;
    let encoded = r.word()?;
    let compact = encoded & 0x8000_0000 != 0;
    let fixes = encoded & 0x7fff_ffff;
    let call_header = r.word()?;
    let sparse = call_header & 0x8000_0000 != 0;
    let wide = call_header & 0x4000_0000 != 0;
    let calls = call_header & 0x3fff_ffff;
    if (wide && !sparse) || (sparse && (rest_start.is_some() || calls == 0)) {
        return Err(LoadError::Format);
    }
    let state_header = r.word()?;
    let states = state_header & 0x7fff_ffff;
    let has_inline_polls = state_header != states;
    if !header.consistent(states, 0) {
        return Err(LoadError::Format);
    }
    let stride = if compact { 5 } else { 12 };
    let map_bytes = if wide {
        12
    } else if sparse {
        8
    } else {
        4
    };
    let required = stride * (u64::from(fixes) + u64::from(states))
        + map_bytes * u64::from(calls)
        + if linked.is_some() { 0 } else { u64::from(len) };
    let extra = (r.0.len() as u64)
        .checked_sub(required)
        .ok_or(LoadError::Bounds)?;
    if has_inline_polls != (extra != 0) || extra % 12 != 0 || extra / 12 > 16 * u64::from(calls) {
        return Err(LoadError::Bounds);
    }
    let text = match linked {
        Some(text) if text.len() == len as usize => text,
        Some(_) => return Err(LoadError::Bounds),
        None => &bytes[bytes.len() - len as usize..],
    };
    // Both emitters check the full count before copying incoming words
    // into canonical homes. The walker depends on this exact stack extent.
    let (body, prefix) = x64_prefix(text)?;
    let early_arity = (prefix != 0).then(|| u32::from(body[3]));
    let body = &body[prefix..];
    let prologue = (text.len() - body.len()) as u32;
    // PUSH RBP; MOV RBP,RSP; SUB RSP,size (imm32 or imm8).
    let frame_prologue = match body
        .strip_prefix(&[0x55, 0x48, 0x89, 0xe5])
        .and_then(frame_reservation)
    {
        Some((reserved, len)) if reserved == size => 4 + len as u32,
        _ => return Err(LoadError::Format),
    };
    let (first, condition, rest) = count_guard(&body[frame_prologue as usize..])?;
    let arity = if ranged {
        // A leading JA implies minimum zero. Accept older explicit
        // JB 0 bounds as well. The raw count must still spill at [rsp].
        let (min, (max, upper, spill)) = match condition {
            0x82 => (first, count_guard(rest)?),
            0x87 => (0, (first, condition, rest)),
            _ => return Err(LoadError::Format),
        };
        if upper != 0x87 || !spill.starts_with(&[0x48, 0x89, 0x0c, 0x24]) {
            return Err(LoadError::Format);
        }
        header.ranged_arity(min, max)?
    } else {
        // JNE to the arity stub, or, behind a frameless prefix whose framed
        // operation can only miss, JE to that miss with the arity stub
        // (PUSH [RBP+8]; PUSH [RBP]) as the fall-through.
        let covered = condition == 0x84
            && prefix != 0
            && (rest.starts_with(&[0xff, 0x75, 0x08, 0xff, 0x75, 0x00])
                || rest.starts_with(&[0x41, 0xff, 0x67, EXEC_ARITY_STUB as u8]));
        if condition != 0x85 && !covered {
            return Err(LoadError::Format);
        }
        header.fixed_arity(first)?
    };
    if early_arity.is_some_and(|n| ranged || n != *arity.start()) {
        return Err(LoadError::Format);
    }
    // A stack call restores RSP with LEA before testing carry. Require
    // exactly the caller's fixed frame displacement on that path.
    let result_start = |pc: usize| -> Option<usize> {
        let tail = text.get(pc..)?;
        let cleanup = if tail.starts_with(&[0x48, 0x8d]) {
            rsp_below_fp(tail, size)?
        } else {
            0
        };
        tail.get(cleanup..)?
            .starts_with(&[0x0f, 0x82])
            .then_some(pc + cleanup + 6)
    };
    // An optional tail jump between a slot load and its CALL. The count
    // of register arguments is set just before the load.
    let named_tail = |pc: usize, before: &[u8]| -> usize {
        let load = before.strip_suffix(&[0x48, 0x8b, 0x05]).unwrap_or(&[]);
        let load = load.strip_suffix(&[0x0f, 0x1f, 0]).unwrap_or(load);
        if incoming_words != 0 || !matches!(load, [.., 0xb9, 0..=6, 0, 0, 0]) {
            return 0;
        }
        text.get(pc..).map_or(0, |code| tail_jump(code, ranged))
    };
    let mut checkpoints = Vec::new();
    // The record widths already account for the input bytes. Bound eager
    // reservations so an invalid large header can still fail on record one.
    let reserve = |count: u32| (count as usize).min(4096);
    let mut patches = Vec::with_capacity(reserve(fixes));
    let mut sites = Vec::with_capacity(reserve(calls));
    let mut profile_sites = Vec::new();
    let mut sampled_calls = Vec::new();
    let mut self_calls = Vec::new();
    let mut symbol_calls = Vec::new();
    let mut profile_keys = HashSet::new();
    let mut required_patch = None;
    let mut next_inline = None;
    let mut end = prologue;
    for _ in 0..fixes {
        let (pos, kind, value) = r.record(compact)?;
        if pos < end || pos.checked_add(4).is_none_or(|p| p > len) {
            return Err(LoadError::Fixup);
        }
        end = pos + 4;
        let before = &text[..pos as usize];
        if linked.is_none() && text[pos as usize..end as usize] != [0; 4] {
            return Err(LoadError::Fixup);
        }
        // A sampled dispatch still calls the exact callable loaded from
        // the slot. Require the whole relocation chain and its return map.
        let expected = required_patch.take();
        if expected.is_some_and(|pair| pair != (pos, kind))
            || (matches!(kind, PROFILE_CALL | PROFILE_INVOKE | PROFILE_SAMPLE)
                && expected.is_none())
        {
            return Err(LoadError::Fixup);
        }
        if next_inline.is_some() && !matches!(kind, INLINE_CALL | INLINE_LEAF) {
            return Err(LoadError::Resume);
        }
        let destination = match kind {
            INLINE_CALL | INLINE_LEAF if !ranged => Destination::Inline(inline_target(
                text,
                pos as usize,
                value,
                kind == INLINE_CALL,
                homes,
                &mut next_inline,
            )?),
            PROFILE_SLOT if before.ends_with(&[0x48, 0x8b, 0x05]) => {
                // The verified profile relocation below must match this
                // exact slot load. Bounded helper sampling has a shorter
                // counter sequence than full profiling.
                let bounded = text[end as usize..]
                    .get(7..)
                    .is_some_and(|tail| tail.starts_with(&[0x41, 0x81, 0x3b]));
                let call = end
                    .checked_add(if bounded { 21 } else { 32 })
                    .ok_or(LoadError::Fixup)?;
                let call = call + named_tail(call as usize, before) as u32;
                let pc = call.checked_add(3).ok_or(LoadError::Fixup)?;
                if text.get(call as usize..pc as usize)
                    != Some(&[0xff, 0x50, (ENTRY_OFFSET - CALLABLE_TAG) as u8])
                    || result_start(pc as usize).is_none()
                {
                    return Err(LoadError::Fixup);
                }
                // Recovery enters CALL with a private callable in RAX.
                // The verified sampler is skipped, including its profile
                // update. Look up arity at the original slot load.
                sampled_calls.push((pc, end));
                required_patch = Some((end + 3, PROFILE_CALL));
                sites.push((pc, Site::Return));
                Destination::Slot(value)
            }
            PROFILE_ENTRY | PROFILE_BACKEDGE | PROFILE_CALL | PROFILE_BRANCH | PROFILE_TAGS
            | PROFILE_LAYOUT | PROFILE_TRIPS | PROFILE_INVOKE
                if before.ends_with(&[0x4c, 0x8d, 0x1d]) =>
            {
                let sampled = matches!(
                    kind,
                    PROFILE_CALL
                        | PROFILE_BRANCH
                        | PROFILE_TAGS
                        | PROFILE_LAYOUT
                        | PROFILE_TRIPS
                        | PROFILE_INVOKE
                );
                let tail = &text[end as usize..];
                let skip = if sampled { 17 } else { 6 };
                if !profile_keys.insert((kind, value)) {
                    return Err(LoadError::Fixup);
                }
                // Bounded helper operand sampling skips exactly one CALL
                // after 16384 visits. Require its own local relocation.
                if matches!(
                    kind,
                    PROFILE_TAGS | PROFILE_LAYOUT | PROFILE_INVOKE | PROFILE_CALL
                ) && tail.starts_with(&[0x41, 0x81, 0x3b, 0, 0x40, 0, 0, 0x73, 5, 0xe8])
                {
                    required_patch = Some((end + 10, PROFILE_SAMPLE));
                } else {
                    if !tail.starts_with(&[
                        0x41, 0x8b, 0x1b, 0x83, 0xfb, 0xff, 0x74, skip, 0x83, 0xc3, 1, 0x41, 0x89,
                        0x1b,
                    ]) {
                        return Err(LoadError::Fixup);
                    }
                    if sampled {
                        if !tail[14..].starts_with(&[0x41, 0x3b, 0x5b, 4, 0x72, 5, 0xe8]) {
                            return Err(LoadError::Fixup);
                        }
                        required_patch = Some((end + 21, PROFILE_SAMPLE));
                    }
                }
                profile_sites.push((pos, kind, value));
                Destination::Profile {
                    kind,
                    operation: value,
                }
            }
            PROFILE_SAMPLE if value < len => Destination::Local(value),
            // RIP-relative addresses for the landing and start of a
            // floating-point region, stored into the TLS descriptor.
            fixup::LOCAL
                if value < len
                    && before.ends_with(&[0x4c, 0x8d, 0x1d])
                    && (text[end as usize..].starts_with(&[0x4d, 0x89, 0x5a, 8])
                        || text[end as usize..].starts_with(&[0x4d, 0x89, 0x1a])) =>
            {
                Destination::Local(value)
            }
            fixup::LOCAL
                if value < len
                    && (before.ends_with(&[0xe9])
                        || matches!(before, [.., 0x0f, 0x80..=0x87 | 0x8c | 0x8d | 0x8f])) =>
            {
                Destination::Local(value)
            }
            SELF_SLOT if !ranged && value.checked_add(1) == Some(definition) => {
                // MOV ECX,argc / MOV RAX,[slot] / LEA R11,[entry] /
                // CMP R11,[RAX+5] / JNE miss / CALL entry / JC transfer.
                let [.., 0xb9, a, b, c, d, 0x48, 0x8b, 0x05] = before else {
                    return Err(LoadError::Fixup);
                };
                let argc = u32::from_le_bytes([*a, *b, *c, *d]);
                let tail = &text[end as usize..];
                // With an exact ECX contract, a direct self call may
                // bypass the count test alone. Identity still uses PC 0.
                let entry = if prefix != 0 && prologue == prefix as u32 {
                    6u32
                } else {
                    0
                };
                if argc > 6
                    || !arity.contains(&argc)
                    || tail.len() < 28
                    || tail[..3] != [0x4c, 0x8d, 0x1d]
                    || tail[3..7] != (end + 7).wrapping_neg().to_le_bytes()
                    || tail[7..13]
                        != [
                            0x4c,
                            0x3b,
                            0x58,
                            (ENTRY_OFFSET - CALLABLE_TAG) as u8,
                            0x0f,
                            0x85,
                        ]
                    || tail[17] != 0xe8
                    || tail[18..22] != entry.wrapping_sub(end + 22).to_le_bytes()
                    || tail[22..24] != [0x0f, 0x82]
                {
                    return Err(LoadError::Fixup);
                }
                self_calls.push((patches.len(), end));
                sites.push((end + 22, Site::Return));
                Destination::Slot(value)
            }
            fixup::CALL_SLOT
                if before.ends_with(&[0x48, 0x8b, 0x05])
                    && text[end as usize..].starts_with(&[
                        0xff,
                        0x50,
                        (ENTRY_OFFSET - CALLABLE_TAG) as u8,
                    ])
                    && result_start(end as usize + 3).is_some() =>
            {
                sites.push((end + 3, Site::Return));
                Destination::Slot(value)
            }
            fixup::CALL_SLOT
                if before.ends_with(&[0x48, 0x8b, 0x05])
                    && named_tail(end as usize, before) != 0 =>
            {
                let call = end + named_tail(end as usize, before) as u32;
                let pc = call + 3;
                if text.get(call as usize..pc as usize)
                    != Some(&[0xff, 0x50, (ENTRY_OFFSET - CALLABLE_TAG) as u8])
                    || result_start(pc as usize).is_none()
                {
                    return Err(LoadError::Fixup);
                }
                sampled_calls.push((pc, end));
                sites.push((pc, Site::Return));
                Destination::Slot(value)
            }
            FUNCTION_SLOT
                if before.ends_with(&[0x48, 0x8b, 0x05])
                    && callable_home(&text[end as usize..], 0x89, homes) =>
            {
                Destination::Slot(value)
            }
            INVOKE_GUARD
                if value < len
                    && before.len() >= 20
                    && callable_home(&before[before.len() - 20..], 0x8b, homes)
                    && before.ends_with(&[
                        0x41,
                        0x89,
                        0xc3, // mov r11d,eax
                        0x41,
                        0x83,
                        0xe3,
                        TAG_MASK as u8, // and r11d,mask
                        0x41,
                        0x83,
                        0xfb,
                        CALLABLE_TAG as u8, // cmp r11d,tag
                        0x0f,
                        0x85, // jne bad-call
                    ]) =>
            {
                let offset = (ENTRY_OFFSET - CALLABLE_TAG) as u8;
                let call = [0xff, 0x50, offset];
                let jump = [0x48, 0x8d, 0x65, 0, 0x5d, 0xff, 0x60, offset];
                let guard = [0x48, 0x83, 0x3c, 0x24, 6, 0x77, jump.len() as u8];
                // Symbol resolution rejoins before sampling. Require both
                // relocations in either sampler before accepting the
                // original call or tail jump and its return map.
                let mut dispatch = end as usize;
                if text[dispatch..].starts_with(&[0x4c, 0x8d, 0x1d]) {
                    required_patch = Some((end + 3, PROFILE_INVOKE));
                    dispatch += if text[dispatch..].get(7..9) == Some(&[0x41, 0x81]) {
                        21
                    } else {
                        32
                    };
                }
                let code = text.get(dispatch..).ok_or(LoadError::Fixup)?;
                let tail = !code.starts_with(&call);
                if tail {
                    // A tail jump leaves no return map. Neither side may
                    // leave stack arguments between the surviving frames.
                    // A sparse object polls first under a map of its own,
                    // as a named tail call does.
                    if incoming_words != 0
                        || !matches!(&before[..before.len() - 20], [.., 0xb9, 0..=6, 0, 0, 0])
                    {
                        return Err(LoadError::Fixup);
                    }
                    if ranged {
                        if !code
                            .strip_prefix(&guard)
                            .is_some_and(|s| s.starts_with(&jump))
                        {
                            return Err(LoadError::Fixup);
                        }
                    } else if !code.starts_with(&jump) {
                        return Err(LoadError::Fixup);
                    }
                }
                if ranged || !tail {
                    let pc = dispatch + if tail { guard.len() + jump.len() } else { 0 };
                    if !text[pc..].starts_with(&call) || result_start(pc + call.len()).is_none() {
                        return Err(LoadError::Fixup);
                    }
                    sites.push(((pc + call.len()) as u32, Site::Return));
                }
                symbol_calls.push((value, end));
                Destination::Local(value)
            }
            fixup::LITERAL if literal_load(before, &text[end as usize..]) => {
                Destination::Literal(value)
            }
            fixup::SYMBOL | fixup::STRING if literal_load(before, &text[end as usize..]) => {
                root(kind, value)
            }
            fixup::POLL_RETURN
                if before.ends_with(&[0x48, 0x8d, 0x15])
                    && text[end as usize..].starts_with(&[0xff, 0xd0, 0x85, 0xc0, 0x0f, 0x85])
                    && value == end + 2 =>
            {
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            fixup::CHECKPOINT_BEFORE | fixup::CHECKPOINT_AFTER_CALL
                if value == end + 2 && before.ends_with(&[0x48, 0x8d, 0x15]) =>
            {
                // Verify the complete checkpoint template. The local skips
                // both land just beyond the indirect jump.
                let start = value.checked_sub(31).ok_or(LoadError::Resume)?;
                let landing = value
                    .checked_add(18)
                    .filter(|&v| v < len)
                    .ok_or(LoadError::Resume)?;
                let block = &text[start as usize..landing as usize];
                if !block.starts_with(&[0x49, 0x8b, 0x87])
                    || block[3..7] != EXEC_CHECKPOINT.to_le_bytes()
                    || block[7..12] != [0x48, 0x85, 0xc0, 0x0f, 0x84]
                    || block[16..25] != [0x4c, 0x89, 0xff, 0x48, 0x89, 0xee, 0x48, 0x8d, 0x15]
                    || block[29..37] != [0xff, 0xd0, 0x48, 0x83, 0xf8, 1, 0x0f, 0x84]
                    || block[41..43] != [0x0f, 0x82]
                    || block[47..] != [0xff, 0xe0]
                {
                    return Err(LoadError::Resume);
                }
                let phase = if kind == fixup::CHECKPOINT_BEFORE {
                    Phase::Before
                } else {
                    Phase::AfterCall
                };
                checkpoints.push(Checkpoint {
                    operation: 0,
                    phase,
                    return_pc: value,
                    landing,
                });
                sites.push((value, Site::Poll));
                Destination::Local(value)
            }
            fixup::DEOPT if before.ends_with(&[0x4d, 0x8d, 0x5f, EXEC_DEOPTS as u8, 0xe9]) => {
                Destination::Resume(value, Phase::Before, None)
            }
            RETURN_BARRIER
                if before.ends_with(&[0x4c, 0x8b, 0x1d])
                    && text[end as usize..].starts_with(&[0x4d, 0x85, 0xdb, 0x0f, 0x84]) =>
            {
                Destination::ReturnBarrier(value)
            }
            EXIT_BEFORE | EXIT_AFTER_CALL | EXIT_AFTER_POLL => {
                let phase = match kind {
                    EXIT_BEFORE => Phase::Before,
                    EXIT_AFTER_CALL => Phase::AfterCall,
                    _ => Phase::AfterPoll,
                };
                Destination::Resume(value, phase, Some(exit_extent(before, ranged, homes)?))
            }
            fixup::GUARD_SLOT
                if before.ends_with(&[0x4c, 0x8b, 0x1d])
                    && text[end as usize..].starts_with(&[0x4c, 0x3b, 0x1d]) =>
            {
                required_patch = Some((end + 3, fixup::GUARD_EXPECTED));
                Destination::Slot(value)
            }
            fixup::GUARD_EXPECTED
                if before.ends_with(&[0x4c, 0x3b, 0x1d])
                    && text[end as usize..].starts_with(&[0x0f, 0x85]) =>
            {
                let Some((_, Destination::Slot(slot))) = patches.last() else {
                    return Err(LoadError::Fixup);
                };
                if expected.is_none() {
                    return Err(LoadError::Fixup);
                }
                Destination::Expected(value, *slot)
            }
            _ => return Err(LoadError::Fixup),
        };
        if prefix != 0 && matches!(destination, Destination::Local(target) if target < prologue) {
            return Err(LoadError::Fixup);
        }
        patches.push((pos, destination));
    }
    for (start, call) in symbol_calls {
        symbol_dispatch(text, &patches, start, call, size).ok_or(LoadError::Fixup)?;
    }
    let frame = Frame {
        tagged_end: homes * WORD,
        scalar_end: if ranged { size } else { storage },
        control_end: if ranged { size } else { storage },
        size,
        outgoing_bytes: 0,
        incoming_words,
    };
    let live: Vec<_> = (1..=homes)
        .map(|n| (Location::Stack(-((n * WORD) as i32)), MAP_TAGGED))
        .collect();
    let mut returns = Vec::new();
    let mut polls = Vec::new();
    let mut maps = Vec::with_capacity(reserve(calls));
    for _ in 0..calls {
        let word = r.word()?;
        let pc = word & 0x7fff_ffff;
        let site = if word == pc {
            returns.push(pc);
            Site::Return
        } else {
            polls.push(pc);
            Site::Poll
        };
        maps.push(Map {
            pc,
            site,
            live: &live,
        });
    }
    let terminal = |pc: u32| {
        result_start(pc as usize).is_some_and(|start| {
            text.get(start..start + 7) == Some(&[0xf8, 0x48, 0x8d, 0x65, 0, 0x5d, 0xc3])
        })
    };
    let mut return_masks = Vec::new();
    let mut poll_masks = Vec::new();
    let mut selected = Vec::new();
    if sparse {
        // The bitmap stream follows physical PC order, including outlined polls.
        for map in &maps {
            let mut mask = u64::from(r.word()?);
            if wide {
                mask |= u64::from(r.word()?) << 32;
            }
            if homes < 64 && mask >> homes != 0 {
                return Err(LoadError::Format);
            }
            match map.site {
                Site::Return if mask == 0 || !terminal(map.pc) => return_masks.push(mask),
                Site::Poll if wide => poll_masks.push(mask),
                _ => return Err(LoadError::Format),
            }
            selected.push(
                live.iter()
                    .take(64)
                    .enumerate()
                    .filter_map(|(i, &loc)| (mask & (1 << i) != 0).then_some(loc))
                    .collect::<Vec<_>>(),
            );
        }
        for (map, slots) in maps.iter_mut().zip(&selected) {
            map.live = slots;
        }
    }
    verify::maps(Target::X64, frame, len, &sites, &maps).map_err(LoadError::Abi)?;
    let mut resumes = Vec::with_capacity(reserve(states));
    let mut keys = ResumeKeys::new(states);
    let mut outlined = HashMap::new();
    let mut packet_returns = HashSet::new();
    // A direct forwarding call has only a stack map. A register
    // return can have the same epilogue and an explicit live-results
    // resume at its first byte. Match that PC before skipping the call.
    let mut pending = returns.iter().copied();
    let mut osr_sources: Vec<crate::osr::Entry> = Vec::new();
    let mut osr_entries: Vec<crate::osr::Entry> = Vec::new();
    let mut prev = None;
    for _ in 0..states {
        let (operation, kind, pc) = r.record(compact)?;
        if prefix != 0 && pc < prologue + frame_prologue {
            return Err(LoadError::Resume);
        }
        if matches!(kind, state::LOOP_HEADER | state::OSR_ENTRY) {
            if kind == state::LOOP_HEADER {
                if prev != Some((operation, pc))
                    || !osr_entries.is_empty()
                    || osr_sources.iter().any(|e| e.operation == operation)
                {
                    return Err(LoadError::Resume);
                }
                osr_sources.push(crate::osr::source(operation, pc, homes, text)?);
            } else {
                if !osr_sources.is_empty()
                    || prev.is_none_or(|(_, p)| p >= pc)
                    || osr_entries
                        .iter()
                        .any(|e| e.operation == operation || e.pc >= pc)
                {
                    return Err(LoadError::Resume);
                }
                osr_entries.push(
                    crate::osr::target(operation, pc, homes, ranged, text, &patches, &resumes)
                        .ok_or(LoadError::Resume)?,
                );
            }
            continue;
        }
        if !osr_entries.is_empty() {
            return Err(LoadError::Resume);
        }
        let phase = match kind {
            state::BEFORE => Phase::Before,
            state::AFTER_CALL | state::AFTER_CALL_LIVE => Phase::AfterCall,
            state::AFTER_POLL => Phase::AfterPoll,
            17..=31 if X64_ROOT_MASK & (1 << (kind - 16)) != 0 => Phase::AfterCall,
            _ => return Err(LoadError::Resume),
        };
        let live_results = kind == state::AFTER_CALL_LIVE;
        let primary_register = (17..=31).contains(&kind).then(|| (kind - 16) as u8);
        if pc >= len || prev.is_some_and(|(_, p)| pc < p) || !keys.insert(operation, phase) {
            return Err(LoadError::Resume);
        }
        // The legacy selector uses the same test to deopt directly to T1,
        // with no native poll map or AfterPoll record.
        if !polls.is_empty() && phase == Phase::Before && poll_request(&text[pc as usize..]) {
            // Labels and eliminated copies can share the poll PC.
            // Only the last Before record there owns the instruction.
            if let Some((alias, at)) = prev
                && at == pc
            {
                outlined.remove(&alias);
            }
            outlined.insert(operation, pc);
        }
        if phase == Phase::AfterPoll {
            // TEST EAX,EAX and JNE transfer follow the mapped return.
            // The landing is exactly after the status check.
            let ret = pc.checked_sub(8).ok_or(LoadError::Resume)?;
            let (op, start) = prev.ok_or(LoadError::Resume)?;
            let index = polls.binary_search(&ret).map_err(|_| LoadError::Resume)?;
            if let Some(before) = outlined.remove(&operation) {
                let mask = poll_masks.get(index).copied();
                outlined_poll(text, &patches, homes, before, ret, start, mask)
                    .ok_or(LoadError::Resume)?;
            } else if op != operation || start >= ret {
                return Err(LoadError::Resume);
            }
            if !text[ret as usize..].starts_with(&[0x85, 0xc0, 0x0f, 0x85])
                || !matches!(
                    patches
                        .binary_search_by_key(&(ret + 4), |(p, _)| *p)
                        .ok()
                        .map(|i| &patches[i].1),
                    Some(Destination::Local(_))
                )
            {
                return Err(LoadError::Resume);
            }
        }
        let mut direct_call = None;
        let mut direct_bind = false;
        if phase == Phase::AfterCall {
            let call = pending
                .find(|&call| {
                    !terminal(call)
                        || (live_results && result_start(call as usize) == Some(pc as usize))
                })
                .ok_or(LoadError::Resume)?;
            // Both named call forms have a verified slot load and
            // CALL. Only direct fixed-prefix sites set ECX immediately
            // before that load. APPLY computes its count dynamically.
            let slot_end = sampled_calls
                .binary_search_by_key(&call, |&(pc, _)| pc)
                .map_or(call - 3, |i| sampled_calls[i].1);
            if let [.., 0xb9, a, b, c, d, 0x48, 0x8b, 0x05, _, _, _, _] = &text[..slot_end as usize]
            {
                // Only a terminal forwarding parent can recover with live
                // results. Other register consumers require their own state.
                if !live_results || terminal(call) {
                    direct_call = Some((call - 3, u32::from_le_bytes([*a, *b, *c, *d])));
                }
            }
            // After JC rel32 the entire primary move or packet
            // publication must complete before an after-call resume.
            let result = text
                .get(result_start(call as usize).ok_or(LoadError::Resume)?..pc as usize)
                .ok_or(LoadError::Resume)?;
            if live_results != result.is_empty() {
                return Err(LoadError::Resume);
            }
            let single = result.len() == 7 && result.starts_with(&[0x48, 0x89, 0x85]);
            let packet = result.len() == 13
                && result.starts_with(&[0x48, 0x89, 0xc6, 0x4c, 0x89, 0xff, 0x41, 0xff, 0x97])
                && result[9..] == EXEC_CAPTURE.to_le_bytes();
            // An adjacent T1 binder skips exactly the recovery load.
            // The resume PC itself must still consume a published packet.
            if result == [0xeb, 25] {
                let restore = text
                    .get(pc as usize..pc as usize + 25)
                    .ok_or(LoadError::Resume)?;
                if sparse
                    || primary_register.is_some()
                    || restore[..6] != [0x4c, 0x89, 0xff, 0x41, 0xff, 0x97]
                    || restore[6..10] != EXEC_RESTORE.to_le_bytes()
                    || restore[10..]
                        != [
                            0x48, 0x8b, 0x08, 0x48, 0x8b, 0x50, 16, 0x4c, 0x8b, 0x40, 24, 0x48,
                            0x8b, 0x40, 8,
                        ]
                {
                    return Err(LoadError::Resume);
                }
                direct_bind = true;
            }
            if packet || direct_bind {
                packet_returns.insert(pc);
            }
            let published = match primary_register {
                Some(reg) => result == [0x48 | (reg >> 3), 0x89, 0xc0 | (reg & 7)],
                None => single || packet || direct_bind || live_results,
            };
            if prev.is_none_or(|(op, p)| op != operation || p >= call) || !published {
                return Err(LoadError::Resume);
            }
        }
        resumes.push(Resume {
            operation,
            phase,
            pc,
            primary_register,
            live_results,
            direct_bind,
            direct_call,
            #[cfg(target_arch = "aarch64")]
            slot: None,
            packet: phase == Phase::AfterCall && packet_returns.contains(&pc),
        });
        prev = Some((operation, pc));
    }
    let inline_polls = read_inline_polls(&mut r, (extra / 12) as usize, &polls)?;
    if !outlined.is_empty() || next_inline.is_some() {
        return Err(LoadError::Resume);
    }
    if required_patch.is_some() {
        return Err(LoadError::Fixup);
    }
    // A revocable caller must check every normal continuation immediately
    // after publishing the result. The valid edge skips exactly one exit.
    let mut barriers = HashSet::new();
    let mut overflow_exits = HashSet::new();
    let mut guard_exits = HashSet::new();
    for (index, end) in self_calls {
        let Some(
            [
                (guard, Destination::Local(miss)),
                (carry, Destination::Local(_)),
            ],
        ) = patches.get(index + 1..index + 3)
        else {
            return Err(LoadError::Fixup);
        };
        if *guard != end + 13 || *carry != end + 24 {
            return Err(LoadError::Fixup);
        }
        let next = patches.partition_point(|(at, _)| at < miss);
        let Some((jump, Destination::Resume(op, Phase::Before, Some(_)))) = patches.get(next)
        else {
            return Err(LoadError::Resume);
        };
        let i = resumes.partition_point(|r| r.pc <= end - 12);
        if i == 0
            || resumes[i - 1].phase != Phase::Before
            || resumes[i - 1].operation != *op
            || resumes.get(i).is_none_or(|r| {
                r.phase != Phase::AfterCall || r.operation != *op || r.pc <= end + 28
            })
            || *miss <= resumes.last().unwrap().pc
            || exit_span(&text[..*jump as usize], ranged)
                .is_none_or(|span| jump - miss < span as u32)
            || !guard_exits.insert(next)
        {
            return Err(LoadError::Resume);
        }
    }
    for (index, (pos, dest)) in patches.iter().enumerate() {
        // Tag, bounds and overflow branches must each agree with the
        // cold exit's owner.
        // Repair and home moves contain no relocations.
        if let Destination::Local(target) = dest
            && resumes.last().is_some_and(|last| *target > last.pc)
            && let Some((width, entry_only)) = match &text[..*pos as usize] {
                [.., 0x0f, 0x80] => Some((2, false)),
                [.., 0xa8, 1, 0x0f, 0x85] => Some((4, false)),
                [.., 0x40 | 0x41, 0xf6, 0xc0..=0xc7, 1, 0x0f, 0x85] => Some((6, false)),
                // CHECK-ARRAY-INDEX emits CMP R11,[RAX+length-tag]
                // and JAE. This can be the only remaining guard when
                // the index and octet value are both proven fixnums.
                [.., 0x4c, 0x3b, 0x58, d, 0x0f, 0x83] if *d == 8 - HEAP_TAG as u8 => {
                    Some((6, false))
                }
                // A proven argument domain can leave only the binding
                // guard at an inlined call. Expected already verifies
                // the paired slot load and compare. Include the owner's
                // nine bytes of relaxation space in the Before interval.
                [.., 0x0f, 0x85]
                    if index > 0
                        && matches!(patches[index - 1], (at, Destination::Expected(0, _)) if at + 6 == *pos)
                        && *pos >= 25
                        && text[*pos as usize - 25..*pos as usize - 16]
                            == [0x66, 0x0f, 0x1f, 0x84, 0, 0, 0, 0, 0] =>
                {
                    Some((25, false))
                }
                [.., 0x0f, 0x85] if index > 0 && rest_start.is_none() => {
                    reader_guard_width(text, &patches[index - 1], *pos, *target).map(|w| (w, true))
                }
                _ => None,
            }
        {
            let next = patches.partition_point(|(at, _)| at < target);
            if let Some((jump, Destination::Resume(op, phase, Some(_)))) = patches.get(next) {
                let i = resumes.partition_point(|r| r.pc <= pos - width);
                if i == 0
                    || (entry_only && i != 1)
                    || resumes[i - 1].phase != Phase::Before
                    || resumes[i - 1].operation != *op
                    || *phase != Phase::Before
                    || resumes.get(i).is_none_or(|r| r.pc < pos + 4)
                    || exit_span(&text[..*jump as usize], ranged)
                        .is_none_or(|span| jump - target < span as u32)
                    || (width == 2 && !overflow_exits.insert(next))
                {
                    return Err(LoadError::Resume);
                }
                if width != 2 {
                    guard_exits.insert(next);
                }
            }
        }
        if let Destination::ReturnBarrier(op) = dest {
            let Some(
                [
                    (skip, Destination::Local(valid)),
                    (jump, Destination::Resume(site, phase, Some(_))),
                ],
            ) = patches.get(index + 1..index + 3)
            else {
                return Err(LoadError::Resume);
            };
            if *skip != pos + 9
                || *valid != jump + 4
                || site != op
                || !barriers.insert((*op, *phase, pos - 3))
            {
                return Err(LoadError::Resume);
            }
        }
        if let Destination::Resume(op, phase, Some(_)) = dest {
            let live = text[*pos as usize - 6] == 0xbe;
            if live && *phase != Phase::AfterCall {
                return Err(LoadError::Resume);
            }
            if overflow_exits.remove(&index) | guard_exits.remove(&index) {
                continue;
            }
            let i = resumes.partition_point(|r| r.pc <= *pos);
            let span = exit_span(&text[..*pos as usize], ranged).ok_or(LoadError::Resume)? as u32;
            if i == 0
                || resumes[i - 1].operation != *op
                || resumes[i - 1].phase != *phase
                || resumes[i - 1].live_results != live
                || (live
                    && (resumes[i - 1].pc + 16 != pos - span
                        || !barriers.contains(&(*op, *phase, resumes[i - 1].pc))))
                || resumes[i - 1].pc > pos - span
                || resumes.get(i).is_some_and(|r| r.pc < pos + 4)
            {
                return Err(LoadError::Resume);
            }
        }
    }
    if !barriers.is_empty() {
        if resumes
            .iter()
            .filter(|r| r.phase == Phase::AfterPoll)
            .count()
            != polls.len()
        {
            return Err(LoadError::Resume);
        }
        // The dispatch table branches after the unwinder has already
        // installed the target's dynamic state and packet.
        let unwind = [
            &[0x48, 0x89, 0xee, 0xba][..],
            &CTRL_UNWIND.to_le_bytes(),
            &[
                0xb9, 0, 0, 0, 0, 0x45, 0x31, 0xc0, 0x4c, 0x89, 0xff, 0x41, 0xff, 0x97,
            ],
            &EXEC_CONTROL.to_le_bytes(),
        ]
        .concat();
        for (at, _) in text
            .windows(unwind.len())
            .enumerate()
            .filter(|(_, w)| *w == unwind)
        {
            let start = at + unwind.len();
            for (i, row) in text[start..].chunks_exact(11).enumerate() {
                if row[0] != 0x3d || row[5..7] != [0x0f, 0x84] {
                    break;
                }
                let pos = (start + i * 11 + 7) as u32;
                let index = patches.partition_point(|(at, _)| *at < pos);
                let Some((at, Destination::Local(target))) = patches.get(index) else {
                    return Err(LoadError::Resume);
                };
                if *at != pos
                    || !resumes.iter().any(|r| {
                        r.pc == *target
                            && r.phase == Phase::Before
                            && barriers.contains(&(r.operation, r.phase, r.pc))
                    })
                {
                    return Err(LoadError::Resume);
                }
            }
        }
        for r in &resumes {
            if !barriers.remove(&(r.operation, r.phase, r.pc)) && r.phase != Phase::Before {
                return Err(LoadError::Resume);
            }
        }
        if !barriers.is_empty() {
            return Err(LoadError::Resume);
        }
    }
    for (pos, kind, operation) in profile_sites {
        let index = resumes.partition_point(|r| r.pc <= pos);
        if kind == PROFILE_ENTRY {
            if operation != 0 || index != 0 {
                return Err(LoadError::Resume);
            }
        } else if index == 0
            || resumes[index - 1].operation != operation
            // A tail call polls between its first PC and the dispatch.
            || !matches!(resumes[index - 1].phase, Phase::Before | Phase::AfterPoll)
        {
            return Err(LoadError::Resume);
        }
    }
    if pending.any(|call| !terminal(call)) {
        return Err(LoadError::Resume);
    }
    for point in &mut checkpoints {
        let start = point.return_pc - 31;
        if !patches
            .iter()
            .any(|(p, d)| *p == start + 37 && matches!(d, Destination::Local(_)))
        {
            return Err(LoadError::Resume);
        }
        for pos in [start + 12, start + 43] {
            if !patches
                .iter()
                .any(|(p, d)| *p == pos && matches!(d, Destination::Local(t) if *t==point.landing))
            {
                return Err(LoadError::Resume);
            }
        }
        let r = resumes
            .iter()
            .rev()
            .find(|r| r.phase == point.phase && r.pc == start)
            .ok_or(LoadError::Resume)?;
        if point.phase == Phase::AfterCall && !packet_returns.contains(&start) {
            return Err(LoadError::Resume);
        }
        point.operation = r.operation;
    }
    for source in &osr_sources {
        if !checkpoints.iter().any(|c| {
            c.operation == source.operation
                && c.phase == Phase::Before
                && c.return_pc == source.pc + 31
        }) {
            return Err(LoadError::Resume);
        }
    }
    Ok(Verified {
        target: Target::X64,
        metadata: Metadata {
            inline_polls,
            osr_sources,
            osr_entries,
            checkpoints,
            definition,
            revision,
            arity,
            rest_start,
            frame,
            returns,
            return_masks,
            poll_masks,
            polls,
            resumes,
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            saved_resumes: None,
        },
        text,
        patches,
    })
}

#[cfg(test)]
mod tests {
    use super::{Phase, ResumeKeys, count_guard, literal_load};

    #[test]
    fn inline_sites_require_exact_polls_and_bounded_chains() {
        let read = |rows: &[[u32; 3]]| {
            let bytes: Vec<_> = rows
                .iter()
                .flatten()
                .flat_map(|w| w.to_le_bytes())
                .collect();
            super::read_inline_polls(&mut super::Reader(&bytes), rows.len(), &[24, 64])
        };
        let sites = read(&[[24, 1, 7], [24, 2, 3], [24, 3, 5], [64, 1, 9], [64, 4, 5]]).unwrap();
        assert_eq!(sites.len(), 5);
        assert_eq!(
            (sites[2].pc, sites[2].definition, sites[2].operation),
            (24, 3, 5)
        );
        assert!(read(&[[25, 1, 7], [25, 2, 3]]).is_err());
        assert!(read(&[[24, 1, 7], [64, 1, 7], [64, 2, 3]]).is_err());
        assert!(read(&[[64, 1, 7], [64, 2, 3], [24, 1, 7], [24, 2, 3]]).is_err());
        assert!(read(&[[24, 1, 7], [24, 0, 3]]).is_err());
        assert!(read(&[[24, 1, 7]; 17]).is_err());
    }

    #[test]
    fn count_guards_require_complete_branches_and_nonnegative_short_counts() {
        let mut short = [0x48, 0x83, 0xf9, 127, 0x0f, 0x87, 0, 0, 0, 0];
        assert_eq!(count_guard(&short).unwrap(), (127, 0x87, &[][..]));
        for len in 0..short.len() {
            assert!(count_guard(&short[..len]).is_err());
        }
        short[3] = 128;
        assert!(count_guard(&short).is_err());
        let long = [0x48, 0x81, 0xf9, 128, 0, 0, 0, 0x0f, 0x82, 0, 0, 0, 0];
        assert_eq!(count_guard(&long).unwrap(), (128, 0x82, &[][..]));
    }

    #[test]
    fn resume_keys_reject_duplicates_across_dense_and_sparse_ids() {
        let mut keys = ResumeKeys::new(24);
        for fresh in [true, false] {
            for phase in [Phase::Before, Phase::AfterCall, Phase::AfterPoll] {
                for op in [0, 24, 25, u32::MAX] {
                    assert_eq!(keys.insert(op, phase), fresh);
                }
            }
        }
    }

    #[test]
    fn literal_relocations_require_rip_relative_tagged_destinations() {
        assert!(literal_load(&[0x48, 0x8b, 0x05], &[0x48, 0x89, 0x85]));
        assert!(literal_load(&[0x4c, 0x8b, 0x05], &[])); // R8
        assert!(!literal_load(&[0x48, 0x8b, 0x05], &[])); // RAX without publication
        assert!(!literal_load(&[0x48, 0x8b, 0x25], &[])); // RSP
        assert!(!literal_load(&[0x4c, 0x8b, 0x3d], &[])); // R15
        assert!(!literal_load(&[0x4c, 0x8b, 0x85], &[])); // RBP-relative
    }
}
