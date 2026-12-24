// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Keep the kernel's stack bounds and guard page in sync on every switch.
use super::Worker;
use std::cell::UnsafeCell;
use std::ptr::null_mut;
type Fiber = *mut ();
const FLOAT_SWITCH: u32 = 1;

#[link(name = "kernel32")]
unsafe extern "system" {
    fn ConvertThreadToFiberEx(data: Fiber, flags: u32) -> Fiber;
    fn ConvertFiberToThread() -> i32;
    fn CreateFiberEx(
        commit: usize,
        reserve: usize,
        flags: u32,
        start: extern "system" fn(Fiber),
        data: Fiber,
    ) -> Fiber;
    fn DeleteFiber(fiber: Fiber);
    fn SwitchToFiber(fiber: Fiber);
    fn IsThreadAFiber() -> i32;
}
struct Link {
    home: Fiber,
    start: Option<Worker>,
}
pub(super) struct Stack {
    fiber: Fiber,
    link: Box<UnsafeCell<Link>>,
}
// SAFETY: as on Linux only the original carrier resumes a suspended stack.
unsafe impl Send for Stack {}
impl Drop for Stack {
    fn drop(&mut self) {
        unsafe { DeleteFiber(self.fiber) }
    }
}
impl Stack {
    pub(super) fn new(worker: Worker, requested: usize) -> Option<Self> {
        if !(512 * 1024..=1 << 30).contains(&requested) {
            return None;
        }
        let link = Box::new(UnsafeCell::new(Link {
            home: null_mut(),
            start: Some(worker),
        }));
        let fiber = unsafe { CreateFiberEx(0, requested, FLOAT_SWITCH, start, link.get().cast()) };
        if fiber.is_null() {
            return None;
        }
        Some(Self { fiber, link })
    }
    pub(super) unsafe fn resume(&self) {
        unsafe {
            let converted = IsThreadAFiber() == 0;
            let home = if converted {
                ConvertThreadToFiberEx(null_mut(), FLOAT_SWITCH)
            } else {
                // GetCurrentFiber is an SDK intrinsic on x64 (NT_TIB.FiberData).
                let current: Fiber;
                core::arch::asm!("mov {}, gs:[0x20]",out(reg) current,options(nostack,readonly));
                current
            };
            assert!(!home.is_null());
            (*self.link.get()).home = home;
            SwitchToFiber(self.fiber);
            if converted {
                assert_ne!(ConvertFiberToThread(), 0);
            }
        }
    }
}
extern "system" fn start(data: Fiber) {
    let mut worker = unsafe { (*data.cast::<Link>()).start.take().unwrap() };
    worker.0.fiber = data;
    worker.run();
    unsafe { suspend(data) };
    std::process::abort()
}
pub(super) unsafe fn suspend(link: Fiber) {
    unsafe { SwitchToFiber((*link.cast::<Link>()).home) }
}
