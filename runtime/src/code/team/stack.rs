// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Guarded stacks. Adapted from Evergreen's egcl-rt/src/context.rs.
//! Switch only inside a Rust ABI call after publishing the Lisp stack map.
use super::super::{NONE, PAGE, PRIVATE_ANONYMOUS, RW, mmap, mprotect, munmap};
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
    /// Stack exhaustion state, swapped in while this stack runs.
    #[cfg(target_os = "linux")]
    guard: UnsafeCell<super::super::stack_guard::StackState>,
}

// SAFETY: The team mutex protects the queue. Only the original carrier
// may take this stack out of the queue or resume it. While running, it
// is owned by that carrier's dispatch frame, never by the shared queue.
unsafe impl Send for Stack {}

/// Mappings of finished stacks, kept for reuse as Go's stackpool keeps
/// them, so a short-lived fiber does not cost mmap, mprotect and munmap.
/// Each holds its guard page and a writable body of the recorded size.
static CACHE: std::sync::Mutex<Vec<(usize, usize)>> = std::sync::Mutex::new(Vec::new());
const CACHED_STACKS: usize = 1024;
/// From this size up, stack_guard.rs moves a protected trip page through
/// the body, so a finished stack may hold one. Unmap those.
const CACHED_BYTES: usize = 2 * 1024 * 1024;

impl Drop for Stack {
    fn drop(&mut self) {
        let mut cache = CACHE.lock().unwrap();
        if self.bytes - PAGE < CACHED_BYTES && cache.len() < CACHED_STACKS {
            cache.push((self.base.addr(), self.bytes));
            return;
        }
        drop(cache);
        unsafe {
            munmap(self.base, self.bytes);
        }
    }
}

fn cached(bytes: usize) -> Option<*mut u8> {
    let mut cache = CACHE.lock().unwrap();
    let index = cache.iter().rposition(|&(_, b)| b == bytes)?;
    Some(std::ptr::with_exposed_provenance_mut(cache.swap_remove(index).0))
}

impl Stack {
    pub(super) fn new(worker: Worker, requested: usize) -> Option<Self> {
        if !(512 * 1024..=1 << 30).contains(&requested) {
            return None;
        }
        let size = requested.next_multiple_of(PAGE);
        let bytes = size + PAGE;
        let reused = if size < CACHED_BYTES { cached(bytes) } else { None };
        let base = match reused {
            Some(base) => base,
            None => unsafe { mmap(std::ptr::null_mut(), bytes, NONE, PRIVATE_ANONYMOUS, -1, 0) },
        };
        if base.addr() == usize::MAX {
            return None;
        }
        if reused.is_none() && unsafe { mprotect(base.add(PAGE), size, RW) } != 0 {
            unsafe { munmap(base, bytes) };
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
            #[cfg(target_os = "linux")]
            guard: UnsafeCell::new(super::super::stack_guard::fiber_state(
                base.addr() + PAGE,
                base.addr() + bytes,
            )),
        };
        // Leave the low page inaccessible. At first RET, RSP is 8 mod 16.
        // Six zeroed register slots: fresh anonymous pages supply them,
        // a reused stack must clear them. Inherit the
        // creating carrier's floating point control state.
        unsafe {
            let sp = base.add(bytes - 80);
            if reused.is_some() {
                std::ptr::write_bytes(sp, 0, 80);
            }
            core::arch::asm!("stmxcsr [{0}]", "fnstcw [{0}+4]",in(reg)sp,options(nostack));
            sp.add(64)
                .cast::<usize>()
                .write(start as *const () as usize);
            (*stack.link.get()).saved = sp;
        }
        Some(stack)
    }

    pub(super) unsafe fn resume(&self) {
        let p = self.link.get();
        // SAFETY: only the carrier running this stack touches its guard.
        #[cfg(target_os = "linux")]
        super::super::stack_guard::switch(unsafe { &mut *self.guard.get() });
        unsafe { swap(&raw mut (*p).home, (*p).saved, p) }
        #[cfg(target_os = "linux")]
        super::super::stack_guard::switch(unsafe { &mut *self.guard.get() });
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

// SysV callee saves plus MXCSR and x87 control. RDX supplies the Link
// argument to a fresh stack. Resumed calls need no argument.
#[unsafe(naked)]
unsafe extern "C" fn swap(_from: *mut *mut u8, _to: *mut u8, _link: *mut Link) {
    core::arch::naked_asm!(
        "push rbp",
        "push rbx",
        "push r12",
        "push r13",
        "push r14",
        "push r15",
        "sub rsp,16",
        "stmxcsr [rsp]",
        "fnstcw [rsp+4]",
        "mov [rdi],rsp",
        "mov rsp,rsi",
        "mov rdi,rdx",
        "ldmxcsr [rsp]",
        "fldcw [rsp+4]",
        "add rsp,16",
        "pop r15",
        "pop r14",
        "pop r13",
        "pop r12",
        "pop rbx",
        "pop rbp",
        "ret"
    )
}
