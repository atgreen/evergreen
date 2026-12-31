// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One owner per execution. Only suspended packets participate in root scans.
use super::Execution;
use crate::abi::{COUNT_LIMIT, STACK_ARGUMENT_LIMIT};
use crate::data::ArgumentVector;

// A failed traversal no longer needs its cycle anchor. Reuse that root
// for the offending tail until pending-error conversion or packet unwind.
#[derive(PartialEq)]
enum ListRoot {
    Anchor(usize),
    Dotted(usize),
}

#[derive(Default)]
struct Packet {
    prefix: [usize; 4], // count, primary, secondary, tertiary
    tail: Vec<usize>,
    list_root: Option<ListRoot>,
    rest: Option<ArgumentVector>,
}

impl Packet {
    fn values(&self) -> impl Iterator<Item = usize> + '_ {
        self.prefix[1..]
            .iter()
            .chain(&self.tail)
            .copied()
            .take(self.prefix[0])
    }

    fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        let count = self.prefix[0];
        self.prefix[1..]
            .iter_mut()
            .chain(self.tail.iter_mut())
            .take(count)
            .chain(self.list_root.iter_mut().map(|root| match root {
                ListRoot::Anchor(word) | ListRoot::Dotted(word) => word,
            }))
            .chain(self.rest.iter_mut().flat_map(ArgumentVector::roots))
    }
}

#[derive(Default)]
pub(super) struct Packets {
    pub scratch: Vec<usize>,
    slots: Vec<Packet>,
    depth: usize,
    pub(super) vector: ArgumentVector,
    packing: Option<(usize, usize, usize)>, // source packet, offset, arguments visited
    arguments: Vec<usize>,                  // count, six register words and an optional stack tail
    // The arguments of a suspended call while other Lisp runs (wasm.rs).
    #[cfg(target_family = "wasm")]
    pub(super) held: Vec<usize>,
}

impl Packets {
    pub fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        let active = self.packing.is_some();
        #[cfg(target_family = "wasm")]
        let held = self.held.iter_mut();
        #[cfg(not(target_family = "wasm"))]
        let held = std::iter::empty();
        self.slots[..self.depth]
            .iter_mut()
            .flat_map(Packet::roots)
            .chain(
                self.vector
                    .roots()
                    .take(if active { usize::MAX } else { 0 }),
            )
            .chain(held)
    }

    pub fn depth(&self) -> usize {
        self.depth
    }

    pub(super) fn take_dotted_tail(&mut self) -> Option<usize> {
        let packet = self.slots[..self.depth].last_mut()?;
        if let Some(ListRoot::Dotted(tail)) = packet.list_root {
            packet.list_root = None;
            Some(tail)
        } else {
            None
        }
    }

    pub fn unwind_to(&mut self, depth: usize, preserve: bool) {
        self.packing = None;
        assert!(depth + usize::from(preserve) <= self.depth);
        // Consecutive bindings commonly have identical saved depths.
        if preserve && depth != self.depth - 1 {
            self.slots.swap(depth, self.depth - 1);
        }
        self.depth = depth + usize::from(preserve);
    }

    pub fn reset(&mut self) {
        self.packing = None;
        self.depth = 0;
    }

    pub(super) fn reserve_packet(&mut self) -> Result<(), std::collections::TryReserveError> {
        if self.depth == self.slots.len() {
            self.slots.try_reserve(1)?;
            self.slots.push(Packet::default());
        }
        Ok(())
    }

    /// Whether every saved packet from DEPTH up is an empty reservation
    /// that a suspended call made for its results.
    pub(super) fn empty_above(&self, depth: usize) -> bool {
        depth <= self.depth
            && self.slots[depth..self.depth]
                .iter()
                .all(|p| p.prefix[0] == 0 && p.list_root.is_none() && p.rest.is_none())
    }

    /// Reserve empty packets again until DEPTH of them are saved.
    pub(super) fn restore_empty(&mut self, depth: usize) -> bool {
        while self.depth < depth {
            if self.reserve_packet().is_err() {
                return false;
            }
            self.push_empty();
        }
        self.depth == depth
    }

    pub(super) fn push_empty(&mut self) {
        // The owning protect record reserved this slot before it was armed.
        assert!(self.depth < self.slots.len());
        self.slots[self.depth].prefix[0] = 0;
        self.slots[self.depth].list_root = None;
        self.slots[self.depth].rest = None;
        self.depth += 1;
    }

    fn prepare(&mut self, tail: usize) -> Result<(), std::collections::TryReserveError> {
        if tail == 0 {
            self.reserve_packet()?;
            self.push_empty();
        } else if tail > self.scratch.len() {
            self.scratch.try_reserve(tail - self.scratch.len())?;
            self.scratch.resize(tail, 0);
        }
        Ok(())
    }
}

