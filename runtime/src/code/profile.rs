//! T1 writes approximate counts directly into non-executable site records.
//! Only the window owner takes snapshots, between managed invocations.
use super::{Callable, Window};
use crate::abi::*;
use std::mem::{offset_of, size_of};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Site {
    pub definition: u32,
    pub revision: u32,
    pub operation: u32,
    pub kind: u32,
}

// No Rust references to these records may survive entry into managed code.
// The native sampler claims keys with CMPXCHG and uses aligned 32-bit
// approximate counts. The current window has a single mutator.
#[repr(C, align(64))]
#[derive(Default, Debug, Clone, PartialEq, Eq)]
pub struct Counts {
    pub heat: u32,
    next: u32,
    pub keys: [u64; 4],
    pub hits: [u32; 4],
    pub other: u32,
    seed: u32,
}

const _: () = {
    assert!(offset_of!(Callable, version) == CALLABLE_VERSION_OFFSET as usize);
    assert!(size_of::<Counts>() == PROFILE_STRIDE as usize);
    assert!(offset_of!(Counts, keys) == PROFILE_KEYS as usize);
    assert!(offset_of!(Counts, hits) == PROFILE_COUNTS as usize);
    assert!(offset_of!(Counts, other) == PROFILE_OTHER as usize);
    assert!(offset_of!(Counts, seed) == PROFILE_SEED as usize);
};

impl Site {
    pub(super) fn initial(self) -> Counts {
        Counts {
            next: 1,
            seed: self.definition.rotate_left(5) ^ self.operation ^ self.revision.rotate_left(17),
            ..Counts::default()
        }
    }
}

impl Window {
    /// Freeze one batch in stable site order. Reopen the four buckets for
    /// new targets each epoch. Never retain a pointer into the code window.
    pub fn drain_profiles(&mut self) -> Vec<(Site, Counts)> {
        self.profiles
            .iter()
            .map(|(&site, &offset)| {
                // Exclusive window access. Every offset was allocated, initialized
                // and aligned in the RW suffix by install_body.
                let live = unsafe { &mut *self.base.as_ptr().add(offset).cast::<Counts>() };
                let mut empty = site.initial();
                empty.seed = live.seed;
                (site, std::mem::replace(live, empty))
            })
            .collect()
    }
}
