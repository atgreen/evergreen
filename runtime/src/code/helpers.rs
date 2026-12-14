//! Install target-emitted T1 helpers without mutating the active body's
//! metadata or borrowing the running compiler's Window a second time.
use super::*;
use crate::walk::CodeRange;

pub(super) struct Arena {
    pub(super) code: Window,
    pub(super) recording: Option<Vec<Vec<u8>>>,
    // Keys are pinned symbol identities or stable addresses of the pair
    // for movable symbols. Only immutable native bodies may occupy them.
    pub(super) functions: std::collections::BTreeMap<usize, Box<[AtomicUsize; 2]>>,
    used: u32,
    collections: std::cell::Cell<usize>,
    moves: std::cell::Cell<usize>,
}

impl Window {
    /// Enter the trusted compiler with pressure-driven heap collection.
    ///
    /// # Safety
    /// The graph must obey the stack and rooting rules of
    /// [Window::invoke_with_gc]. No live external references may
    /// survive outside the managed roots.
    pub unsafe fn invoke_compiler(
        &mut self,
        id: usize,
        args: &[usize],
    ) -> Result<Vec<usize>, usize> {
        assert!(self.helpers.is_some());
        unsafe { self.invoke_allocating(id, args) }
    }

    /// Installed bodies, collections at helper PCs and rewritten pool slots.
    pub fn helper_stats(&self) -> Option<(usize, usize, usize)> {
        self.helpers
            .as_ref()
            .map(|a| (a.code.bodies.len(), a.collections.get(), a.moves.get()))
    }

    /// Grant a trusted cold compiler the ability to install native code.
    /// The arena and all its callables live until this window is dropped.
    pub fn enable_compiler(&mut self) -> Result<(), LoadError> {
        if self.helpers.is_none() {
            self.helpers = Some(Box::new(Arena {
                code: Window::reserve(65536)?,
                functions: Default::default(),
                used: 0,
                recording: None,
                collections: Default::default(),
                moves: Default::default(),
            }));
        }
        Ok(())
    }
}

impl Arena {
    pub(super) fn update_roots(&self, pc: usize, values: &[usize]) {
        if pc.wrapping_sub(self.code.base.as_ptr().addr()) < self.code.next {
            self.collections.set(self.collections.get() + 1);
        }
        for (slot, value) in self.roots().zip(values) {
            if slot.load(Ordering::Relaxed) != *value {
                slot.store(*value, Ordering::Relaxed);
                self.moves.set(self.moves.get() + 1);
            }
        }
    }

    pub(super) fn roots(&self) -> impl Iterator<Item = &AtomicUsize> {
        (0..self.used).map(|i| self.code.slot(i).unwrap())
    }

    pub(super) fn ranges(&self) -> impl Iterator<Item = CodeRange<'_>> + Clone {
        self.code.bodies.iter().map(|body| CodeRange {
            start: self.code.base.as_ptr().addr() + body.start,
            metadata: &body.metadata,
        })
    }

    fn install(
        &mut self,
        heap: &ConsSpace,
        code: usize,
        pools: usize,
        bounds: &[usize],
    ) -> Result<usize, LoadError> {
        use std::borrow::Cow;
        let bytes = match bounds {
            [start, end] if (start | end) & 1 == 0 => Cow::Borrowed(
                heap.objects
                    .octet_slice(code)
                    .and_then(|v| v.get(start >> 1..end >> 1))
                    .ok_or(LoadError::Bounds)?,
            ),
            [] => Cow::Owned(
                (0..)
                    .map_while(|i| heap.element(code, i))
                    .map(|word| {
                        if word & 1 == 0 {
                            u8::try_from(word >> 1).map_err(|_| LoadError::Format)
                        } else {
                            Err(LoadError::Format)
                        }
                    })
                    .collect::<Result<Vec<_>, _>>()?,
            ),
            _ => return Err(LoadError::Format),
        };
        // FASL preflight checks every body before the first load action.
        // NIL pools request validation without allocating slots or code.
        if pools == heap.nil() {
            return Ok(if crate::object::verify(&bytes).is_ok() {
                code
            } else {
                heap.nil()
            });
        }
        let result = self.link(&bytes, Some((heap, pools)))?;
        if let Some(objects) = &mut self.recording {
            objects.push(bytes.into_owned())
        }
        Ok(result)
    }

    pub(super) fn link(
        &mut self,
        bytes: &[u8],
        source: Option<(&ConsSpace, usize)>,
    ) -> Result<usize, LoadError> {
        let mut obj = crate::object::verify(bytes)?;
        // All four pool references use RIP-relative loads. Keep the actual
        // tagged objects, including uninterned symbols, in traced RW slots.
        // Never reconstruct compiler identities from printed names.
        let mut next = self.used;
        let mut indices = std::collections::BTreeMap::new();
        for (_, patch) in &mut obj.patches {
            let key = match *patch {
                Destination::Local(_) => continue,
                Destination::Slot(i) => (0, i),
                Destination::Symbol(i) => (1, i),
                Destination::String(i) => (2, i),
                Destination::Literal(i) => (3, i),
                _ => return Err(LoadError::Fixup),
            };
            let slot = if let Some(&slot) = indices.get(&key) {
                slot
            } else {
                // Restore links helpers before their pinned identities can be
                // resolved. Fill the pool from relocated roots before entry.
                let value = if let Some((heap, pools)) = source {
                    let value = heap
                        .element(pools, key.0)
                        .and_then(|v| heap.element(v, key.1 as usize))
                        .ok_or(LoadError::Bounds)?;
                    if key.0 == 0 && value & TAG_MASK as usize != CALLABLE_TAG as usize {
                        return Err(LoadError::Format);
                    }
                    value
                } else {
                    0
                };
                self.code.slot(next)?.store(value, Ordering::Relaxed);
                indices.insert(key, next);
                next += 1;
                next - 1
            };
            *patch = Destination::Slot(slot);
        }
        // Literal zero is valid. The linker must not interpret it as an
        // unresolved named call. Publish only after verification and W^X.
        let id = self.code.install_body(obj, None, &[], true, 0)?;
        self.used = next;
        self.code.callable(id)
    }
}

