// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Stackful fibers on Linux/glibc targets without the x86-64 switch.
//! Keep both contexts at stable addresses. No stack migrates between carriers.
use super::super::{NONE, PRIVATE_ANONYMOUS, RW, mmap, mprotect, munmap, protection_granule};
use super::Worker;
use std::cell::{Cell, UnsafeCell};
use std::ptr::null_mut;

struct Link {
    carrier: libc::ucontext_t,
    fiber: libc::ucontext_t,
    start: Option<Worker>,
}

thread_local! {
    // makecontext takes only integer arguments. Pass the initial pointer
    // through the carrier instead of narrowing it to a C int.
    static START: Cell<*mut Link> = const { Cell::new(null_mut()) };
}

pub(super) struct Stack {
    base: *mut u8,
    bytes: usize,
    link: Box<UnsafeCell<Link>>,
    /// Stack exhaustion state, swapped in while this stack runs.
    #[cfg(all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
    guard: UnsafeCell<super::super::stack_guard::StackState>,
}

// SAFETY: The queue is protected by the team mutex and the scheduler
// removes a stack only on its owning carrier, before resuming it.
unsafe impl Send for Stack {}

impl Drop for Stack {
    fn drop(&mut self) {
        unsafe { munmap(self.base, self.bytes) };
    }
}

impl Stack {
    pub(super) fn new(worker: Worker, requested: usize) -> Option<Self> {
        if !(512 * 1024..=1 << 30).contains(&requested) {
            return None;
        }
        let guard = protection_granule();
        let size = requested.next_multiple_of(guard);
        let bytes = guard + size;
        let base = unsafe { mmap(null_mut(), bytes, NONE, PRIVATE_ANONYMOUS, -1, 0) };
        if base.addr() == usize::MAX {
            return None;
        }
        let stack = Self {
            base,
            bytes,
            link: Box::new(UnsafeCell::new(Link {
                // Both are C records. getcontext and swapcontext fill
                // them before they are used to restore a thread.
                carrier: unsafe { std::mem::zeroed() },
                fiber: unsafe { std::mem::zeroed() },
                start: Some(worker),
            })),
            #[cfg(all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
            guard: UnsafeCell::new(super::super::stack_guard::fiber_state(
                base.addr() + guard,
                base.addr() + bytes,
            )),
        };
        // SAFETY: This stack is still private and its low page stays
        // inaccessible. The worker switches back explicitly on exit.
        unsafe {
            let sp = base.add(guard);
            let context = &raw mut (*stack.link.get()).fiber;
            if mprotect(sp, size, RW) != 0 || libc::getcontext(context) != 0 {
                return None;
            }
            (*context).uc_link = null_mut();
            (*context).uc_stack.ss_sp = sp.cast();
            (*context).uc_stack.ss_size = size;
            (*context).uc_stack.ss_flags = 0;
            libc::makecontext(context, start, 0);
        }
        Some(stack)
    }

    pub(super) unsafe fn resume(&self) {
        let p = self.link.get();
        unsafe {
            if (*p).start.is_some() {
                START.set(p);
            }
            // SAFETY: only the carrier running this stack touches its guard.
            #[cfg(all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
            super::super::stack_guard::switch(&mut *self.guard.get());
            switch(&raw mut (*p).carrier, &raw const (*p).fiber);
            #[cfg(all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
            super::super::stack_guard::switch(&mut *self.guard.get());
        }
    }
}

extern "C" fn start() {
    let p = START.replace(null_mut());
    unsafe {
        let mut worker = (*p).start.take().unwrap();
        worker.0.fiber = p.cast();
        worker.run();
        suspend(p.cast());
    }
    std::process::abort()
}

pub(super) unsafe fn suspend(link: *mut ()) {
    let p = link.cast::<Link>();
    unsafe { switch(&raw mut (*p).fiber, &raw const (*p).carrier) }
}

unsafe fn switch(from: *mut libc::ucontext_t, to: *const libc::ucontext_t) {
    // The scheduler has already published the other execution as active.
    // Continuing on the wrong stack would invalidate the GC's root map.
    if unsafe { libc::swapcontext(from, to) } != 0 {
        std::process::abort();
    }
}