enum ListError {
    Type,
    Storage,
}

impl Packet {
    fn extend_list(
        &mut self,
        heap: &super::ConsSpace,
        cursor: usize,
    ) -> Result<usize, ListError> {
        self.extend_list_with(heap.nil(), |v| heap.fields(v), cursor)
    }

    /// EXTEND_LIST with a cons reader: the locked one, or while threads
    /// run, one that needs no heap lock.
    fn extend_list_with(
        &mut self,
        nil: usize,
        fields: impl Fn(usize) -> Option<(usize, usize)>,
        mut cursor: usize,
    ) -> Result<usize, ListError> {
        for _ in 0..32 {
            if cursor == nil {
                break;
            }
            let Some((item, next)) = fields(cursor) else {
                self.list_root = Some(ListRoot::Dotted(cursor));
                return Err(ListError::Type);
            };
            let n = self.prefix[0];
            if n >= COUNT_LIMIT as usize - 1 {
                return Err(ListError::Storage);
            }
            // Brent's cycle check uses a single moving root. Compare
            // before replacing the anchor at positions 0, 1, 3, 7, ...
            if self.list_root == Some(ListRoot::Anchor(cursor)) {
                return Err(ListError::Type);
            }
            if (n + 1).is_power_of_two() {
                self.list_root = Some(ListRoot::Anchor(cursor));
            }
            if n < 3 {
                self.prefix[n + 1] = item;
            } else if n - 3 < self.tail.len() {
                self.tail[n - 3] = item;
            } else {
                self.tail.try_reserve(1).map_err(|_| ListError::Storage)?;
                self.tail.push(item);
            }
            self.prefix[0] = n + 1;
            cursor = next;
        }
        if cursor == nil {
            self.list_root = None;
        } else if cursor == 0 {
            // Fixnum zero as a dotted tail would alias the failure sentinel.
            self.list_root = Some(ListRoot::Dotted(cursor));
            return Err(ListError::Type);
        }
        Ok(cursor)
    }
}

// The native adapter exclusively owns the heap and packet stack. Publish
// the generated allocation cursor before validating newly allocated cells.
// No Lisp collection occurs until the caller has stored the next cursor.
lisp_entry! {
pub(super) unsafe fn extend_values(exec: *mut Execution, cursor: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
    heap.advance(exec.cons_next);
    match packets.slots[packets.depth - 1].extend_list(heap, cursor) {
        Ok(next) => next,
        Err(error) => {
            exec.pending = match error {
                ListError::Type => exec.type_error,
                ListError::Storage => exec.storage_error,
            };
            0
        }
    }
}
}

lisp_entry! {
/// EXTEND_VALUES while threads run, without the heap lock. The packet is
/// this thread's own, and the conses it reads are found by the heap's
/// published spans. Every cons this thread
/// can reach lies in a grant below the shared cursor, so nothing needs
/// publishing.
pub(super) unsafe fn extend_values_unlocked(exec: *mut Execution, cursor: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let conses = unsafe { super::team::cons_view(exec) };
    match packets.slots[packets.depth - 1].extend_list_with(exec.nil, |v| conses.fields(v), cursor) {
        Ok(next) => next,
        Err(error) => {
            exec.pending = match error {
                ListError::Type => exec.type_error,
                ListError::Storage => exec.storage_error,
            };
            0
        }
    }
}
}

