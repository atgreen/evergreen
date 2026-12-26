// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Guarded fiber stacks on Apple silicon, which has no usable ucontext.
//! The AArch64 counterpart of stack.rs: switch only inside a Rust ABI
//! call after publishing the Lisp stack map.
use super::super::{NONE, PRIVATE_ANONYMOUS, RW, mmap, mprotect, munmap, protection_granule};
use super::Worker;
use std::cell::UnsafeCell;

struct Link {
    home: *mut u8,
    saved: *mut u8,
    start: Option<Worker>,
}

pub(super) struct Stack {
    base: *mut u8,
    bytes: usize,
    link: Box<UnsafeCell<Link>>,
}

// SAFETY: The team mutex protects the queue. Only the original carrier
// may take this stack out of the queue or resume it.
unsafe impl Send for Stack {}

impl Drop for Stack {
    fn drop(&mut self) {
        unsafe { munmap(self.base, self.bytes) };
    }
}

/// Bytes `swap` saves: X19-X30, D8-D15, FPCR and a pad word.
const FRAME: usize = 176;

impl Stack {
    pub(super) fn new(worker: Worker, requested: usize) -> Option<Self> {
        if !(512 * 1024..=1 << 30).contains(&requested) {
            return None;
        }
        let guard = protection_granule();
        let size = requested.next_multiple_of(guard);
        let bytes = size + guard;
        let base = unsafe { mmap(std::ptr::null_mut(), bytes, NONE, PRIVATE_ANONYMOUS, -1, 0) };
        if base.addr() == usize::MAX {
            return None;
        }
        let stack = Self {
            base,
            bytes,
            link: Box::new(UnsafeCell::new(Link {
                home: std::ptr::null_mut(),
                saved: std::ptr::null_mut(),
                start: Some(worker),
            })),
        };
        if unsafe { mprotect(base.add(guard), size, RW) } != 0 {
            return None;
        }
        // Leave the low granule inaccessible. The first swap restores zeroed
        // callee saves, a null frame pointer, this carrier's FPCR, and
        // returns to `start` with the Link in X0.
        unsafe {
            let sp = base.add(bytes - FRAME);
            let fpcr: usize;
            core::arch::asm!("mrs {}, fpcr", out(reg) fpcr, options(nomem, nostack));
            sp.add(88).cast::<usize>().write(start as *const () as usize);
            sp.add(160).cast::<usize>().write(fpcr);
            (*stack.link.get()).saved = sp;
        }
        Some(stack)
    }

    pub(super) unsafe fn resume(&self) {
        let p = self.link.get();
        unsafe { swap(&raw mut (*p).home, (*p).saved, p) }
    }
}

extern "C" fn start(link: *mut Link) -> ! {
    unsafe {
        let mut worker = (*link).start.take().unwrap();
        worker.0.fiber = link.cast();
        worker.run();
        // All worker-owned Rust values must drop before this final switch.
        suspend(link.cast());
    }
    std::process::abort()
}

pub(super) unsafe fn suspend(link: *mut ()) {
    let p = link.cast::<Link>();
    unsafe { swap(&raw mut (*p).saved, (*p).home, p) }
}

// AAPCS64 callee saves and FPCR. X2 supplies the Link argument to a fresh
// stack; resumed calls need no argument.
#[unsafe(naked)]
unsafe extern "C" fn swap(_from: *mut *mut u8, _to: *mut u8, _link: *mut Link) {
    core::arch::naked_asm!(
        "sub sp, sp, #176",
        "stp x19, x20, [sp, #0]",
        "stp x21, x22, [sp, #16]",
        "stp x23, x24, [sp, #32]",
        "stp x25, x26, [sp, #48]",
        "stp x27, x28, [sp, #64]",
        "stp x29, x30, [sp, #80]",
        "stp d8, d9, [sp, #96]",
        "stp d10, d11, [sp, #112]",
        "stp d12, d13, [sp, #128]",
        "stp d14, d15, [sp, #144]",
        "mrs x9, fpcr",
        "str x9, [sp, #160]",
        "mov x9, sp",
        "str x9, [x0]",
        "mov sp, x1",
        "mov x0, x2",
        "ldr x9, [sp, #160]",
        "msr fpcr, x9",
        "ldp x19, x20, [sp, #0]",
        "ldp x21, x22, [sp, #16]",
        "ldp x23, x24, [sp, #32]",
        "ldp x25, x26, [sp, #48]",
        "ldp x27, x28, [sp, #64]",
        "ldp x29, x30, [sp, #80]",
        "ldp d8, d9, [sp, #96]",
        "ldp d10, d11, [sp, #112]",
        "ldp d12, d13, [sp, #128]",
        "ldp d14, d15, [sp, #144]",
        "add sp, sp, #176",
        "ret"
    )
}
