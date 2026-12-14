// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Host ABI bridge between two assembly frames on the current thread stack.
#![no_std]

#[repr(C)]
struct Execution {
    scratch: *mut usize,
    capacity: usize,
    pending: usize,
    prefix_tail: [usize; 9],
}

extern "C" {
    static caller_slot: usize;
    static packed_slot: usize;
    fn callback_sp() -> usize;
    #[cfg_attr(any(target_arch = "aarch64", target_arch = "s390x"), link_name = "probe_enter")]
    fn egcl_enter(
        exec: *mut Execution,
        callable: usize,
        argc: usize,
        argv: *const usize,
        prefix: *mut usize,
    ) -> usize;
}

#[no_mangle]
pub extern "C" fn rust_bridge(caller_sp: usize) -> usize {
    let local = core::hint::black_box(1usize);
    let middle = core::ptr::addr_of!(local) as usize;
    // The probe callback only returns its current stack address.
    let inner = unsafe { callback_sp() };
    core::hint::black_box(&local);
    if !(inner < middle && middle < caller_sp && caller_sp - inner < 4096) {
        return 1;
    }
    let mut tail = [usize::MAX; 2];
    let mut exec = Execution {
        scratch: tail.as_mut_ptr(),
        capacity: tail.len(),
        pending: 0,
        prefix_tail: [0; 9],
    };
    let args = [2, 4, 6, 8, 10, 12, 14];
    let mut prefix = [0; 4];
    // The linked fixture consumes at most seven words on a fresh process
    // stack, returns five, never collects and never retains these pointers.
    let enter = |count, exec: &mut Execution, prefix: &mut [usize; 4]| unsafe {
        egcl_enter(exec, caller_slot, count, args.as_ptr(), prefix.as_mut_ptr())
    };
    if enter(7, &mut exec, &mut prefix) != 0 || exec.pending != 0 {
        return 2;
    }
    if prefix != [5, 20, 12, 2] || tail != [12, 10] {
        return 3;
    }
    // Failure must preserve the host destination regardless of register junk.
    if enter(0, &mut exec, &mut prefix) != 1 || exec.pending != 1 {
        return 4;
    }
    if prefix != [5, 20, 12, 2] {
        return 5;
    }
    // The adapter receives only seven physical words for 257 actuals.
    // Check the last element and the distance to the saved host FP.
    let packed = [2, 4, 6, 8, 10, 12, unsafe { packed_slot }];
    let width = if cfg!(target_arch = "x86_64") { 96 } else { 32 };
    exec.pending = 0;
    let status = unsafe {
        egcl_enter(&mut exec, caller_slot, 257, packed.as_ptr(), prefix.as_mut_ptr())
    };
    usize::from(status != 0 || prefix[0] != 2 || prefix[1] != 514 || prefix[2] != width)
}