// Entry spills six registers and passes the caller overflow base. Read
// only supplied words. No collection or nested Lisp call is possible
// until the packet owns all surplus arguments.
lisp_entry! {
pub(super) unsafe fn save_rest(
    exec: *mut Execution,
    registers: *const usize,
    overflow: *const usize,
    count: usize,
    positional: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    if packets.prepare(0).is_err() {
        exec.pending = exec.storage_error;
        return 1;
    }
    let slot = &mut packets.slots[packets.depth - 1];
    let packed = count > STACK_ARGUMENT_LIMIT as usize;
    let end = if packed { 6 } else { count };
    let n = end.saturating_sub(positional);
    slot.tail.clear();
    if slot.tail.try_reserve(n.saturating_sub(3)).is_err() {
        packets.depth -= 1;
        exec.pending = exec.storage_error;
        return 1;
    }
    for (j, i) in (positional..end).enumerate() {
        let value = unsafe {
            if i < 6 {
                registers.add(i).read()
            } else {
                overflow.add(i - 6).read()
            }
        };
        if j < 3 {
            slot.prefix[j + 1] = value;
        } else {
            slot.tail.push(value);
        }
    }
    slot.prefix[0] = n;
    if packed {
        // Host and Lisp entry both use this execution's vector. Transfer
        // ownership in constant time instead of copying a large tail.
        debug_assert_eq!(unsafe { overflow.read() }, packets.vector.tagged());
        let mut vector = std::mem::take(&mut packets.vector);
        vector.retain_rest(positional.saturating_sub(6));
        slot.rest = Some(vector);
    }
    0
}
}

// SysV x86-64 returns the pair in RAX and RDX, AAPCS64 in X0 and X1.
// Both must be valid roots, including when the last item is NIL.
#[repr(C)]
pub(super) struct Popped {
    item: usize,
    present: usize,
}

// The native adapter grants exclusive access to this execution and its
// packet storage. The caller owns a top packet, publishes both returned
// words before any poll and releases the packet only at loop exit.
lisp_entry! {
pub(super) unsafe fn pop_value(exec: *mut Execution) -> Popped {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let slot = &mut packets.slots[packets.depth - 1];
    if let Some(vector) = &mut slot.rest {
        if let Some(item) = vector.pop_rest() {
            return Popped { item, present: 0 };
        }
        packets.vector = slot.rest.take().unwrap();
    }
    let n = slot.prefix[0];
    if n == 0 {
        return Popped {
            item: exec.nil,
            present: exec.nil,
        };
    }
    slot.prefix[0] = n - 1;
    let item = if n <= 3 {
        slot.prefix[n]
    } else {
        slot.tail[n - 4]
    };
    Popped { item, present: 0 } // tagged fixnum zero is true
}
}

enum CombineError {
    Storage,
}

impl Packets {
    fn count(&self, base: usize) -> Result<usize, CombineError> {
        self.slots[base..self.depth]
            .iter()
            .try_fold(0usize, |n, p| {
                n.checked_add(p.prefix[0])
                    .filter(|&n| n < COUNT_LIMIT as usize)
                    .ok_or(CombineError::Storage)
            })
    }

    // Suspend only at chunk boundaries. The source packets and initialized
    // destination prefix remain traced until the final dispatch.
    fn pack(&mut self, groups: usize) -> Result<bool, CombineError> {
        if self.packing.is_none() {
            let base = self
                .depth
                .checked_sub(groups)
                .ok_or(CombineError::Storage)?;
            let count = self.count(base)?;
            if count <= STACK_ARGUMENT_LIMIT as usize {
                return Ok(true);
            }
            self.vector
                .begin(count - 6)
                .map_err(|_| CombineError::Storage)?;
            self.packing = Some((base, 0, 0));
        }
        let (group, offset, seen) = self.packing.as_mut().unwrap();
        let mut budget = 256;
        while *group < self.depth {
            let part = &self.slots[*group];
            if *offset == part.prefix[0] {
                *group += 1;
                *offset = 0;
                continue;
            }
            if budget == 0 {
                return Ok(false);
            }
            if *seen >= 6 {
                let item = if *offset < 3 {
                    part.prefix[*offset + 1]
                } else {
                    part.tail[*offset - 3]
                };
                self.vector.push(item);
            }
            *offset += 1;
            *seen += 1;
            budget -= 1;
        }
        Ok(true)
    }