// Bound non-polling work. A small temporary keeps the two heap borrows
// disjoint even when copying overlapping ranges of the same leaf object.
fn copy_octets(heap: &mut ConsSpace, args: &[usize]) -> Option<usize> {
    let &[dst, to, src, from, count] = args else {
        return None;
    };
    if (to | from | count) & 1 != 0 || count >> 1 > 4096 {
        return None;
    }
    let n = count >> 1;
    let mut block = [0u8; 4096];
    let bytes = heap.objects.octet_slice(src)?.get(from >> 1..)?.get(..n)?;
    block[..n].copy_from_slice(bytes);
    let out = heap
        .objects
        .octet_slice_mut(dst)?
        .get_mut(to >> 1..)?
        .get_mut(..n)?;
    out.copy_from_slice(&block[..n]);
    Some(dst)
}

fn adler_block(heap: &ConsSpace, args: &[usize]) -> Option<usize> {
    let &[vector, start, end, state] = args else {
        return None;
    };
    if (start | end | state) & 1 != 0 || state >> 1 > u32::MAX as usize {
        return None;
    }
    let bytes = heap
        .objects
        .octet_slice(vector)
        .and_then(|v| v.get(start >> 1..end >> 1))
        .filter(|v| v.len() <= 65536)?;
    if bytes.is_empty() {
        return Some(state);
    }
    // Even with all octets set, A fits 24 bits and B fits 40.
    let mut a = (state >> 1) & 0xffff;
    let mut b = state >> 17;
    for &byte in bytes {
        a += usize::from(byte);
        b += a;
    }
    Some(((b % 65521) << 17) | ((a % 65521) << 1))
}

// Synchronous noncollecting call. The adapter owns the compiler heap and
// suspended frame chain. No native helper can run until we return to Lisp.
pub(super) unsafe extern "C" fn install(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    let result = (|| {
        let context =
            unsafe { exec.context.cast::<PollContext>().as_mut() }.ok_or(LoadError::Format)?;
        let arena = context.helpers.as_deref_mut().ok_or(LoadError::Format)?;
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        heap.advance(exec.cons_next);
        if mode == 2 {
            return Ok(copy_octets(heap, args).unwrap_or_else(|| heap.nil()));
        }
        if mode == 1 {
            return Ok(adler_block(heap, args).unwrap_or_else(|| heap.nil()));
        }
        let (0, &[code, pools, ref bounds @ ..]) = (mode, args) else {
            return Err(LoadError::Format);
        };
        arena.install(heap, code, pools, bounds)
    })();
    result.unwrap_or_else(|error| {
        exec.pending = if error == LoadError::Memory {
            exec.storage_error
        } else {
            exec.type_error
        };
        0
    })
}
