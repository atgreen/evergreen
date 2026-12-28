// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Packed numeric vectors. Word two is the element code shared with
//! lisp/vectors.lisp. The payload starts at word three in native byte order.
use super::*;
use crate::heap::objects::Objects;

const I8: usize = 1;
const U32: usize = 2;
const I32: usize = 3;
const U64: usize = 4;
const I64: usize = 5;
const F32: usize = 6;
const FIX: usize = 7;
const U62: usize = 8;
const U7: usize = 9;
const U15: usize = 10;
const U31: usize = 11;
const U63: usize = 12;

// All arguments are rooted Lisp words. The templates unwrap displacement
// and check the physical subscript before entering access.
unsafe fn storage(v: usize) -> Option<*mut usize> {
    if v & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let p = std::ptr::with_exposed_provenance_mut::<usize>(v - HEAP_TAG as usize);
    (unsafe { p.read() } as u32 == PACKED_VECTOR_LAYOUT).then_some(p)
}

pub(super) unsafe fn kind(v: usize) -> Option<usize> {
    Some(unsafe { storage(v)?.add(2).read() } << 1)
}

/// The caller must keep V rooted until the foreign user returns.
/// A wider storage lane than the declared range is not sufficient:
/// foreign stores must also produce valid Lisp elements.
pub(super) unsafe fn foreign_data(objects: &Objects, v: usize, code: usize) -> Option<usize> {
    let layout = objects.stable_packed_layout(v)?;
    let offset = match (layout, code) {
        (OCTET_VECTOR_LAYOUT, 1) | (U16_VECTOR_LAYOUT, 2) | (I16_VECTOR_LAYOUT, 18)
        | (DOUBLE_VECTOR_LAYOUT, 40) => 16,
        (PACKED_VECTOR_LAYOUT, _) => {
            let kind = unsafe { kind(v) }? >> 1;
            match (kind, code) {
                (I8, 17) | (U32, 4) | (I32, 20) | (U64, 8) | (I64, 24) | (F32, 36) => 24,
                _ => return None,
            }
        }
        _ => return None,
    };
    Some(v - HEAP_TAG as usize + offset)
}

/// The first element, scalar code and length of any simple numeric vector.
/// The address holds only until the next allocation.
#[cfg(target_family = "wasm")]
pub(super) unsafe fn elements(v: usize) -> Option<(usize, usize, usize)> {
    if v & TAG_MASK as usize != HEAP_TAG as usize {
        return None;
    }
    let base = v - HEAP_TAG as usize;
    let p = std::ptr::with_exposed_provenance::<usize>(base);
    let (code, offset) = match unsafe { p.read() } as u32 {
        OCTET_VECTOR_LAYOUT => (1, 16),
        U16_VECTOR_LAYOUT => (2, 16),
        I16_VECTOR_LAYOUT => (18, 16),
        DOUBLE_VECTOR_LAYOUT => (40, 16),
        PACKED_VECTOR_LAYOUT => {
            let code = match unsafe { p.add(2).read() } {
                I8 => 17,
                U32 => 4,
                I32 => 20,
                U64 => 8,
                I64 => 24,
                F32 => 36,
                _ => return None,
            };
            (code, 24)
        }
        _ => return None,
    };
    Some((base + offset, code, unsafe { p.add(1).read() } >> 1))
}

unsafe fn encode(kind: usize, v: usize) -> Option<usize> {
    if kind == F32 {
        return (v as u32 == SINGLE_TAG).then_some(v >> 32);
    }
    let n = if v & 1 == 0 {
        (v as isize >> 1) as i128
    } else {
        unsafe { crate::data::integer(v) }?.to_i128()?
    };
    Some(match kind {
        I8 => i8::try_from(n).ok()? as u8 as usize,
        I32 => i32::try_from(n).ok()? as u32 as usize,
        U32 => u32::try_from(n).ok()? as usize,
        I64 => i64::try_from(n).ok()? as usize,
        U64 => u64::try_from(n).ok()? as usize,
        U7 if (0..1 << 7).contains(&n) => n as usize,
        U15 if (0..1 << 15).contains(&n) => n as usize,
        U31 if (0..1 << 31).contains(&n) => n as usize,
        U63 if (0..1 << 63).contains(&n) => n as usize,
        U62 if v & 1 == 0 && n >= 0 => n as usize,
        FIX if v & 1 == 0 => n as usize,
        _ => return None,
    })
}

pub(super) unsafe fn make(
    objects: &mut Objects,
    size: usize,
    code: usize,
    v: usize,
) -> Option<usize> {
    if (size | code) & 1 != 0 || size >> 1 > 0xffff_fffd {
        return None;
    }
    let len = size >> 1;
    let kind = code >> 1;
    let bits = unsafe { encode(kind, v) }?;
    let (width, fill) = match kind {
        U15 => (16, bits * 0x0001_0001_0001_0001),
        I8 | U7 => (8, usize::from_ne_bytes([bits as u8; 8])),
        U31 | U32 | I32 | F32 => (32, bits | (bits << 32)),
        _ => (64, bits),
    };
    let word = objects.packed_vector(PACKED_VECTOR_LAYOUT, len, len * width + 64, fill)?;
    unsafe { storage(word)?.add(2).write(kind) };
    Some(word)
}

lisp_entry! {
pub(super) unsafe fn access(exec: *mut Execution, v: usize, index: usize, value: usize) -> usize {
    let exec = unsafe { &mut *exec };
    let p = unsafe { storage(v) }.expect("checked vector layout");
    let kind = unsafe { p.add(2).read() };
    let base = unsafe { p.add(3) };
    let i = index >> 1;
    debug_assert!(index & 1 == 0 && index < unsafe { p.add(1).read() });
    if value != RESERVED_TAG as usize {
        let Some(bits) = (unsafe { encode(kind, value) }) else { return 0 };
        unsafe {
            match kind {
                U15 => base.cast::<u16>().add(i).write(bits as u16),
                I8 | U7 => base.cast::<u8>().add(i).write(bits as u8),
                U31 | U32 | I32 | F32 => base.cast::<u32>().add(i).write(bits as u32),
                _ => base.add(i).write(bits),
            }
        }
        return 2; // success, even if storing zero
    }
    let n = unsafe {
        match kind {
            I8 => base.cast::<i8>().add(i).read() as i128,
            U7 => base.cast::<u8>().add(i).read() as i128,
            U15 => base.cast::<u16>().add(i).read() as i128,
            U31 | U32 => base.cast::<u32>().add(i).read() as i128,
            I32 => base.cast::<i32>().add(i).read() as i128,
            U64 | U62 | U63 => base.add(i).read() as i128,
            I64 | FIX => base.add(i).read() as i64 as i128,
            F32 => return ((base.cast::<u32>().add(i).read() as usize) << 32) | SINGLE_TAG as usize,
            _ => unreachable!(),
        }
    };
    if let Some(word) = crate::data::fixnum(n) {
        return word;
    }
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    let result = integer_value(objects, &Int::from_i128(n));
    allocation_result(exec, result, objects.due())
}
}
