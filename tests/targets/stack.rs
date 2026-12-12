// Host ABI bridge between two assembly frames on the current thread stack.
#![no_std]

extern "C" {
    fn callback_sp() -> usize;
}

#[no_mangle]
pub extern "C" fn rust_bridge(caller_sp: usize) -> usize {
    let local = core::hint::black_box(1usize);
    let middle = core::ptr::addr_of!(local) as usize;
    // The probe callback only returns its current stack address.
    let inner = unsafe { callback_sp() };
    core::hint::black_box(&local);
    usize::from(inner < middle && middle < caller_sp && caller_sp - inner < 4096)
}