    // Collapse the producer suffix into one rooted packet. For a named
    // call that packet becomes the reservation for the callee's results,
    // unless the call is in tail position and returns its registers.
    fn combine(
        &mut self,
        groups: usize,
        call: bool,
        tail: bool,
        nil: usize,
    ) -> Result<(), CombineError> {
        let base = self
            .depth
            .checked_sub(groups)
            .ok_or(CombineError::Storage)?;
        if groups == 0 {
            self.prepare(0).map_err(|_| CombineError::Storage)?;
        }
        let count = self.count(base)?;
        let parts = &mut self.slots[base..self.depth];
        if call {
            let packed = count > STACK_ARGUMENT_LIMIT as usize;
            let words = if packed { 8 } else { 1 + count.max(6) };
            self.arguments
                .try_reserve(words.saturating_sub(self.arguments.len()))
                .map_err(|_| CombineError::Storage)?;
            self.arguments.resize(words, nil);
            self.arguments[1 + count.min(6)..].fill(nil);
            self.arguments[0] = count;
            let end = if packed { 7 } else { words };
            for (dst, value) in self.arguments[1..end]
                .iter_mut()
                .zip(parts.iter().flat_map(Packet::values))
            {
                *dst = value;
            }
            if packed {
                if self.packing.take() != Some((self.depth, 0, count)) {
                    return Err(CombineError::Storage);
                }
                self.arguments[7] = self.vector.tagged();
            }
            parts[0].prefix[0] = 0;
        } else {
            let (out, rest) = parts.split_first_mut().unwrap();
            let tail = count.saturating_sub(3);
            if tail > out.tail.len() {
                out.tail
                    .try_reserve(tail - out.tail.len())
                    .map_err(|_| CombineError::Storage)?;
                out.tail.resize(tail, 0);
            }
            let start = out.prefix[0];
            for (i, value) in (start..).zip(rest.iter().flat_map(Packet::values)) {
                if i < 3 {
                    out.prefix[i + 1] = value;
                } else {
                    out.tail[i - 3] = value;
                }
            }
            if count == 0 {
                out.prefix[1] = nil;
            }
            out.prefix[0] = count;
            // VALUES as a callable can publish its rest packet directly.
            // A packed entry owns the suffix separately from the first six.
            if let Some(mut vector) = out.rest.take() {
                debug_assert!(groups == 1 && count == 6);
                let extra = vector.remaining();
                out.tail
                    .try_reserve(extra)
                    .map_err(|_| CombineError::Storage)?;
                out.tail.extend(vector.roots().map(|v| *v));
                out.prefix[0] += extra;
                self.vector = vector;
            }
        }
        self.depth = base + usize::from(!(call && tail));
        Ok(())
    }
}

// The entry adapter owns the execution and packet stack exclusively.
// Return NIL for ready, tagged one to poll and retry, zero for transfer.
lisp_entry! {
pub(super) unsafe fn pack(exec: *mut Execution, groups: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    match packets.pack(groups) {
        Ok(true) => exec.nil,
        Ok(false) => 2,
        Err(_) => {
            exec.pending = exec.storage_error;
            0
        }
    }
}
}

// Noncollecting helper. Generated code must copy stack and register arguments and
// enter the callee before another service request or packet operation.
// CALL is 0 for values, 1 for a call whose results are captured into the
// reserved packet, and 2 for a tail call that returns them in registers.
lisp_entry! {
pub(super) unsafe fn combine(
    exec: *mut Execution,
    groups: usize,
    call: usize,
) -> *const usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    match packets.combine(groups, call != 0, call == 2, exec.nil) {
        Ok(()) => packets.arguments.as_ptr(),
        Err(error) => {
            exec.pending = match error {
                CombineError::Storage => exec.storage_error,
            };
            std::ptr::null()
        }
    }
}
}

impl Execution {
    fn refresh(&mut self) {
        // The adapter owns this storage exclusively until managed return.
        let scratch = unsafe { &mut (*self.packets.cast::<Packets>()).scratch };
        self.scratch = scratch.as_mut_ptr();
        self.capacity = scratch.len();
    }
}

// Reserve a packet before evaluating a producer, or grow scratch before
// loading any result registers. The caller still has all sources in homes.
lisp_entry! {
pub(super) unsafe fn prepare(exec: *mut Execution, tail: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    // A zero request pushes a packet, but only growing the separate
    // scratch vector can change the address or length cached by Lisp.
    let grows = tail > packets.scratch.len();
    if tail >= COUNT_LIMIT as usize - 3 || packets.prepare(tail).is_err() {
        return 1;
    }
    if grows {
        exec.refresh();
    }
    0
}
}

// Non-safepoint leaf. The System V argument order keeps RDX, RCX and R8
// in place. No allocation or traversal is permitted during publication.
lisp_entry! {
pub(super) unsafe fn capture(
    exec: *mut Execution,
    a: usize,
    b: usize,
    n: usize,
    c: usize,
) {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let slot = &mut packets.slots[packets.depth - 1];
    assert!(n < COUNT_LIMIT as usize && n.saturating_sub(3) <= packets.scratch.len());
    slot.prefix = [n, a, b, c];
    if n > 3 {
        std::mem::swap(&mut packets.scratch, &mut slot.tail);
        exec.refresh();
    }
}
}

