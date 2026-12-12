//! One owner per execution. Only suspended packets participate in root scans.
use super::Execution;
use crate::abi::COUNT_LIMIT;

#[derive(Default)]
struct Packet {
    prefix: [usize; 4], // count, primary, secondary, tertiary
    tail: Vec<usize>,
}

impl Packet {
    fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        let count = self.prefix[0];
        self.prefix[1..]
            .iter_mut()
            .chain(self.tail.iter_mut())
            .take(count)
    }
}

#[derive(Default)]
pub(super) struct Packets {
    pub scratch: Vec<usize>,
    slots: Vec<Packet>,
    depth: usize,
}

impl Packets {
    pub fn roots(&mut self) -> impl Iterator<Item = &mut usize> {
        self.slots[..self.depth].iter_mut().flat_map(Packet::roots)
    }

    pub fn depth(&self) -> usize {
        self.depth
    }

    pub fn unwind_to(&mut self, depth: usize, preserve: bool) {
        assert!(depth + usize::from(preserve) <= self.depth);
        if preserve {
            self.slots.swap(depth, self.depth - 1);
        }
        self.depth = depth + usize::from(preserve);
    }

    pub fn reset(&mut self) {
        self.depth = 0;
    }

    fn prepare(&mut self, tail: usize) -> Result<(), std::collections::TryReserveError> {
        if tail == 0 {
            if self.depth == self.slots.len() {
                self.slots.try_reserve(1)?;
                self.slots.push(Packet::default());
            }
            self.slots[self.depth].prefix[0] = 0;
            self.depth += 1;
        } else if tail > self.scratch.len() {
            self.scratch.try_reserve(tail - self.scratch.len())?;
            self.scratch.resize(tail, 0);
        }
        Ok(())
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
pub(super) unsafe extern "C" fn prepare(exec: *mut Execution, tail: usize) -> usize {
    let exec = unsafe { &mut *exec };
    if tail >= COUNT_LIMIT as usize - 3
        || unsafe { (*exec.packets.cast::<Packets>()).prepare(tail) }.is_err()
    {
        return 1;
    }
    exec.refresh();
    0
}

// Non-safepoint leaf. The System V argument order keeps RDX, RCX and R8
// in place. No allocation or traversal is permitted during publication.
pub(super) unsafe extern "C" fn capture(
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

// The caller consumes the prefix immediately before any slot can be reused.
pub(super) unsafe extern "C" fn restore(exec: *mut Execution) -> *const usize {
    let exec = unsafe { &mut *exec };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    packets.depth -= 1;
    let slot = &mut packets.slots[packets.depth];
    if slot.prefix[0] > 3 {
        std::mem::swap(&mut packets.scratch, &mut slot.tail);
    }
    let prefix = slot.prefix.as_ptr();
    exec.refresh();
    prefix
}
