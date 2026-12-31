// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Cooperative traversal for the fixed-home System V bootstrap adapter.
use crate::object::Metadata;

#[derive(Clone, Copy)]
pub(crate) struct CodeRange<'a> {
    pub start: usize,
    // Code bytes. Lets the walker skip a body without touching its
    // metadata, which otherwise costs cache misses per body per frame.
    pub len: usize,
    pub metadata: &'a Metadata,
}

/// A Lisp segment suspended below a nested entry: the frame and PC of the
/// poll that re-entered Lisp, and the host frame its segment ends at.
/// Boundaries live on the native stack, linked innermost first.
#[repr(C)]
pub(crate) struct Boundary {
    pub prev: *const Boundary,
    pub fp: usize,
    pub pc: usize,
    pub host_fp: usize,
    // The suspended frame stopped at a call, not a poll: PC is that call's
    // return address, described by the return maps.
    pub at_call: bool,
}

pub(crate) struct Homes {
    locations: Vec<*mut usize>,
    pub callers: usize,
}

impl Homes {
    pub fn visit(self, visitor: impl FnOnce(&mut [usize])) {
        // The caller keeps the stack suspended through writeback. No
        // references to code metadata survive into the callback.
        let mut values: Vec<_> = self.locations.iter().map(|p| unsafe { p.read() }).collect();
        visitor(&mut values);
        for (p, v) in self.locations.into_iter().zip(values) {
            unsafe { p.write(v) };
        }
    }
}

/// Validate every frame before publishing any of its root locations.
///
/// # Safety
/// FP and host_fp must delimit a live, uncorrupted frame chain on the
/// current thread. All PCs must belong to trusted fixed-home bodies.
/// Keep this activation suspended until the returned homes are consumed.
/// The body containing `pc` among ranges sorted by start, by binary
/// search. Callers fall back to a full scan if this misses.
pub(crate) fn sorted_lookup<'a>(ranges: &[CodeRange<'a>], pc: usize) -> Option<CodeRange<'a>> {
    let i = ranges.partition_point(|r| r.start <= pc).checked_sub(1)?;
    let range = ranges[i];
    (pc - range.start <= range.len).then_some(range)
}

pub(crate) unsafe fn suspend<'a>(
    fp: usize,
    pc: usize,
    host_fp: usize,
    outer: *const Boundary,
    registry: impl Iterator<Item = CodeRange<'a>> + Clone,
    lookup: impl Fn(usize) -> Option<CodeRange<'a>>,
    mut frame: impl FnMut(usize),
) -> Result<Homes, ()> {
    let mut locations = Vec::new();
    let callers = unsafe {
        frames(
            &Boundary {
                fp,
                pc,
                host_fp,
                prev: outer,
                at_call: false,
            },
            registry,
            lookup,
            |_, pc| frame(pc),
            |l| locations.push(l),
        )?
    };
    Ok(Homes { locations, callers })
}

/// Visit each frame pointer, PC and root locations as [`suspend`] does, but
/// collect nothing. Returns the innermost segment's caller count. The
/// statistical profiler walks this way, with no root sink, so taking a
/// sample does not allocate.
///
/// # Safety
/// As for [`suspend`].
pub(crate) unsafe fn frames<'a>(
    boundary: &Boundary,
    registry: impl Iterator<Item = CodeRange<'a>> + Clone,
    lookup: impl Fn(usize) -> Option<CodeRange<'a>>,
    frame: impl FnMut(usize, usize),
    location: impl FnMut(*mut usize),
) -> Result<usize, ()> {
    unsafe { frames_until(boundary, registry, lookup, frame, location, |_| false) }
}