// THE checks only the primary. Leave the entire packet rooted, including
// the tail, until its actual consumer runs. Empty packets may have stale
// prefix words, so never read the first word without checking the count.
lisp_entry! {
pub(super) unsafe fn peek_primary(exec: *const Execution) -> usize {
    let exec = unsafe { &*exec };
    let packets = unsafe { &*exec.packets.cast::<Packets>() };
    let slot = &packets.slots[packets.depth - 1];
    if slot.prefix[0] == 0 {
        exec.nil
    } else {
        slot.prefix[1]
    }
}
}

// The caller consumes the prefix immediately before any slot can be reused.
lisp_entry! {
pub(super) unsafe fn restore(exec: *mut Execution) -> *const usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    packets.depth -= 1;
    let slot = &mut packets.slots[packets.depth];
    let prefix = slot.prefix.as_ptr();
    if slot.prefix[0] > 3 {
        std::mem::swap(&mut packets.scratch, &mut slot.tail);
        exec.refresh();
    }
    prefix
}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dotted_tail_is_rooted_only_in_the_failing_packet() {
        let mut packets = Packets::default();
        packets.reserve_packet().unwrap();
        packets.push_empty();
        let bad = packets.slots[0].extend_list_with(1, |_| None, 42);
        assert!(matches!(bad, Err(ListError::Type)));
        *packets.roots().next().unwrap() = 44;
        assert_eq!(packets.take_dotted_tail(), Some(44));
        assert_eq!(packets.take_dotted_tail(), None);
        // Exactly one traversal chunk followed by a zero fixnum tail.
        let zero = packets.slots[0].extend_list_with(1, |n| Some((2, n - 2)), 64);
        assert!(matches!(zero, Err(ListError::Type)));
        assert_eq!(packets.take_dotted_tail(), Some(0));
        let bad = packets.slots[0].extend_list_with(1, |_| None, 42);
        assert!(matches!(bad, Err(ListError::Type)));
        packets.unwind_to(0, false);
        packets.push_empty();
        assert_eq!(packets.take_dotted_tail(), None);
    }

    #[test]
    fn reject_list_count_overflow_before_extending() {
        let mut heap = super::super::ConsSpace::new(1);
        let cell = heap.cons(2, heap.nil()).unwrap();
        let mut packet = Packet::default();
        packet.prefix[0] = COUNT_LIMIT as usize - 1;
        assert!(matches!(
            packet.extend_list(&heap, cell),
            Err(ListError::Storage)
        ));
        assert!(packet.tail.is_empty());
        assert_eq!(packet.prefix[0], COUNT_LIMIT as usize - 1);
    }

    #[test]
    fn preserve_outer_packet_and_reject_overflow_before_copying() {
        let mut packets = Packets::default();
        for n in [1, COUNT_LIMIT as usize - 1, 1] {
            packets.prepare(0).unwrap();
            packets.slots[packets.depth - 1].prefix = [n, 42, 0, 0];
        }
        assert!(matches!(
            packets.combine(2, false, false, 7),
            Err(CombineError::Storage)
        ));
        assert_eq!(packets.depth(), 3);
        packets.slots[1].prefix = [0; 4];
        assert!(packets.combine(2, false, false, 7).is_ok());
        assert_eq!(packets.depth(), 2);
        assert_eq!(packets.roots().map(|v| *v).collect::<Vec<_>>(), [42, 42]);
        assert!(packets.combine(1, true, false, 7).is_ok());
        assert_eq!(packets.arguments, [1, 42, 7, 7, 7, 7, 7]);
        assert_eq!(packets.roots().map(|v| *v).collect::<Vec<_>>(), [42]);
    }

    #[test]
    fn tail_combine_reserves_no_result_packet() {
        let mut packets = Packets::default();
        packets.prepare(0).unwrap();
        packets.slots[0].prefix = [2, 40, 41, 0];
        assert!(packets.combine(1, true, true, 7).is_ok());
        assert_eq!(packets.arguments, [2, 40, 41, 7, 7, 7, 7]);
        assert_eq!(packets.depth(), 0);
        assert_eq!(packets.roots().count(), 0);
    }
}
