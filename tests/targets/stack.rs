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
    fn callback_sp() -> usize;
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
    usize::from(prefix != [5, 20, 12, 2])
}