/// As [`frames`], but stop after the frame for which `stop` returns true.
/// It receives the address just above that frame's incoming arguments,
/// which is where its caller's frame begins.
///
/// # Safety
/// As for [`suspend`].
pub(crate) unsafe fn frames_until<'a>(
    boundary: &Boundary,
    registry: impl Iterator<Item = CodeRange<'a>> + Clone,
    lookup: impl Fn(usize) -> Option<CodeRange<'a>>,
    mut frame: impl FnMut(usize, usize),
    mut location: impl FnMut(*mut usize),
    mut stop: impl FnMut(usize) -> bool,
) -> Result<usize, ()> {
    let mut callers = 0;
    // Recovery counts frames of the innermost segment only.
    let mut innermost = true;
    let mut parent_size = None;
    // A backtrace requested inside a callback starts at a return PC.
    // A sampling poll or a thread interrupt starts at a poll PC.
    let Boundary {
        mut fp,
        mut pc,
        mut host_fp,
        prev: mut outer,
        mut at_call,
    } = *boundary;
    loop {
        if !fp.is_multiple_of(16) || fp >= host_fp {
            return Err(());
        }
        // Each code source is sorted by address, so try a binary search
        // first; a full scan of every body per frame dominated parks.
        let (meta, mask) = lookup(pc)
            .into_iter()
            .chain(registry.clone())
            .find_map(|range| {
                let offset = pc.checked_sub(range.start).filter(|&o| o <= range.len)?;
                let offset = u32::try_from(offset).ok()?;
                let meta = range.metadata;
                let (sites, masks) = if parent_size.is_none() && !at_call {
                    (&meta.polls, &meta.poll_masks)
                } else {
                    (&meta.returns, &meta.return_masks)
                };
                let index = sites.binary_search(&offset).ok()?;
                let mask = if masks.is_empty() {
                    None
                } else {
                    Some(*masks.get(index)?)
                };
                Some((meta, mask))
            })
            .ok_or(())?;
        if parent_size.is_some_and(|n| n != meta.frame.size as usize) {
            return Err(());
        }
        at_call = false;
        frame(fp, pc);
        // The installer verified tagged_end <= frame.size and the generated
        // prologue reserves exactly that frame before reaching a mapped PC.
        let base = std::ptr::with_exposed_provenance_mut::<usize>(fp);
        if let Some(mut bits) = mask {
            // The loader checked every selected slot against tagged_end.
            while bits != 0 {
                location(base.wrapping_sub(bits.trailing_zeros() as usize + 1));
                bits &= bits - 1;
            }
        } else {
            for i in 1..=meta.frame.tagged_end / 8 {
                location(base.wrapping_sub(i as usize));
            }
        }
        // FP+0 and FP+8 are the saved frame pointer and return address.
        let next = unsafe { base.read() };
        // Incoming operands have already been copied into tagged
        // homes. Skip the untraced caller-owned words and padding.
        let words = if meta.arity.start() == meta.arity.end() {
            meta.frame.incoming_words
        } else {
            // The verified ranged entry saves the actual count outside
            // the tagged homes before reaching any mapped continuation.
            let raw = unsafe { base.sub(meta.frame.size as usize / 8).read() };
            let count = u32::try_from(raw).map_err(|_| ())?;
            if !meta.arity.contains(&count) {
                return Err(());
            }
            if count > crate::abi::STACK_ARGUMENT_LIMIT {
                1
            } else {
                count.saturating_sub(6)
            }
        };
        let incoming = (words as usize * 8).next_multiple_of(16);
        if stop(fp + 16 + incoming) {
            break;
        }
        if next == host_fp {
            // Arm and s390x save nonvolatiles above FP. x86 reserves six
            // words and the 16-byte MXCSR save area below FP.
            let below_fp = if cfg!(target_arch = "x86_64") { 64 } else { 0 };
            if host_fp - fp != 16 + below_fp + incoming {
                return Err(());
            }
            // Below a nested entry, continue with the suspended segment.
            let Some(boundary) = (unsafe { outer.as_ref() }) else {
                break;
            };
            (fp, pc, host_fp, outer) = (boundary.fp, boundary.pc, boundary.host_fp, boundary.prev);
            at_call = boundary.at_call;
            parent_size = None;
            innermost = false;
            continue;
        }
        if innermost {
            callers += 1;
        }
        parent_size = Some(
            next.checked_sub(fp)
                .and_then(|n| n.checked_sub(16 + incoming))
                .ok_or(())?,
        );
        pc = unsafe { base.add(1).read() };
        fp = next;
    }
    Ok(callers)
}
