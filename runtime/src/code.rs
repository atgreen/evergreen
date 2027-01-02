// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Native code window.

// The private x86-64 Lisp calling convention passes helper arguments
// in SysV registers on both operating systems. Let LLVM provide the
// transition to the host ABI at calls made inside these helpers.
#[cfg(windows)]
macro_rules! lisp_entry {
    (fn $($ty:tt)*) => { unsafe extern "sysv64" fn $($ty)* };
    ($(#[$attr:meta])* $vis:vis unsafe fn $($item:tt)*) => {
        $(#[$attr])* $vis unsafe extern "sysv64" fn $($item)*
    };
}
#[cfg(not(windows))]
macro_rules! lisp_entry {
    (fn $($ty:tt)*) => { unsafe extern "C" fn $($ty)* };
    ($(#[$attr:meta])* $vis:vis unsafe fn $($item:tt)*) => {
        $(#[$attr])* $vis unsafe extern "C" fn $($item)*
    };
}

#[cfg(target_family = "wasm")]
pub(crate) mod wasm;
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
#[cfg(target_family = "wasm")]
use wasm::{egcl_closure_entry, egcl_enter_asm, embedded, mmap, mprotect, munmap, perf, posix, process, sockets, terminal};
#[cfg(windows)]
mod windows;
#[cfg(windows)]
use windows::{embedded, mmap, mprotect, munmap, perf};
#[cfg(windows)]
pub use windows::process_cpu_ns;
mod clock;
mod complex;
mod control;
mod continuation;
#[cfg(unix)]
mod embedded;
mod ffi;
mod callback;
#[cfg(unix)]
mod posix;
#[cfg(unix)]
mod terminal;
#[cfg(not(target_family = "wasm"))]
mod process;
mod unicode;
mod lockstat;
mod blocking;
mod netpoll;
mod precise;
#[cfg(not(target_family = "wasm"))]
mod sockets;
mod crypto;
mod environment;
pub use environment::ImageKind;
mod events;
mod flight;
mod files;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
mod float;
#[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
mod stack_guard;
mod helpers;
#[cfg(target_os = "linux")]
mod jit;
#[cfg(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), target_arch = "s390x", target_arch = "aarch64", target_family = "wasm"))]
pub mod listing;
// The WebAssembly decoder is plain Rust, so its tests run anywhere.
#[cfg_attr(not(target_family = "wasm"), allow(dead_code))]
mod listing_wasm;
// The z/Architecture decoder is plain Rust, so its tests run anywhere.
#[cfg_attr(not(target_arch = "s390x"), allow(dead_code))]
mod listing_s390x;
pub use helpers::HelperRetry;
mod deflate;
mod inflate;
mod image;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
pub use image::compiler::PackedCompiler;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
pub use crate::heap::storage::Executable;
mod live;
pub use live::{LiveCallee, LiveRequest, LiveWorker};
mod packets;
#[cfg(unix)]
mod perf;
mod publication;
mod team;
#[cfg(unix)]
pub use team::diagnostics::start_diagnostics;
mod packed;
mod text;
mod threads;
pub use publication::Compilation;
pub mod profile;
pub mod recovery;
mod specials;
mod sampler;
use crate::{
    abi::*,
    bignum::{Int, Rat},
    data::{Numbers, PackedString, Real, complex_key, exact, integer_value, rational_value},
    heap::ConsSpace,
    object::{Destination, LoadError, Metadata, Phase, Verified},
    verify::{Target, header},
};
use packets::Packets;
use std::{
    ptr::NonNull,
    sync::atomic::{AtomicBool, AtomicUsize, Ordering},
};

#[cfg(target_arch = "aarch64")]
mod arm64;
#[cfg(target_arch = "aarch64")]
core::arch::global_asm!(
    include_str!(concat!(env!("OUT_DIR"), "/abi.inc")),
    include_str!(concat!(env!("OUT_DIR"), "/entry-aarch64.S"))
);
#[cfg(target_arch = "x86_64")]
core::arch::global_asm!(
    include_str!(concat!(env!("OUT_DIR"), "/abi.inc")),
    include_str!(concat!(env!("OUT_DIR"), "/entry-x86_64.S")),
    options(att_syntax)
);
#[cfg(target_arch = "s390x")]
core::arch::global_asm!(
    include_str!(concat!(env!("OUT_DIR"), "/abi.inc")),
    include_str!("entry-s390x.S")
);
// build.rs assembles entry-ppc64le.S, which also provides this.
#[cfg(target_arch = "powerpc64")]
unsafe extern "C" {
    fn egcl_sync_text(begin: *mut u8, end: *mut u8);
}

/// Make text written from BEGIN to END visible to instruction fetch. Run
/// it after the last write and before any entry that reaches the text is
/// published. x86-64 and s390x keep instruction fetch coherent.
///
/// # Safety
/// BEGIN to END must be mapped.
pub(crate) unsafe fn sync_text(begin: *mut u8, end: *mut u8) {
    #[cfg(target_arch = "aarch64")]
    unsafe {
        arm64::sync_text(begin, end)
    };
    #[cfg(target_arch = "powerpc64")]
    unsafe {
        egcl_sync_text(begin, end)
    };
    #[cfg(not(any(target_arch = "aarch64", target_arch = "powerpc64")))]
    let _ = (begin, end);
}

#[cfg(target_arch = "x86_64")]
unsafe extern "C" {
    fn egcl_shared_arity();
    fn egcl_shared_miss();
}

/// The shared speculation-miss logger, or 0 on targets without one.
/// The instruction set of verified code this process can run.
pub(crate) fn host_target() -> Option<Target> {
    if cfg!(target_arch = "x86_64") {
        Some(Target::X64)
    } else if cfg!(target_arch = "s390x") {
        Some(Target::LinuxS390x)
    } else if cfg!(target_arch = "aarch64") {
        Some(Target::LinuxArm64)
    } else if cfg!(target_arch = "powerpc64") {
        Some(Target::LinuxPpc64le)
    } else if cfg!(target_family = "wasm") {
        Some(Target::Wasm64)
    } else {
        None
    }
}

fn shared_miss_stub() -> usize {
    #[cfg(target_arch = "x86_64")]
    {
        egcl_shared_miss as *const () as usize
    }
    #[cfg(not(target_arch = "x86_64"))]
    {
        0
    }
}

/// The shared wrong-argument-count exit, or 0 on targets without one.
fn shared_arity_stub() -> usize {
    #[cfg(target_arch = "x86_64")]
    {
        egcl_shared_arity as *const () as usize
    }
    #[cfg(not(target_arch = "x86_64"))]
    {
        0
    }
}

#[cfg(not(target_family = "wasm"))]
const WINDOW: usize = 7 << 28;
// Linkage, literals and virtual PCs only. Machine code lives in the engine.
#[cfg(target_family = "wasm")]
const WINDOW: usize = if cfg!(test) { 1 << 28 } else { 1 << 30 };
const PAGE: usize = 4096;

/// Write the relative reference at window offset FIELD that reaches
/// TARGET into BYTES, which start at FIELD. x86-64 counts bytes from the
/// end of a little-endian 32-bit field. s390x RIL immediates count
/// halfwords from the instruction start, two bytes before the field, in
/// big-endian order. AArch64 fills the zero immediate of the word at
/// FIELD: a branch or ADR, or an ADRP whose following LDR or ADD
/// receives the low twelve bits. ppc64le fills the zero field of the
/// word at FIELD relative to the word itself for B, or for ADDIS and
/// ADDI relative to the MFLR before them, which reads the address a BCL
/// 20,31 left. The LD or ADDI after an ADDIS receives the low sixteen bits.
fn relative_field(field: usize, target: usize, bytes: &mut [u8]) -> Result<(), LoadError> {
    if cfg!(target_family = "wasm") {
        // Code reaches the window through its base, so a field holds an offset.
        return crate::object::wasm64::fill(target, bytes);
    }
    if cfg!(target_arch = "s390x") {
        let delta = target as i64 - (field as i64 - 2);
        if delta % 2 != 0 {
            return Err(LoadError::Fixup);
        }
        let halfwords = i32::try_from(delta / 2).map_err(|_| LoadError::Fixup)?;
        bytes[..4].copy_from_slice(&halfwords.to_be_bytes());
    } else if cfg!(target_arch = "powerpc64") {
        let word =
            |bytes: &[u8], at: usize| u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap());
        let insn = word(bytes, 0);
        let patched = match insn >> 26 {
            // B, or BL to a private profile stub in the same body.
            18 if insn & 0x03ff_fffe == 0 => {
                let delta = target as i64 - field as i64;
                if delta % 4 != 0 || !(-(1 << 25)..1 << 25).contains(&delta) {
                    return Err(LoadError::Fixup);
                }
                insn | (delta as u32 & 0x03ff_fffc)
            }
            14 | 15 if insn & 0xffff == 0 => {
                let delta = target as i64 - (field as i64 - 4);
                if insn >> 26 == 14 {
                    if !(-(1 << 15)..1 << 15).contains(&delta) {
                        return Err(LoadError::Fixup);
                    }
                    insn | (delta as u32 & 0xffff)
                } else {
                    // The following LD or ADDI takes a signed low half,
                    // so ADDIS rounds. LD's DS field also needs a
                    // multiple of four; ADDI, for a far branch, does not.
                    let low = (delta as i16) as i64;
                    let high = (delta - low) >> 16;
                    let next = word(bytes.get(..8).ok_or(LoadError::Fixup)?, 4);
                    let add = next >> 26 == 14;
                    if (!add && low % 4 != 0)
                        || !(-(1 << 15)..1 << 15).contains(&high)
                        || !(add || next >> 26 == 58)
                        || next & 0xffff != 0
                    {
                        return Err(LoadError::Fixup);
                    }
                    bytes[4..8].copy_from_slice(&(next | (low as u32 & 0xffff)).to_le_bytes());
                    insn | (high as u32 & 0xffff)
                }
            }
            _ => return Err(LoadError::Fixup),
        };
        bytes[..4].copy_from_slice(&patched.to_le_bytes());
    } else if cfg!(target_arch = "aarch64") {
        let word =
            |bytes: &[u8], at: usize| u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap());
        let insn = word(bytes, 0);
        let delta = target as i64 - field as i64;
        let patched = if insn & 0x9f00_0000 == 0x9000_0000 {
            // ADRP uses signed 4 KiB page deltas even on larger kernels.
            let pages = (target >> 12) as i64 - (field >> 12) as i64;
            let next = word(bytes.get(..8).ok_or(LoadError::Fixup)?, 4);
            let low = target as u32 & 0xfff;
            // ADD takes the byte offset; LDR scales it by the word.
            let add = next & 0xffc0_0000 == 0x9100_0000;
            if !(-(1 << 20)..1 << 20).contains(&pages) || !(add || low.is_multiple_of(8)) {
                return Err(LoadError::Fixup);
            }
            let low = if add { low } else { low / 8 };
            bytes[4..8].copy_from_slice(&(next | (low << 10)).to_le_bytes());
            let pages = pages as u32;
            insn | ((pages & 3) << 29) | (((pages >> 2) & 0x7ffff) << 5)
        } else if insn & 0x9f00_0000 == 0x1000_0000 {
            if !(-(1 << 20)..1 << 20).contains(&delta) {
                return Err(LoadError::Fixup);
            }
            let delta = delta as u32;
            insn | ((delta & 3) << 29) | (((delta >> 2) & 0x7ffff) << 5)
        } else {
            // BL reaches a private profile stub in the same body.
            if delta % 4 != 0 || !(crate::object::arm64_branch(insn) || insn == 0x9400_0000) {
                return Err(LoadError::Fixup);
            }
            let words = delta / 4;
            if insn & 0x7c00_0000 == 0x1400_0000 {
                if !(-(1 << 25)..1 << 25).contains(&words) {
                    return Err(LoadError::Fixup);
                }
                insn | ((words as u32) & 0x03ff_ffff)
            } else {
                if !(-(1 << 18)..1 << 18).contains(&words) {
                    return Err(LoadError::Fixup);
                }
                insn | (((words as u32) & 0x7ffff) << 5)
            }
        };
        bytes[..4].copy_from_slice(&patched.to_le_bytes());
    } else {
        let delta =
            i32::try_from(target as i64 - (field as i64 + 4)).map_err(|_| LoadError::Fixup)?;
        bytes[..4].copy_from_slice(&delta.to_le_bytes());
    }
    Ok(())
}

fn protection_granule() -> usize {
    #[cfg(any(target_arch = "aarch64", target_arch = "powerpc64"))]
    {
        unsafe extern "C" {
            fn getpagesize() -> i32;
        }
        // Linux may use 4, 16 or 64 KiB pages. ADRP always uses 4 KiB.
        // ppc64le kernels commonly use 64 KiB.
        unsafe { getpagesize() as usize }
    }
    #[cfg(any(target_arch = "x86_64", target_arch = "s390x", target_family = "wasm"))]
    {
        PAGE
    }
}
const NONE: i32 = 0;
const RO: i32 = 1;
const RW: i32 = 3;
// On macOS, text is RWX in a MAP_JIT window. Each thread's JIT write
// protection keeps it W^X: executable, and writable only inside
// jit_writes, which the hardened runtime allows with com.apple.security.cs.allow-jit.
#[cfg(not(target_os = "macos"))]
const RX: i32 = 5;
#[cfg(target_os = "macos")]
const RX: i32 = 7;
/// Flags for a code window's reservation.
#[cfg(not(target_os = "macos"))]
const CODE_WINDOW: i32 = PRIVATE_ANONYMOUS;
#[cfg(target_os = "macos")]
const CODE_WINDOW: i32 = PRIVATE_ANONYMOUS | libc::MAP_JIT;

/// Run WRITE with this thread allowed to write, but not execute, the
/// RWX text of a MAP_JIT window. Other threads keep executing it.
#[cfg(target_os = "macos")]
pub(crate) fn jit_writes<T>(write: impl FnOnce() -> T) -> T {
    unsafe extern "C" {
        fn pthread_jit_write_protect_np(enabled: i32);
    }
    struct Protect;
    impl Drop for Protect {
        fn drop(&mut self) {
            unsafe { pthread_jit_write_protect_np(1) };
        }
    }
    unsafe { pthread_jit_write_protect_np(0) };
    let _protect = Protect;
    write()
}
#[cfg(unix)]
const PRIVATE_ANONYMOUS: i32 = libc::MAP_PRIVATE | libc::MAP_ANON;
#[cfg(not(unix))]
const PRIVATE_ANONYMOUS: i32 = 0x22;

#[cfg(not(target_family = "wasm"))]
unsafe extern "C" {
    #[cfg(unix)]
    fn mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut u8;
    #[cfg(unix)]
    fn mprotect(addr: *mut u8, len: usize, prot: i32) -> i32;
    #[cfg(unix)]
    fn munmap(addr: *mut u8, len: usize) -> i32;
    fn egcl_closure_entry();
}
#[cfg(windows)]
unsafe extern "sysv64" {
    #[link_name = "egcl_enter"]
    fn egcl_enter_asm(exec: *mut Execution, callable: usize, count: usize, args: *const usize, prefix: *mut usize) -> usize;
}
#[cfg(unix)]
unsafe extern "C" {
    #[link_name = "egcl_enter"]
    fn egcl_enter_asm(
        exec: *mut Execution,
        callable: usize,
        count: usize,
        args: *const usize,
        prefix: *mut usize,
    ) -> usize;
}

/// Enter Lisp from the host. Lisp running out of stack on this thread
/// then signals STORAGE-CONDITION (see stack_guard.rs).
unsafe fn egcl_enter(
    exec: *mut Execution,
    callable: usize,
    count: usize,
    args: *const usize,
    prefix: *mut usize,
) -> usize {
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
    stack_guard::prepare(exec);
    unsafe { egcl_enter_asm(exec, callable, count, args, prefix) }
}

/// The FP traps the hardware or checked arithmetic can raise. The
/// underflow bit (16) is a Lisp-level setting and never unmasks a fault.
const HARDWARE_FP_TRAPS: u32 = 0x0d;

#[repr(C)]
struct Execution {
    scratch: *mut usize,
    capacity: usize,
    pending: usize,
    arity_error: usize,
    nil: usize,
    cons_next: usize,
    cons_end: usize,
    type_error: usize,
    storage_error: usize,
    number_error: usize,
    poll: Option<lisp_entry!(fn(*mut Execution, usize, usize) -> usize)>,
    host_fp: usize,
    arithmetic: lisp_entry!(fn(*mut Execution, usize, usize, usize) -> usize),
    deopts: usize,
    // Shared wrong-argument-count exit (egcl_shared_arity on x86-64).
    arity_stub: usize,
    // Shared speculation-miss logger (egcl_shared_miss on x86-64).
    miss_stub: usize,
    prepare: lisp_entry!(fn(*mut Execution, usize) -> usize),
    capture: lisp_entry!(fn(*mut Execution, usize, usize, usize, usize)),
    restore: lisp_entry!(fn(*mut Execution) -> *const usize),
    packets: *mut std::ffi::c_void,
    control: lisp_entry!(fn(*mut Execution, usize, u32, usize, usize) -> usize),
    chain: *mut std::ffi::c_void,
    checkpoint: Option<lisp_entry!(fn(*mut Execution, usize, usize) -> usize)>,
    format: lisp_entry!(fn(*mut Execution, usize, *const usize, usize) -> usize),
    text_state: *mut std::ffi::c_void,
    literals: *const std::ffi::c_void,
    heap: *mut std::ffi::c_void,
    combine: lisp_entry!(fn(*mut Execution, usize, usize) -> *const usize),
    pop_value: lisp_entry!(fn(*mut Execution) -> packets::Popped),
    extend_values: lisp_entry!(fn(*mut Execution, usize) -> usize),
    pack: lisp_entry!(fn(*mut Execution, usize) -> usize),
    save_rest:
        lisp_entry!(fn(*mut Execution, *const usize, *const usize, usize, usize) -> usize),
    instance: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    store_slot: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    vector: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    inline_entry: usize,
    inline_data: *mut usize,
    key: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    undefined_function: usize,
    symbol_cell: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    install_code: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    process_env: lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize),
    environment_writable: bool,
    directory_writable: bool,
    directory_removal: bool,
    directory_creation: bool,
    file_output: bool,
    file_management: bool,
    subprocesses: bool,
    poll_requested: bool,
    compiler_id: u64,
    inputs: *mut std::ffi::c_void,
    native_libraries: bool,
    network: bool,
    team: *const (),
    scope: *const (),
    thread_id: usize,
    fiber: *mut (),
    yield_now: bool,
    slice_end: u64,
    slot_cards: *mut u8,
    satb: *mut usize,
    // Signals a type error compiled code found: (exec, fp, pc, kind, datum)
    // at a poll-shaped site. Before every target-dependent field, so its
    // offset is the same on all targets.
    runtime_error: lisp_entry!(fn(*mut Execution, usize, usize, usize, usize) -> usize),
    peek_primary: lisp_entry!(fn(*const Execution) -> usize),
    controls: [control::Action; control::NUM_ACTIONS],
    // Lower bound for inline nursery stores since the last grant.
    cons_start: usize,
    exclude_char: lisp_entry!(fn(*mut Execution, usize, usize) -> usize),
    string_copy: lisp_entry!(fn(*mut Execution, usize, usize, usize, u32) -> usize),
    packed: lisp_entry!(fn(*mut Execution, usize, usize, usize) -> usize),
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    fp_region: lisp_entry!(fn(*const Execution) -> *const ()),
    // Enabled FP traps: invalid 1, division by zero 4, overflow 8 and
    // underflow 16. Only HARDWARE_FP_TRAPS reach MXCSR or checked
    // arithmetic; underflow is consulted by Lisp (EXP and EXPT).
    fp_traps: u32,
    fp_fault: u32,
    requested_gc: bool,
    full_gc: bool,
    // Helpers are locked and hot counters frozen while threads run.
    parallel: bool,
    // While threads run, objects this thread allocates without the heap
    // lock, adopted into the young index at the next collection.
    local_objects: *mut std::ffi::c_void,
    // Lisp segments suspended below nested entries on this stack, innermost
    // first. Null unless a poll has re-entered Lisp.
    boundary: *const crate::walk::Boundary,
    numbers: *mut std::ffi::c_void,
    context: *mut std::ffi::c_void,
    // Another thread queued an interrupt for this one. Set by that thread
    // with the poll armed; cleared here before the queue is drained.
    interrupted: AtomicBool,
    stack_request: StackRequest,
    // errno as the last EGCL-FFI call on this thread left it, captured
    // as the call returned (EGCL-FFI:FOREIGN-LAST-ERROR).
    foreign_errno: i32,
    // The frame of the Lisp body whose PROCESS-ENV helper call is in
    // progress, as egcl_access_shim saw it on entry. A foreign call reads
    // it to nest callbacks at that body's caller (callback.rs).
    helper_fp: usize,
    // WebAssembly has no registers to pass these in (wasm.rs).
    #[cfg(target_family = "wasm")]
    lisp_sp: usize,
    #[cfg(target_family = "wasm")]
    lisp_limit: usize,
    #[cfg(target_family = "wasm")]
    lisp_status: usize,
    #[cfg(target_family = "wasm")]
    lisp_count: usize,
    #[cfg(target_family = "wasm")]
    lisp_values: [usize; 2],
    #[cfg(target_family = "wasm")]
    lisp_suspend: wasm::Entry,
    // Compiled loops call this now and then (wasm.rs).
    #[cfg(target_family = "wasm")]
    lisp_tick: unsafe extern "C" fn(*mut Execution, usize) -> usize,
    // Calls and loop trips in T1 until the next sample (wasm.rs).
    #[cfg(target_family = "wasm")]
    lisp_heat: usize,
    // The callable, count and arguments of a suspended call.
    #[cfg(target_family = "wasm")]
    lisp_call: [usize; 8],
    #[cfg(target_family = "wasm")]
    lisp_suspended: usize,
    // The SP at which the engine's own stack would run out.
    #[cfg(target_family = "wasm")]
    lisp_floor: usize,
    // [next, end) of eden blocks formatted as doubles, which x86-64 code
    // fills in without a call. It points into this thread's heap, or at
    // NO_DOUBLE_CHUNK while threads run. Last, so the WebAssembly
    // fields above keep their offsets.
    // x86-64 code reads it at one offset on every system, and only
    // Linux has fp_region above.
    #[cfg(all(target_arch = "x86_64", not(target_os = "linux")))]
    double_chunk_pad: usize,
    double_chunk: *mut [usize; 2],
}

// Samples and dumps both need this execution's next mapped poll. Share
// the profiler's existing test so idle polls never read a global dump
// flag. Bit zero requests a dump, the remaining bits hold a sample tick.
#[repr(transparent)]
#[derive(Default)]
struct StackRequest(AtomicUsize);

impl StackRequest {
    fn dump(&self) {
        self.0.fetch_or(1, Ordering::Release);
    }

    fn sample(&self, tick: usize) -> bool {
        self.0.fetch_update(Ordering::AcqRel, Ordering::Acquire, |old| {
            (old <= 1).then_some(old | (tick << 1))
        }).is_ok()
    }

    fn pending(&self) -> bool {
        self.0.load(Ordering::Acquire) != 0
    }

    fn take(&self) -> (bool, usize) {
        let word = self.0.swap(0, Ordering::AcqRel);
        (word & 1 != 0, word >> 1)
    }
}

#[test]
fn dump_and_sample_share_one_poll() {
    let request = StackRequest::default();
    assert!(!request.pending());
    request.dump();
    assert!(request.sample(42));
    assert!(!request.sample(43));
    assert_eq!(request.take(), (true, 42));
    assert!(request.sample(7));
    request.dump();
    request.dump();
    assert_eq!(request.take(), (true, 7));
    assert!(!request.pending());
}


type EnvironmentGuard = dyn Fn() -> bool + Send + Sync;

// An empty run. Compiled code only reads it: with no room it calls the
// arithmetic helper.
static NO_DOUBLE_CHUNK: [[usize; 2]; 1] = [[0; 2]];
#[cfg(all(target_arch = "x86_64", not(target_family = "wasm")))]
const _: () = assert!(std::mem::offset_of!(Execution, double_chunk) == EXEC_DOUBLE_CHUNK as usize);

// entry-ppc64le.S stores the helper's caller FP here (EXEC_HELPER_FP).
#[cfg(target_arch = "powerpc64")]
const _: () = assert!(std::mem::offset_of!(Execution, helper_fp) == 736);
const _: () = {
    use std::mem::offset_of;
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    assert!(offset_of!(Execution, fp_region) == EXEC_FP_REGION as usize);
    // template.lisp (+EXEC-FP-TRAPS+, +EXEC-FP-FAULT+), read by the
    // s390x, ppc64le and wasm64 templates.
    #[cfg(any(target_arch = "s390x", target_arch = "powerpc64"))]
    assert!(offset_of!(Execution, fp_traps) == 664 && offset_of!(Execution, fp_fault) == 668);
    // template-wasm64.lisp, +WASM-EXEC-...+.
    #[cfg(target_family = "wasm")]
    assert!(
        offset_of!(Execution, fp_traps) == 664
            && offset_of!(Execution, fp_fault) == 668
            && offset_of!(Execution, lisp_sp) == 744
            && offset_of!(Execution, lisp_limit) == 752
            && offset_of!(Execution, lisp_status) == 760
            && offset_of!(Execution, lisp_count) == 768
            && offset_of!(Execution, lisp_values) == 776
            && offset_of!(Execution, lisp_suspend) == 792
            && offset_of!(Execution, lisp_tick) == 800
            && offset_of!(Execution, lisp_heat) == 808
    );
    assert!(offset_of!(Execution, exclude_char) == EXEC_EXCLUDE_CHAR as usize);
    assert!(offset_of!(Execution, packed) == EXEC_PACKED as usize);
    assert!(offset_of!(Execution, string_copy) == EXEC_STRING_COPY as usize);
    assert!(offset_of!(Execution, controls) == EXEC_CONTROLS as usize);
    assert!(offset_of!(Execution, peek_primary) == EXEC_PEEK_PRIMARY as usize);
    assert!(offset_of!(Execution, satb) == EXEC_SATB as usize);
    assert!(offset_of!(Execution, runtime_error) == EXEC_RUNTIME_ERROR as usize);
    assert!(offset_of!(Execution, slot_cards) == EXEC_SLOT_CARDS as usize);
    assert!(offset_of!(Execution, process_env) == EXEC_PROCESS_ENV as usize);
    assert!(offset_of!(Execution, install_code) == EXEC_INSTALL_CODE as usize);
    assert!(offset_of!(Execution, symbol_cell) == EXEC_SYMBOL_CELL as usize);
    assert!(offset_of!(Execution, undefined_function) == EXEC_UNDEFINED_FUNCTION as usize);
    assert!(offset_of!(Symbol, linkage) == SYMBOL_LINK_OFFSET as usize);
    assert!(offset_of!(Execution, inline_entry) == EXEC_INLINE_ENTRY as usize);
    assert!(offset_of!(Execution, inline_data) == EXEC_INLINE_DATA as usize);
    assert!(offset_of!(Execution, key) == EXEC_KEY as usize);
    assert!(offset_of!(Execution, vector) == EXEC_VECTOR as usize);
    assert!(offset_of!(Execution, instance) == EXEC_INSTANCE as usize);
    assert!(offset_of!(Execution, store_slot) == EXEC_STORE_SLOT as usize);
    assert!(offset_of!(Execution, pack) == EXEC_PACK as usize);
    assert!(offset_of!(Execution, save_rest) == EXEC_SAVE_REST as usize);
    assert!(offset_of!(Execution, extend_values) == EXEC_EXTEND_VALUES as usize);
    assert!(offset_of!(Execution, pop_value) == EXEC_POP_VALUE as usize);
    assert!(offset_of!(Execution, combine) == EXEC_COMBINE as usize);
    assert!(offset_of!(Execution, format) == EXEC_FORMAT as usize);
    assert!(offset_of!(Execution, checkpoint) == EXEC_CHECKPOINT as usize);
    assert!(offset_of!(Execution, chain) == EXEC_CHAIN as usize);
    assert!(offset_of!(Execution, control) == EXEC_CONTROL as usize);
    assert!(offset_of!(Execution, prepare) == EXEC_PREPARE as usize);
    assert!(offset_of!(Execution, capture) == EXEC_CAPTURE as usize);
    assert!(offset_of!(Execution, restore) == EXEC_RESTORE as usize);
    assert!(offset_of!(Execution, arithmetic) == EXEC_ARITHMETIC as usize);
    assert!(offset_of!(Execution, deopts) == EXEC_DEOPTS as usize);
    assert!(offset_of!(Execution, arity_stub) == EXEC_ARITY_STUB as usize);
    assert!(offset_of!(Execution, miss_stub) == EXEC_MISS_STUB as usize);
    assert!(offset_of!(Execution, poll) == EXEC_POLL as usize);
    assert!(offset_of!(Execution, poll_requested) == EXEC_POLL_REQUESTED as usize);
    assert!(offset_of!(Execution, host_fp) == EXEC_HOST_FP as usize);
    assert!(offset_of!(Execution, scratch) == EXEC_SCRATCH as usize);
    assert!(offset_of!(Execution, capacity) == EXEC_CAPACITY as usize);
    assert!(offset_of!(Execution, pending) == EXEC_PENDING as usize);
    assert!(offset_of!(Execution, arity_error) == EXEC_ARITY_ERROR as usize);
    assert!(offset_of!(Execution, nil) == EXEC_NIL as usize);
    assert!(offset_of!(Execution, cons_start) == EXEC_CONS_START as usize);
    assert!(offset_of!(Execution, cons_next) == EXEC_CONS_NEXT as usize);
    assert!(offset_of!(Execution, cons_end) == EXEC_CONS_END as usize);
    assert!(offset_of!(Execution, type_error) == EXEC_TYPE_ERROR as usize);
    assert!(offset_of!(Execution, storage_error) == EXEC_STORAGE_ERROR as usize);
    assert!(offset_of!(Execution, number_error) == EXEC_NUMBER_ERROR as usize);
};

/// Allocate an ordinary instance in this thread's buffer, without the
/// heap lock. None sends the caller to the locked path, which refills the
/// buffer and validates new layouts.
unsafe fn local_instance(
    exec: *mut Execution,
    local: &mut crate::heap::objects::LocalObjects,
    layout: u32,
    ptr: *const usize,
    len: usize,
) -> Option<usize> {
    if layout < FIRST_INSTANCE_LAYOUT && layout != ADJUSTABLE_VECTOR_LAYOUT {
        return None;
    }
    let (len, raw) = if layout >= FIRST_INSTANCE_LAYOUT && len & MIXED_SIZE as usize != 0 {
        (len & MIXED_WORD_MASK as usize, (len as u32 ^ MIXED_SIZE) >> RAW_COUNT_SHIFT)
    } else {
        (len, 0)
    };
    let slots = unsafe { std::slice::from_raw_parts(ptr, len) };
    let value = local.instance(layout, slots, raw)?;
    let due = local.due();
    Some(allocation_result(unsafe { &mut *exec }, Some(value), due))
}

/// FLOOR, CEILING, TRUNCATE or ROUND of two fixnums, as
/// `integer_operation` computes them, with the #(quotient remainder)
/// pair in this thread's buffer. No heap lock: the arithmetic is pure.
/// None sends anything else, or a full buffer, to the locked path.
unsafe fn local_divide(
    exec: *mut Execution,
    local: &mut crate::heap::objects::LocalObjects,
    args: &[usize],
) -> Option<usize> {
    use crate::bignum::Round;
    let &[op, x, y] = args else { return None };
    let small = |v: usize| crate::data::fixnum_value(v).map(i128::from);
    // Quotient-only truncation needs neither a result pair nor the
    // heap lock unless the quotient overflows the fixnum range.
    if op == 13 << 1 {
        return crate::data::fixnum(small(x)?.checked_div(small(y)?)?);
    }
    let mode = match op >> 1 {
        0 => Round::Floor,
        1 => Round::Ceiling,
        2 => Round::Truncate,
        3 => Round::Nearest,
        _ => return None,
    };
    let (a, b) = (small(x)?, small(y)?);
    if op & 1 != 0 || b == 0 {
        return None;
    }
    let (q, r) = crate::bignum::divide_small(a, b, mode);
    // MOST-NEGATIVE-FIXNUM / -1 needs a bignum: take the locked path.
    let pair = [crate::data::fixnum(q)?, crate::data::fixnum(r)?];
    let value = local.vector(pair.into_iter())?;
    let due = local.due();
    Some(allocation_result(unsafe { &mut *exec }, Some(value), due))
}

/// Simple vectors and filled strings in this thread's buffer, without
/// the heap lock. Other vector kinds take the locked path.
unsafe fn local_vector(
    exec: *mut Execution,
    local: &mut crate::heap::objects::LocalObjects,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> Option<usize> {
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    let value = match (mode, args) {
        (0, values) => local.vector(values.iter().copied()),
        (1, &[size, initial]) if size & 1 == 0 => {
            local.vector(std::iter::repeat_n(initial, size >> 1))
        }
        (3, &[size, initial]) if size & 1 == 0 => {
            crate::data::character(initial).and_then(|ch| local.filled_string(size >> 1, ch))
        }
        _ => None,
    }?;
    let due = local.due();
    Some(allocation_result(unsafe { &mut *exec }, Some(value), due))
}

// Native callers supply tagged words followed by any raw suffix. Allocation may
// arm the next mapped poll, but neither helper can collect or enter Lisp.
lisp_entry! {
unsafe fn instance(
    exec: *mut Execution,
    layout: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    // Keep the two constructor frames independent. Both targets use
    // the native calling convention so the dispatcher can tail-call.
    if layout == DOUBLE_LAYOUT {
        unsafe { double_instance(exec, ptr, len) }
    } else {
        unsafe { aggregate_instance(exec, layout, ptr, len) }
    }
}
}

#[inline(never)]
unsafe extern "C" fn double_instance(exec: &mut Execution, ptr: *const usize, len: usize) -> usize {
    let slots = unsafe { std::slice::from_raw_parts(ptr, len) };
    // Both arguments are tagged unsigned 32-bit words. Concatenate
    // them without converting through the machine floating point unit.
    let &[lo, hi] = slots else {
        exec.pending = exec.type_error;
        return 0;
    };
    if (lo | hi) & 1 != 0 || (lo | hi) >> 33 != 0 {
        exec.pending = exec.type_error;
        return 0;
    }
    let bits = ((hi as u64) << 31) | ((lo as u64) >> 1);
    // While threads run, box privately without the heap lock.
    if let Some(local) = unsafe { exec.local_objects.cast::<crate::heap::objects::LocalObjects>().as_mut() } {
        let due = local.due();
        return allocation_result(exec, local.double(bits), due);
    }
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    allocation_result(exec, objects.double(bits), objects.due())
}

#[inline(never)]
unsafe extern "C" fn aggregate_instance(
    exec: &mut Execution,
    layout: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    if layout >= FIRST_INSTANCE_LAYOUT && len < MIXED_SIZE as usize {
        let slots = unsafe { std::slice::from_raw_parts(ptr, len) };
        if let Some((value, due)) = objects.ready_instance(layout, slots) {
            return allocation_result(exec, Some(value), due);
        }
    }
    unsafe { aggregate_instance_slow(exec, layout, ptr, len) }
}

#[inline(never)]
unsafe extern "C" fn aggregate_instance_slow(
    exec: &mut Execution,
    layout: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    // Mixed constructors and copiers encode the trailing raw count
    // alongside the payload length. Decode before borrowing the slice.
    let (len, raw) = if layout >= FIRST_INSTANCE_LAYOUT && len & MIXED_SIZE as usize != 0 {
        (len & MIXED_WORD_MASK as usize, (len as u32 ^ MIXED_SIZE) >> RAW_COUNT_SHIFT)
    } else {
        (len, 0)
    };
    let slots = unsafe { std::slice::from_raw_parts(ptr, len) };
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    let result = if layout == COMPLEX_LAYOUT {
        let &[a, b] = slots else {
            exec.pending = exec.type_error;
            return 0;
        };
        let (Some(x), Some(y)) = (unsafe { Real::decode(a) }, unsafe { Real::decode(b) }) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let double = matches!(x, Real::Double(_)) || matches!(y, Real::Double(_));
        if double {
            let mut widen = |r: Real, v| match r {
                Real::Double(_) => Some(v),
                _ => objects.double(r.widened(true)),
            };
            widen(x, a)
                .zip(widen(y, b))
                .and_then(|(re, im)| objects.complex(re, im))
        } else if matches!(x, Real::Single(_)) || matches!(y, Real::Single(_)) {
            let word = |r: Real| ((r.widened(false) as usize) << 32) | SINGLE_TAG as usize;
            objects.complex(word(x), word(y))
        } else {
            objects.complex(a, b)
        }
    } else if layout == SYMBOL_LAYOUT {
        let &[name, home] = slots else {
            return allocation_result(exec, None, false);
        };
        objects.symbol(0, name, home, exec.nil)
    } else if layout == CALLABLE_LAYOUT {
        // Only a pinned function descriptor can back a closure. As with
        // indirect calls, operands must be valid tagged Lisp values.
        let &[body, env] = slots else {
            return allocation_result(exec, None, false);
        };
        let Some(version) = (unsafe { pinned_body_version(body) }) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let entry = egcl_closure_entry as *const () as usize;
        // While threads run, allocate on this thread's own pages.
        if let Some(local) = unsafe { exec.local_objects.cast::<crate::heap::objects::LocalObjects>().as_mut() } {
            let due = local.due();
            return allocation_result(exec, local.closure(entry, env, version as usize, body), due);
        }
        objects.closure(entry, env, version as usize, body)
    } else {
        objects.instance_with_raw(layout, slots, raw)
    };
    allocation_result(exec, result, objects.due())
}

// Dividing tagged fixnums leaves the remainder tagged. A nonzero even
// divisor excludes MIN % -1. MOD takes the sign of the divisor.
fn fixnum_mod(x: i64, y: i64) -> i64 {
    let r = x % y;
    if r != 0 && (r ^ y) < 0 { r + y } else { r }
}

#[test]
fn fixnum_mod_follows_the_divisor() {
    // x86-64 normally bypasses this helper in generated code.
    for x in [i64::MIN, -16, -14, -2, 0, 2, 14, 16, i64::MAX - 1] {
        for y in [i64::MIN, -14, -2, 2, 14, i64::MAX - 1] {
            let r = fixnum_mod(x, y);
            assert_eq!(r & 1, 0);
            assert!(r == 0 || r.signum() == y.signum());
            assert!(r.unsigned_abs() < y.unsigned_abs());
            assert_eq!((i128::from(x) - i128::from(r)) % i128::from(y), 0);
        }
    }
}

// Only tagged operands from native frames. No collection or Lisp calls.
// The buffer ABI reserves zero for a pending transfer.
lisp_entry! {
unsafe fn key_operation(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let exec = unsafe { &mut *exec };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    match (mode, args) {
        (0, &[key]) if key & 1 == 0 => crate::data::fixnum_hash(key),
        (0, &[key])
            if key & TAG_MASK as usize == HEAP_TAG as usize
                && unsafe { control::Chain::has_symbol_header(key - HEAP_TAG as usize) } =>
        {
            // A symbol cannot be numeric or a newly allocated cons.
            // Keep the same identity hash across GC and core restoration.
            let heap = exec.heap.cast::<ConsSpace>();
            if unsafe { team::parallel(exec) }.is_none() {
                unsafe { &mut *heap }.cached_symbol_hash(key)
            } else {
                unsafe { &*heap }.symbol_hash(key)
            }
        }
        (0, &[key]) => {
            let mut hash = DefaultHasher::new();
            if let Some(value) = unsafe { exact(key) } {
                value.hash(&mut hash);
            } else if let Some(bits) = unsafe { crate::data::double_bits(key) } {
                bits.hash(&mut hash);
            } else if let Some(parts) = unsafe { complex_key(key) } {
                parts.hash(&mut hash);
            } else {
                // Pinned identities must survive ASLR when restoring a core.
                // Other threads may run: take only a shared reference and
                // leave publishing the cursor to a lone thread.
                if matches!(
                    (key & 15) as u32,
                    LIST_TAG | CALLABLE_TAG | INSTANCE_TAG | HEAP_TAG
                ) {
                    if unsafe { team::parallel(exec) }.is_none() {
                        unsafe { &mut *exec.heap.cast::<ConsSpace>() }.advance(exec.cons_next);
                    }
                    let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
                    heap.assign_hash(key).hash(&mut hash);
                } else {
                    key.hash(&mut hash);
                }
            }
            (hash.finish() as u32 as usize + 1) << 1
        }
        (5, &[x, y]) if (x | y) & 1 == 0 && y != 0 => fixnum_mod(x as i64, y as i64) as usize,
        // A body was entered with the wrong argument count. FP and PC are
        // the caller's frame and the return address of its call.
        (4, &[fp, pc]) => {
            let code = exec.arity_error;
            unsafe { signal_runtime_error(exec, fp, pc, &[0], code, true) };
            0
        }
        (1, &[a, b]) => {
            if unsafe { control::eql(a, b) } {
                2
            } else {
                exec.nil
            }
        }
        (2, &[op, x, ref rest @ ..]) => unsafe { integer_operation(exec, op, x, rest) },
        // The printer's digits for a bignum in RADIX 2..36.
        (3, &[x, radix]) => unsafe { integer_operation(exec, 20, x, &[radix]) },
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}
}

/// Integer kernels for the Lisp numeric library. The library has already
/// checked argument types and divisors, so a mismatch is a type error.
/// Results are canonical: fixnums whenever they fit.
///
/// # Safety
/// The words are live tagged values from a native frame.
unsafe fn integer_operation(exec: &mut Execution, op: usize, x: usize, rest: &[usize]) -> usize {
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    match unsafe { integer_kernel(objects, exec.nil, op, x, rest) } {
        Some(word) => allocation_result(exec, Some(word), objects.due()),
        None => {
            let oversized = op >> 1 == 4 && unsafe { ash_exceeds_storage(x, rest) };
            exec.pending = if oversized { exec.storage_error } else { exec.type_error };
            0
        }
    }
}

/// True when ASH of X by the first of REST cannot be stored: the result
/// would need more limbs than a bignum header counts, or more bytes than
/// the heap limit. The shift must be refused before it allocates, or the
/// process aborts instead of signalling STORAGE-CONDITION.
///
/// # Safety
/// The words are live tagged values from a native frame.
unsafe fn ash_exceeds_storage(x: usize, rest: &[usize]) -> bool {
    let Some(count) = rest.first().and_then(|&c| crate::data::fixnum_value(c)) else {
        return false;
    };
    if count <= 0 {
        return false;
    }
    let Some(a) = (unsafe { crate::data::integer(x) }) else { return false };
    if a.is_zero() {
        return false;
    }
    let bits = (a.integer_length() as u64).saturating_add(count as u64);
    // BIGNUM_WORDS counts limbs in a u32, less the two header words.
    let limb_cap = (u64::from(u32::MAX) - 2) * 64;
    let heap = crate::heap::objects::heap_limit() as u64;
    bits > limb_cap || (heap != 0 && bits / 8 > heap)
}

/// INTEGER-OPERATION into this thread's buffer, without the heap lock.
/// None when the operands are invalid or the buffer is full: the caller
/// then takes the locked path, which reports any error.
///
/// # Safety
/// As for [`integer_operation`].
unsafe fn local_integer(
    exec: &mut Execution,
    local: &mut crate::heap::objects::LocalObjects,
    op: usize,
    x: usize,
    rest: &[usize],
) -> Option<usize> {
    let word = unsafe { integer_kernel(local, exec.nil, op, x, rest) }?;
    let due = local.due();
    Some(allocation_result(exec, Some(word), due))
}

/// ARITHMETIC on two integers, fixnums or bignums, into this thread's
/// buffer: + (0), - (1), an exact quotient (2), * (5), comparison (6),
/// LOGAND (7), a right shift (8), LOGIOR (9), LOGXOR (10) and
/// integer-only multiplication (11). None for other operands or
/// operations, a ratio or a zero divisor, or a full buffer: the caller
/// then takes the locked path.
///
/// # Safety
/// L and R are live tagged values from a native frame.
unsafe fn local_exact(
    exec: &mut Execution,
    local: &mut crate::heap::objects::LocalObjects,
    l: usize,
    r: usize,
    operation: usize,
) -> Option<usize> {
    if !matches!(operation, 0..=2 | 5..=11) {
        return None;
    }
    let a = unsafe { crate::data::integer(l) }?;
    let n = match operation {
        8 => {
            let count = crate::data::fixnum_value(r).filter(|&c| c >= 0)?;
            a.ash(-count)
        }
        _ => {
            let b = unsafe { crate::data::integer(r) }?;
            match operation {
                0 => a.add(&b),
                1 => a.sub(&b),
                2 => {
                    let (q, r) = a.divrem(&b)?;
                    r.is_zero().then_some(q)?
                }
                5 | 11 => a.mul(&b),
                6 => return Some((a.cmp_value(&b) as isize * 2) as usize),
                9 => a.bitop(&b, |p, q| p | q),
                10 => a.bitop(&b, |p, q| p ^ q),
                _ => a.bitop(&b, |p, q| p & q),
            }
        }
    };
    exec.fp_fault = 0;
    let word = integer_out(local, &n)?;
    let due = local.due();
    Some(allocation_result(exec, Some(word), due))
}

/// The result of an integer operation, allocated in OUT.
///
/// # Safety
/// As for [`integer_operation`].
unsafe fn integer_kernel(
    out: &mut impl crate::heap::objects::Results,
    nil: usize,
    op: usize,
    x: usize,
    rest: &[usize],
) -> Option<usize> {
    use crate::bignum::Round;
    let int = |v: usize| unsafe { crate::data::integer(v) };
    let small = crate::data::fixnum_value;
    // TRUNCATE a finite float toward zero. Saturating i64 conversion
    // lands outside the fixnum range on overflow. NIL asks Lisp to
    // construct a bignum or handle an infinity or NaN as before.
    if op == 14 << 1 {
        let f = if x as u32 == SINGLE_TAG {
            f32::from_bits((x >> 32) as u32) as f64
        } else {
            f64::from_bits(unsafe { crate::data::double_bits(x) }?)
        };
        return Some(if f.is_finite() {
            crate::data::fixnum(f as i64 as i128).unwrap_or(nil)
        } else {
            nil
        });
    }
    // INTEGER-LENGTH counts the bits below the infinite sign extension.
    if op == 8 << 1 && let Some(n) = small(x) {
        let magnitude = if n < 0 { !n } else { n } as u64;
        return Some((u64::BITS - magnitude.leading_zeros()) as usize * 2);
    }
    // GCD of two fixnums without division (Stein's algorithm). Each
    // magnitude fits a u64, even MIN-FIXNUM's, whose GCD may need a bignum.
    if op == 11 << 1
        && let Some(a) = small(x)
        && let Some(b) = rest.first().copied().and_then(small)
    {
        let g = crate::bignum::binary_gcd(a.unsigned_abs(), b.unsigned_abs()) as i128;
        return crate::data::fixnum(g).or_else(|| integer_out(out, &Int::from_i128(g)));
    }
    // A 63-bit operand shifted by up to 62 bits fits in i128.
    // Keep the limb path for results that need a bignum.
    if op >> 1 == 4
        && let Some(n) = small(x)
        && let Some(count @ 0..=62) = rest.first().copied().and_then(small)
        && let Some(word) = crate::data::fixnum((n as i128) << count)
    {
        return Some(word);
    }
    // Signed fixnums have one spare bit in i64, including MIN / -1.
    if op >> 1 == 13 {
        let q = small(x)?.checked_div(small(*rest.first()?)?)? as i128;
        return crate::data::fixnum(q).or_else(|| integer_out(out, &Int::from_i128(q)));
    }
    if op >> 1 == 10 && let Some(n) = small(x) {
        let radix = small(*rest.first()?)?;
        if !(2..=36).contains(&radix) {
            return None;
        }
        // Even MIN-FIXNUM needs at most 63 binary digits and a sign.
        let mut buf = [0u8; 64];
        let mut pos = buf.len();
        let mut magnitude = n.unsigned_abs();
        loop {
            pos -= 1;
            let digit = magnitude % radix as u64;
            buf[pos] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"[digit as usize];
            magnitude /= radix as u64;
            if magnitude == 0 {
                break;
            }
        }
        if n < 0 {
            pos -= 1;
            buf[pos] = b'-';
        }
        return out.digits(&buf[pos..]);
    }
    let a = int(x)?;
    let b = || rest.first().copied();
    Some(match op >> 1 {
        // FLOOR, CEILING, TRUNCATE and ROUND return #(quotient remainder).
        mode @ 0..=3 => {
            let mode = [Round::Floor, Round::Ceiling, Round::Truncate, Round::Nearest][mode];
            let (q, r) = a.divide(&int(b()?)?, mode)?;
            let q = integer_out(out, &q)?;
            let r = integer_out(out, &r)?;
            out.pair(q, r)?
        }
        4 => {
            if unsafe { ash_exceeds_storage(x, rest) } {
                return None;
            }
            integer_out(out, &a.ash(small(b()?)?))?
        }
        5 => integer_out(out, &a.bitop(&int(b()?)?, |p, q| p & q))?,
        6 => integer_out(out, &a.bitop(&int(b()?)?, |p, q| p | q))?,
        7 => integer_out(out, &a.bitop(&int(b()?)?, |p, q| p ^ q))?,
        8 => crate::data::fixnum(a.integer_length() as i128)?,
        9 => crate::data::fixnum(a.logcount() as i128)?,
        10 => {
            let radix = u32::try_from(small(b()?)?).ok().filter(|r| (2..=36).contains(r))?;
            out.digits(a.to_radix(radix).as_bytes())?
        }
        11 => integer_out(out, &a.gcd(&int(b()?)?))?,
        // Exact integer square root by Newton iteration from above.
        12 if !a.neg => {
            if a.is_zero() {
                return Some(0);
            }
            let mut x = Int::from_i128(1).ash(a.integer_length().div_ceil(2) as i64);
            loop {
                let y = x.add(&a.divrem(&x)?.0).ash(-1);
                if y.cmp_value(&x) != std::cmp::Ordering::Less {
                    break integer_out(out, &x)?;
                }
                x = y;
            }
        }
        _ => return None,
    })
}

fn integer_out(out: &mut impl crate::heap::objects::Results, n: &Int) -> Option<usize> {
    if let Some(word) = n.to_i128().and_then(crate::data::fixnum) {
        return Some(word);
    }
    out.bignum(n)
}

// The two probes return NIL to request the Lisp fallback. Neither needs
// the shared heap lock because parallel execution always takes that path.
lisp_entry! {
unsafe fn exclude_char(exec: *mut Execution, item: usize, list: usize) -> usize {
    let exec = unsafe { &mut *exec };
    if !exec.parallel && item & TAG_MASK as usize == CHARACTER_TAG as usize
        && unsafe { &mut *exec.heap.cast::<ConsSpace>() }.excludes_char(list, item >> 4)
    {
        return item;
    }
    exec.nil
}
}

lisp_entry! {
unsafe fn string_copy(
    exec: *mut Execution, source: usize, start: usize, end: usize, mode: u32,
) -> usize {
    let exec = unsafe { &mut *exec };
    unsafe { helpers::short_string_copy(exec, mode, source, start, end) }.unwrap_or(exec.nil)
}
}

lisp_entry! {
unsafe fn allocate_vector(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    // A private output stream has no constructor arguments. Its layout
    // number doubles as an allocation mode, above the vector primitives.
    if mode >= FIRST_INSTANCE_LAYOUT && args.is_empty() {
        if !exec.parallel {
            let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
            if let Some((value, due)) = objects.ready_stream(mode, exec.nil) {
                return allocation_result(exec, Some(value), due);
            }
        }
        return exec.nil;
    }
    if let (3, &[size, initial]) = (mode, args)
        && size & 1 == 0
        && initial == CHARACTER_TAG as usize
    {
        let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
        if let Some((value, due)) = objects.ready_zero_string(size >> 1) {
            return allocation_result(exec, Some(value), due);
        }
    }
    unsafe { allocate_vector_slow(exec, mode, ptr, len) }
}
}

#[inline(never)]
unsafe extern "C" fn allocate_vector_slow(
    exec: &mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
    let result = match (mode, args) {
        (9, &[size, code, initial]) => unsafe { packed::make(objects, size, code, initial) },
        (10, &[v]) => return unsafe { packed::kind(v) }.unwrap_or(exec.nil),
        (0, values) => objects.vector(values.iter().copied()),
        (1, &[size, initial]) => objects.vector(std::iter::repeat_n(initial, size >> 1)),
        (2, &[size, initial]) if size & 1 == 0 && initial & 1 == 0 && initial <= 510 => {
            objects.octets(size >> 1, (initial >> 1) as u8)
        }
        (7, &[size, initial]) if size & 1 == 0 && initial & 1 == 0 && initial <= 510 => {
            objects.base_string(size >> 1, (initial >> 1) as u8)
        }
        (6, &[size, initial]) if size & 1 == 0 && initial & 1 == 0 && initial <= 131070 => {
            objects.u16s(size >> 1, (initial >> 1) as u16)
        }
        (8, &[size, initial]) if size & 1 == 0 && initial & 1 == 0 => {
            i16::try_from((initial as isize) >> 1)
                .ok()
                .and_then(|value| objects.i16s(size >> 1, value))
        }
        (5, &[size, initial]) if size & 1 == 0 => {
            // The caller passed a rooted Lisp word. Capture its payload before allocation.
            unsafe { crate::data::double_bits(initial) }
                .and_then(|bits| objects.doubles(size >> 1, bits))
        }
        (4, &[size, initial]) if size & 1 == 0 && matches!(initial, 0 | 2) => {
            objects.bits(size >> 1, initial == 2)
        }
        (3, &[size, initial]) if size & 1 == 0 => {
            crate::data::character(initial).and_then(|ch| objects.filled_string(size >> 1, ch))
        }
        _ => None,
    };
    allocation_result(exec, result, objects.due())
}

/// Arm the next mapped poll, as an allocation that exhausts a budget does.
fn request_poll(exec: &mut Execution) {
    if !exec.context.is_null() {
        exec.poll = Some(poll);
        exec.poll_requested = true;
    }
}

fn allocation_result(exec: &mut Execution, result: Option<usize>, due: bool) -> usize {
    // On weakly ordered machines, make a new object's initialization
    // visible before any later store can publish it to another thread.
    #[cfg(not(any(target_arch = "x86_64", target_arch = "s390x")))]
    std::sync::atomic::fence(Ordering::Release);
    if let Some(word) = result {
        if due && !exec.context.is_null() {
            exec.poll = Some(poll);
            exec.poll_requested = true;
        }
        word
    } else {
        exec.pending = exec.storage_error;
        0
    }
}

lisp_entry! {
unsafe fn store_slot(
    exec: *mut Execution,
    index: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    // Publish inline cons allocations before testing the new edge for youth.
    heap.advance(exec.cons_next);
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    let stored = match *args {
        [cell, value] if index == 0 && cell & TAG_MASK as usize == LIST_TAG as usize => {
            heap.store(cell, false, value)
        }
        [object, value] => heap.store_slot(object, index as usize, value),
        [vector, subscript, value] => heap.store_element(vector, subscript >> 1, value),
        _ => false,
    };
    if stored {
        return 1;
    }
    // A string store can only target managed, mutable character storage.
    exec.pending = if len == 3 && index == 1 {
        exec.type_error
    } else {
        exec.storage_error
    };
    0
}
}

macro_rules! float_operation {
    ($a:expr, $b:expr, $operation:expr) => {
        match $operation {
            0 => $a + $b,
            1 => $a - $b,
            2 => $a / $b,
            _ => $a * $b,
        }
    };
}

/// A worker can box doubles privately. Only a lone mutator or a caller
/// holding the heap lock can supply the tables needed by other results.
enum ArithmeticStorage<'a> {
    Worker(&'a mut crate::heap::objects::LocalObjects),
    Exclusive(&'a mut crate::heap::objects::Objects),
}

impl<'a> ArithmeticStorage<'a> {
    fn exclusive(self) -> Option<&'a mut crate::heap::objects::Objects> {
        match self {
            Self::Exclusive(objects) => Some(objects),
            Self::Worker(_) => None,
        }
    }

    #[inline(always)]
    fn box_double(self, ctx: &mut Execution, bits: u64) -> usize {
        match self {
            Self::Worker(local) => {
                let due = local.due();
                allocation_result(ctx, local.double(bits), due)
            }
            Self::Exclusive(objects) => {
                let value = objects.double(bits);
                // Compiled x86-64 code boxes the next doubles itself.
                if cfg!(target_arch = "x86_64") && std::ptr::eq(ctx.double_chunk, &raw const objects.double_chunk) {
                    objects.refill_double_chunk();
                }
                allocation_result(ctx, value, objects.due())
            }
        }
    }
}

// Noncollecting helper. The managed frame has spilled all live operands.
// Exact results may allocate bignums and ratios, which arms the next poll.
lisp_entry! {
unsafe fn arithmetic(
    exec: *mut Execution,
    l: usize,
    r: usize,
    operation: usize,
) -> usize {
    // SAFETY: the single-thread entry is replaced on entering parallel
    // execution. Its only parallel caller holds the team heap lock.
    let ctx = unsafe { &mut *exec };
    let objects = unsafe { &mut (*ctx.heap.cast::<ConsSpace>()).objects };
    unsafe { try_arithmetic(ctx, ArithmeticStorage::Exclusive(objects), l, r, operation) }
        .expect("exclusive arithmetic needs no retry")
}
}

/// None requests a retry under the heap lock, before any allocation.
/// A Lisp error is a completed operation with a pending condition.
///
/// # Safety
/// Both words are live tagged values. The caller owns the execution
/// record and the supplied storage until this noncollecting call returns.
#[inline(always)]
unsafe fn try_arithmetic(
    ctx: &mut Execution,
    out: ArithmeticStorage<'_>,
    l: usize,
    r: usize,
    operation: usize,
) -> Option<usize> {
    ctx.fp_fault = 0;
    // Operation 12 is comparison for a language in which an unordered
    // pair is not an error: it answers "greater", so every ordered
    // predicate built on the result is false, as IEEE 754 requires.
    let ieee = operation == 12;
    let operation = if ieee { 6 } else { operation };
    // EGCL_ENTER installs masked nearest-even arithmetic. Keep finite
    // float operations out of the general rational and complex decoder.
    // Nonfinite results still go through the checked trap service.
    // On s390x that service classifies the exception itself.
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x")))]
    if matches!(operation, 0..=2 | 5 | 6) && (l | r) & 1 != 0 {
        // An exactly representable fixnum can share its peer's format
        // even for comparison. Leave larger integers to the exact path.
        let small = |v: usize, digits| {
            let n = v as i64 >> 1;
            (v & 1 == 0 && n.unsigned_abs() <= 1u64 << digits).then_some(n)
        };
        if l as u32 == SINGLE_TAG || r as u32 == SINGLE_TAG {
            let operand = |word: usize| {
                if word as u32 == SINGLE_TAG {
                    Some(f32::from_bits((word >> 32) as u32))
                } else {
                    small(word, f32::MANTISSA_DIGITS).map(|n| n as f32)
                }
            };
            if let (Some(a), Some(b)) = (operand(l), operand(r)) {
                if operation == 6 {
                    if let Some(order) = a.partial_cmp(&b) {
                        return Some((order as isize * 2) as usize);
                    }
                    if ieee {
                        return Some(2);
                    }
                } else {
                    let value = float_operation!(a, b, operation);
                    if value.is_finite() {
                        return Some(((value.to_bits() as usize) << 32) | SINGLE_TAG as usize);
                    }
                }
            }
        } else {
            let operand = |word: usize| {
                if word & 1 == 0 {
                    small(word, f64::MANTISSA_DIGITS).map(|n| n as f64)
                } else {
                    unsafe { crate::data::double_bits(word) }.map(f64::from_bits)
                }
            };
            if let (Some(a), Some(b)) = (operand(l), operand(r)) {
                if operation == 6 {
                    if let Some(order) = a.partial_cmp(&b) {
                        return Some((order as isize * 2) as usize);
                    }
                    if ieee {
                        return Some(2);
                    }
                } else {
                    let value = float_operation!(a, b, operation);
                    if value.is_finite() {
                        return Some(out.box_double(ctx, value.to_bits()));
                    }
                }
            }
        }
    }
    let result = unsafe { general_arithmetic(ctx, out, l, r, operation) };
    // Only an unordered comparison leaves the number error with a zero.
    if ieee && result == Some(0) && ctx.pending == ctx.number_error {
        ctx.pending = 0;
        return Some(2);
    }
    result
}

// Keep the larger stack frame for exact arithmetic off the float path.
#[cfg_attr(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x")), inline(never))]
unsafe fn general_arithmetic(
    ctx: &mut Execution,
    out: ArithmeticStorage<'_>,
    l: usize,
    r: usize,
    operation: usize,
) -> Option<usize> {
    // Fixnum overflow re-enters here. A 63-bit sum or product fits i128,
    // so only a result outside the fixnum range allocates limbs.
    if l & 1 == 0 && r & 1 == 0 && matches!(operation, 0 | 1 | 5 | 11) {
        let (a, b) = ((l as i64 >> 1) as i128, (r as i64 >> 1) as i128);
        let n = match operation {
            0 => a + b,
            1 => a - b,
            _ => a * b,
        };
        let objects = out.exclusive()?;
        let result = integer_value(objects, &Int::from_i128(n));
        return Some(allocation_result(ctx, result, objects.due()));
    }
    // Integer products, bitwise operations and arithmetic right shifts. Either
    // operand may be a bignum. Anything else is a type error.
    if matches!(operation, 7..=11) {
        let value = (|| {
            let a = unsafe { crate::data::integer(l) }?;
            if operation != 8 {
                let b = unsafe { crate::data::integer(r) }?;
                return Some(match operation {
                    9 => a.bitop(&b, |p, q| p | q),
                    10 => a.bitop(&b, |p, q| p ^ q),
                    11 => a.mul(&b),
                    _ => a.bitop(&b, |p, q| p & q),
                });
            }
            let count = crate::data::fixnum_value(r).filter(|&c| c >= 0)?;
            Some(a.ash(-count))
        })();
        let Some(value) = value else {
            ctx.pending = ctx.type_error;
            return Some(0);
        };
        let objects = out.exclusive()?;
        let result = integer_value(objects, &value);
        return Some(allocation_result(ctx, result, objects.due()));
    }
    // A fixnum or short ratio already contains the requested integer.
    if matches!(operation, 3 | 4)
        && let Some((n, d)) = unsafe { crate::data::small_parts(l) }
    {
        return Some(((if operation == 3 { n } else { d }) as usize) << 1);
    }
    if operation == 6
        && let Some(order) = unsafe { crate::data::integer_order(l, r) }
    {
        return Some((order as isize * 2) as usize);
    }
    if operation == 6
        && let Some((a, b)) = unsafe { crate::data::small_parts(l) }
        && let Some((c, d)) = unsafe { crate::data::small_parts(r) }
    {
        // Cross products of fixnum components fit in i128.
        return Some(((a * d).cmp(&(b * c)) as isize * 2) as usize);
    }
    if matches!(operation, 0..=2 | 5)
        && let Some((num, den)) = unsafe { crate::data::small_ratio_op(l, r, operation) }
    {
        if den == 2 {
            return Some(num);
        }
        let objects = out.exclusive()?;
        return Some(allocation_result(ctx, objects.ratio(num, den), objects.due()));
    }
    let result = if matches!(operation, 0..=2 | 5 | 6) {
        // Comparisons need the exact rational even if it rounds to its peer.
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let pair = if operation != 6 && l & r & 1 != 0 {
            unsafe { float::arithmetic_pair(l, r) }
        } else {
            None
        };
        #[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
        let pair = None;
        let pair = pair.or_else(|| unsafe { Real::decode_pair(l, r) });
        let Some((x, y)) = pair else {
            if operation != 6 {
                // SAFETY: as above, both words are live managed values.
                return Some(unsafe { complex::arithmetic(ctx, out.exclusive()?, l, r, operation) });
            }
            ctx.pending = ctx.type_error;
            return Some(0);
        };
        if operation == 6 {
            return Some(match x.compare(&y) {
                Some(order) => (order as isize * 2) as usize,
                None => {
                    ctx.pending = ctx.number_error;
                    0
                }
            });
        }
        match real_arithmetic(&x, &y, operation, ctx.fp_traps & HARDWARE_FP_TRAPS) {
            Ok(Real::Double(bits)) => return Some(out.box_double(ctx, bits)),
            Ok(Real::Single(bits)) => return Some(((bits as usize) << 32) | SINGLE_TAG as usize),
            Ok(Real::Rational(value)) => Some(value),
            Err(fault) => {
                ctx.fp_fault = fault;
                None
            }
        }
    } else {
        unsafe { exact(l) }.and_then(|x| match operation {
            3 => Some(Rat::integer(x.num)),
            4 => Some(Rat::integer(x.den)),
            _ => None,
        })
    };
    Some(match result {
        Some(value) => {
            let objects = out.exclusive()?;
            let word = rational_value(objects, None, &value);
            allocation_result(ctx, word, objects.due())
        }
        None => {
            ctx.pending = ctx.number_error;
            0
        }
    })
}

// Keep intermediate components unboxed when composing complex results.
#[inline]
fn real_arithmetic(x: &Real, y: &Real, operation: usize, traps: u32) -> Result<Real, u32> {
    #[cfg(not(any(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")), target_arch = "s390x", target_arch = "powerpc64", target_family = "wasm")))]
    let _ = traps;
    macro_rules! calculate {
        ($a:expr, $b:expr) => {{
            let (a, b) = ($a, $b);
            #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
            {
                // EGCL_ENTER already installed masked nearest-even arithmetic.
                // Invalid, overflow and division by zero all give nonfinite
                // results in this mode. Only those need the checked service
                // to reproduce the configured condition or exact NaN bits.
                let result = float_operation!(a, b, operation);
                if result.is_finite() {
                    u64::from(result.to_bits())
                } else {
                    let double = size_of_val(&a) == 8;
                    #[cfg(target_arch = "aarch64")]
                    use arm64::calculate;
                    #[cfg(target_arch = "x86_64")]
                    use float::calculate;
                    calculate(
                        traps,
                        operation,
                        u64::from(a.to_bits()),
                        u64::from(b.to_bits()),
                        double,
                    )?
                }
            }
            #[cfg(any(target_arch = "s390x", target_arch = "powerpc64", target_family = "wasm"))]
            {
                // s390x runs with FPC traps masked, and Power with FPSCR
                // traps disabled. WebAssembly has none. Derive the IEEE
                // exception from the operands and the result, as the
                // x86-64 status flags would report it, and fail only
                // when that trap is enabled.
                let result = float_operation!(a, b, operation);
                let fault = if result.is_finite() || a.is_nan() || b.is_nan() {
                    0
                } else if result.is_nan() {
                    1
                } else if a.is_infinite() || b.is_infinite() {
                    0
                } else if operation == 2 && b == 0.0 {
                    4
                } else {
                    8
                };
                if fault & traps != 0 {
                    return Err(fault);
                }
                u64::from(result.to_bits())
            }
            #[cfg(not(any(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")), target_arch = "s390x", target_arch = "powerpc64", target_family = "wasm")))]
            {
                if operation == 2 && b == 0.0 {
                    return Err(4);
                }
                let result = float_operation!(a, b, operation);
                if !result.is_finite() {
                    return Err(0);
                }
                u64::from(result.to_bits())
            }
        }};
    }
    if matches!(x, Real::Double(_)) || matches!(y, Real::Double(_)) {
        return Ok(Real::Double(calculate!(
            f64::from_bits(x.widened(true)),
            f64::from_bits(y.widened(true))
        )));
    }
    if matches!(x, Real::Single(_)) || matches!(y, Real::Single(_)) {
        return Ok(Real::Single(calculate!(
            f32::from_bits(x.widened(false) as u32),
            f32::from_bits(y.widened(false) as u32)
        ) as u32));
    }
    let (Real::Rational(a), Real::Rational(b)) = (x, y) else {
        unreachable!()
    };
    Ok(Real::Rational(match operation {
        0 => a.add(b),
        1 => a.sub(b),
        2 => a.div(b).ok_or(0u32)?,
        5 => a.mul(b),
        _ => unreachable!(),
    }))
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PollMode {
    Forced,
    Allocating,
    Strings,
}

// Both installed closures and FMAKUNBOUND signaling closures can move.
// Only a signaling closure retains a displaced definition (otherwise NIL).
/// Closure bindings that retain a displaced definition, ever made in
/// this process: by FMAKUNBOUND, or restored from an image. Counted
/// before the binding is published. While there are none, READ-FUNCTION
/// of a static slot is the slot's value and needs no heap lock.
static DISPLACED: AtomicUsize = AtomicUsize::new(0);

struct ClosureBinding {
    original: usize,
    epoch: u64,
}

struct PollContext<'a> {
    before_env_write: Option<&'a EnvironmentGuard>,
    handoff: Option<threads::Handoff>,
    // A callable this thread runs at its next poll (INTERRUPT-THREAD).
    handshake: Option<usize>,
    // The Lisp function that signals a wrong argument count.
    arity_signaller: Option<usize>,
    // The Lisp function foreign callbacks enter (EGCL-FFI::%CALLBACK-DISPATCH).
    callback_dispatcher: Option<usize>,
    live: Option<live::Live<'a>>,
    closure_bindings: &'a mut std::collections::BTreeMap<u32, ClosureBinding>,
    bodies: &'a [Body],
    bindings: &'a [AtomicUsize],
    epochs: &'a [std::cell::Cell<u64>],
    dependents: &'a std::collections::BTreeMap<u32, Vec<usize>>,
    route: Option<&'a mut recovery::Route>,
    moved: usize,
    packet_moves: usize,
    callers: usize,
    registry: Vec<crate::walk::CodeRange<'a>>,
    helpers: Option<&'a mut helpers::Arena>,
    force: bool,
    keep_armed: bool,
    external: &'a mut [usize],
    // In a synchronous worker (%CALL-ON-WORKER), the index in `external`
    // of the caller's thread handle, or NIL until one is installed.
    thread_handle: Option<usize>,
    literal_roots: *mut [usize],
    // Profile counters of the primary window, frozen while threads run
    // in parallel so shared hot code does not contend on them.
    profiles: &'a std::collections::BTreeMap<profile::Site, usize>,
    profile_base: *mut u8,
}

// Each entry adapter saves the suspended frame and its poll PC: x86-64,
// and AArch64 on Linux and macOS, which share it.
const INTERRUPTS_SUPPORTED: bool = cfg!(any(target_arch = "x86_64", target_os = "linux", target_os = "macos", target_family = "wasm"));

/// Run the queued callable on this thread, nested below the poll at
/// (FP, PC), then resume. The suspended segment stays walkable through a
/// boundary record. Nested polls may collect: the suspended frames' homes
/// are updated in place. Returns true when a THROW, RETURN-FROM or GO
/// left the callable for the suspended frames: the poll then returns
/// nonzero with the transfer pending, and the interrupted frame continues
/// it, as if it had begun there.
#[inline(never)]
unsafe fn run_handshake(
    exec: &mut Execution,
    fp: usize,
    pc: usize,
    callable: usize,
    at_call: bool,
    arguments: &[usize],
) -> bool {
    let boundary = crate::walk::Boundary {
        prev: exec.boundary,
        fp,
        pc,
        host_fp: exec.host_fp,
        at_call,
    };
    let saved = (exec.inline_entry, exec.deopts, exec.fp_traps, exec.fp_fault);
    let floor = unsafe { &mut *exec.chain.cast::<control::Chain>() }.enter_nested(true);
    let depth = unsafe { &*exec.packets.cast::<Packets>() }.depth();
    exec.boundary = &raw const boundary;
    let mut prefix = [0usize; 4];
    let mut args = [0usize; 6];
    args[..arguments.len()].copy_from_slice(arguments);
    let count = arguments.len();
    let entry = std::panic::AssertUnwindSafe(|| unsafe {
        egcl_enter(exec, callable, count, args.as_ptr(), prefix.as_mut_ptr())
    });
    // A panic cannot unwind through the suspended Lisp frames.
    let status = std::panic::catch_unwind(entry).unwrap_or_else(|_| std::process::abort());
    exec.boundary = boundary.prev;
    exec.host_fp = boundary.host_fp;
    (exec.inline_entry, exec.deopts, exec.fp_traps, exec.fp_fault) = saved;
    // A transfer that escaped the nested Lisp has already unwound its own
    // records. Values delivered to a CATCH or BLOCK stay on top.
    let escaping = status != 0 && control::transferring(exec.pending);
    unsafe { &mut *exec.chain.cast::<control::Chain>() }.leave_nested(floor, escaping);
    let delivering = escaping && exec.pending == control::DELIVER;
    unsafe { &mut *exec.packets.cast::<Packets>() }.unwind_to(depth, delivering);
    if status != 0 && !escaping {
        // Anything else that ended the callable stops at the boundary;
        // the interrupted code resumes.
        exec.pending = 0;
    }
    escaping
}

/// Run the registered callback dispatcher with ARGUMENTS, nested at the
/// suspended call site (FP, PC) of a Lisp frame whose callee entered a
/// foreign call. Unlike a handshake, the entry is a barrier: no THROW,
/// RETURN-FROM or GO can leave it, since C frames lie between it and the
/// suspended Lisp. Returns the dispatcher's primary value, or None when
/// there is no dispatcher or the entry ended in a transfer or error.
// Only FFI callback entries, which exist on x86-64 Linux and Windows and
// AArch64, s390x and ppc64le Linux, call back.
#[cfg_attr(
    not(any(
        all(any(target_os = "linux", windows), target_arch = "x86_64"),
        all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64"))
    )),
    allow(dead_code)
)]
unsafe fn run_callback(exec: &mut Execution, fp: usize, pc: usize, arguments: &[usize]) -> Option<usize> {
    let callable = unsafe { exec.context.cast::<PollContext>().as_ref() }?.callback_dispatcher?;
    let boundary = crate::walk::Boundary {
        prev: exec.boundary,
        fp,
        pc,
        host_fp: exec.host_fp,
        at_call: true,
    };
    let saved = (exec.inline_entry, exec.deopts, exec.fp_traps, exec.fp_fault, exec.pending);
    let floor = unsafe { &mut *exec.chain.cast::<control::Chain>() }.enter_nested(false);
    let depth = unsafe { &*exec.packets.cast::<Packets>() }.depth();
    exec.boundary = &raw const boundary;
    exec.pending = 0;
    let mut prefix = [0usize; 4];
    let mut args = [0usize; 6];
    args[..arguments.len()].copy_from_slice(arguments);
    let count = arguments.len();
    let entry = std::panic::AssertUnwindSafe(|| unsafe {
        egcl_enter(exec, callable, count, args.as_ptr(), prefix.as_mut_ptr())
    });
    // A panic cannot unwind through the C and Lisp frames below.
    let status = std::panic::catch_unwind(entry).unwrap_or_else(|_| std::process::abort());
    exec.boundary = boundary.prev;
    exec.host_fp = boundary.host_fp;
    unsafe { &mut *exec.chain.cast::<control::Chain>() }.leave_nested(floor, false);
    unsafe { &mut *exec.packets.cast::<Packets>() }.unwind_to(depth, false);
    (exec.inline_entry, exec.deopts, exec.fp_traps, exec.fp_fault, exec.pending) = saved;
    (status == 0 && prefix[0] >= 1).then_some(prefix[1])
}

lisp_entry! {
/// The poll-shaped site of a T1 type-error stub or pending-code
/// conversion: FP and PC are the frame and this site, KIND tells
/// %SIGNAL-RUNTIME-ERROR which error, DATUM the object. Returns 1 when a
/// handler's transfer is pending, else 0 with the error code pending.
unsafe fn runtime_error(
    exec: *mut Execution,
    fp: usize,
    pc: usize,
    kind: usize,
    datum: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    // Kinds from 16 convert a pending code; smaller ones are type checks.
    let code = match kind >> 1 {
        k if k >= 16 => k - 16,
        _ => exec.type_error,
    };
    // EXTEND-VALUES kept the non-list tail in the suspended packet.
    // Only consume it when converting a pending type error.
    let (kind, datum) = if kind >> 1 == 16 + exec.type_error {
        unsafe { &mut *exec.packets.cast::<Packets>() }
            .take_dotted_tail()
            .map_or((kind, datum), |tail| (4 << 1, tail))
    } else {
        (kind, datum)
    };
    usize::from(unsafe { signal_runtime_error(exec, fp, pc, &[kind, datum], code, false) })
}
}

/// Signal an error found by compiled code as a Lisp condition, nested at
/// a call site (FP, PC), as INTERRUPT-THREAD runs a callable at a poll.
/// ARGS go to %SIGNAL-RUNTIME-ERROR. A handler's non-local exit leaves its
/// transfer pending; anything else leaves CODE, as before. Other targets
/// and invocations that never registered the signaller (thread operation
/// 35) keep CODE. While workers run, the caller must not hold the heap
/// lock: the nested Lisp takes it as any thread does (see locked_key).
unsafe fn signal_runtime_error(
    exec: &mut Execution,
    fp: usize,
    pc: usize,
    args: &[usize],
    code: usize,
    at_call: bool,
) -> bool {
    exec.pending = code;
    let signaller = unsafe { exec.context.cast::<PollContext>().as_ref() }.and_then(|c| c.arity_signaller);
    let Some(callable) = signaller.filter(|_| cfg!(any(target_arch = "x86_64", target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64", target_family = "wasm"))) else {
        return false;
    };
    exec.pending = 0;
    let escaping = unsafe { run_handshake(exec, fp, pc, callable, at_call, args) };
    if !escaping {
        exec.pending = code;
    }
    escaping
}

lisp_entry! {
unsafe fn poll(exec: *mut Execution, fp: usize, pc: usize) -> usize {
    // Keep the walker and scheduler stack frames off the idle path.
    // The compiler arms this callback even when only a future inline
    // allocation might need service.
    let exec = unsafe { &mut *exec };
    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
    stack_guard::rearm();
    if exec.stack_request.pending() {
        let (dump, tick) = exec.stack_request.take();
        if tick != 0 {
            unsafe { sampler::take(exec, fp, pc, tick) };
        }
        if dump {
            unsafe { team::diagnostics::answer(exec, fp, pc) };
        }
    }
    #[cfg(target_family = "wasm")]
    if unsafe { wasm::take_interrupt(exec, fp, pc) } {
        return 1;
    }
    #[cfg(target_family = "wasm")]
    {
        unsafe { wasm::promote(exec, fp, pc, false) };
        if wasm::disarm(exec) {
            return 0;
        }
    }
    if exec.boundary.is_null() {
        if let Some(callable) = unsafe { exec.context.cast::<PollContext>().as_mut() }
            .and_then(|c| c.handshake.take())
            && unsafe { run_handshake(exec, fp, pc, callable, false, &[]) }
        {
            return 1;
        }
        // Interrupts from other threads, one at a time, oldest first.
        if exec.interrupted.load(Ordering::Acquire) {
            exec.interrupted.store(false, Ordering::Relaxed);
            while let Some(callable) = team::next_interrupt(exec) {
                if unsafe { run_handshake(exec, fp, pc, callable, false, &[]) } {
                    // Leave the rest for a poll after the transfer.
                    exec.interrupted.store(true, Ordering::Release);
                    exec.poll = Some(poll);
                    exec.poll_requested = true;
                    return 1;
                }
            }
        }
    }
    // Then service whatever else armed this poll.
    if exec.parallel {
        unsafe { team::leave_parallel_if_idle(exec) };
    }
    if let Some(team) = unsafe { team::parallel(exec) } {
        return unsafe { team::parallel_poll(exec, team, fp, pc) };
    }
    let context = unsafe { &*exec.context.cast::<PollContext>() };
    let dispatch = matches!(context.handoff, Some(threads::Handoff::Queued(_)));
    // A snapshot slice does not move objects or consume stack roots.
    // Never postpone a handoff, a forced poll or an allocation slow path.
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    if exec.requested_gc {
        return unsafe { service_poll(exec, fp, pc, dispatch) };
    }
    if heap.capture_pending()
        && !dispatch
        && !context.force
        && context.route.is_none()
        && exec.cons_next < exec.cons_end
        && !heap.objects.due()
    {
        heap.capture_poll();
        exec.poll_requested = heap.capture_pending();
        if !context.keep_armed && !exec.poll_requested {
            exec.poll = None;
        }
        return unsafe { team::schedule(exec, fp, pc) };
    }
    if dispatch
        || !context.keep_armed
        || context.force
        || context.route.as_ref().is_some_and(|route| route.needs_walk(pc))
        || exec.cons_next >= exec.cons_end
        || heap.objects.due()
    {
        return unsafe { service_poll(exec, fp, pc, dispatch) };
    }
    unsafe { team::schedule(exec, fp, pc) }
}
}

#[inline(never)]
unsafe extern "C" fn service_poll(
    exec: &mut Execution,
    fp: usize,
    pc: usize,
    dispatch: bool,
) -> usize {
    // A handoff or collection can change whether scheduling is needed.
    let status = unsafe { collect_at_poll(exec, fp, pc, dispatch) };
    if status == 0 {
        return unsafe { team::schedule(exec, fp, pc) };
    }
    status
}

/// EGCL_GC_TRACE also reports which condition triggers each collection.
fn gc_trace() -> bool {
    static TRACE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *TRACE.get_or_init(|| std::env::var_os("EGCL_GC_TRACE").is_some())
}

unsafe fn collect_at_poll(exec: &mut Execution, fp: usize, pc: usize, dispatch: bool) -> usize {
    let poll_started = (!dispatch && gc_trace()).then(crate::time::Instant::now);
    let context = unsafe { &mut *exec.context.cast::<PollContext>() };
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let registry = context
            .registry
            .iter()
            .copied()
            .chain(context.helpers.iter().flat_map(|arena| arena.ranges()))
            .chain(context.live.iter().flat_map(live::Live::ranges));
        let lookup = |pc| {
            crate::walk::sorted_lookup(&context.registry, pc)
                .or_else(|| context.helpers.as_deref().and_then(|a| a.lookup(pc)))
                .or_else(|| context.live.as_ref().and_then(|l| l.lookup(pc)))
        };
        let trace_code = exec.full_gc && !exec.parallel && context.route.is_none()
            && context.helpers.as_ref().is_some_and(|a| !a.code.pages.allocations.is_empty()
                && std::sync::Arc::strong_count(&a.code.identity) == 1);
        let mut pcs = Vec::new();
        let homes = unsafe {
            crate::walk::suspend(fp, pc, exec.host_fp, exec.boundary, registry, lookup, |at| {
                if trace_code { pcs.push(at); }
            })
        }?;
        context.callers = homes.callers;
        if dispatch {
            let mut status = 0;
            homes.visit(|slots| {
                status = unsafe { threads::dispatch(exec, context, slots) };
            });
            return Ok(status);
        }
        let mut helpers = context.helpers.as_deref_mut();
        let mut failure = 0;
        let mut collect = |slots: &mut [usize]| {
            let started = events::begin();
            // Managed execution is suspended. The entry adapter owns the
            // unique borrow of the heap for the duration of this call.
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            heap.advance(exec.cons_next);
            let mut roots = Vec::with_capacity(slots.len() + context.external.len());
            roots.extend_from_slice(slots);
            roots.extend_from_slice(context.external);
            let handoff_start = roots.len();
            roots.extend(
                context
                    .handoff
                    .iter_mut()
                    .map(threads::Handoff::root)
                    .chain(context.handshake.iter_mut())
                    .chain(context.arity_signaller.iter_mut())
                    .chain(context.callback_dispatcher.iter_mut())
                    .map(|v| *v),
            );
            let team_start = roots.len();
            let team = unsafe { exec.team.cast::<team::Team>().as_ref() };
            if let Some(team) = team {
                team.trace(|root| roots.push(*root));
            }
            let literal_start = roots.len();
            // Native code only reads this RW table while the visitor is inactive.
            let literals = unsafe { &mut *context.literal_roots };
            roots.extend_from_slice(literals);
            let helper_start = roots.len();
            if let Some(arena) = helpers.as_deref() {
                roots.extend(arena.gc_roots().map(|r| r.load(Ordering::Relaxed)));
            }
            let closure_bindings_start = roots.len();
            // A newer publication supersedes the closure, including a
            // definition installed between interactive invocations.
            context
                .closure_bindings
                .retain(|&slot, record| context.epochs[slot as usize].get() == record.epoch);
            roots.extend(context.closure_bindings.iter().flat_map(|(&slot, record)| {
                [
                    context.bindings[slot as usize].load(Ordering::Acquire),
                    record.original,
                ]
            }));
            let packet_start = roots.len();
            let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
            let chain = unsafe { &mut *exec.chain.cast::<control::Chain>() };
            roots.extend(packets.roots().chain(chain.local_roots()).map(|v| *v));
            roots.extend(chain.shared_roots().map(|v| v.load(Ordering::Relaxed)));
            if trace_code && let Some(arena) = helpers.as_deref_mut() {
                let mut ordinary = roots[..helper_start].to_vec();
                ordinary.extend_from_slice(&roots[closure_bindings_start..]);
                ordinary.extend(context.bindings.iter().map(|s| s.load(Ordering::Acquire)));
                let marked = arena.trace_code(heap, ordinary, &pcs);
                if arena.retire(heap, &marked) {
                    if let Some(team) = team { team.reset_code_sizes(); }
                    for (root, slot) in roots[helper_start..].iter_mut().zip(arena.roots()) {
                        *root = slot.load(Ordering::Relaxed);
                    }
                }
            }
            if gc_trace() {
                eprintln!(
                    "gc trigger thread={} req={} force={} cons={} objects={:?} due={} roots={} prepare_us={}",
                    exec.thread_id,
                    exec.requested_gc,
                    context.force,
                    exec.cons_next >= exec.cons_end,
                    heap.objects.trigger(),
                    heap.objects.due(),
                    roots.len(),
                    poll_started.unwrap().elapsed().as_micros(),
                );
            }
            exec.requested_gc = false;
            if let Ok(report) = heap.collect(&mut roots, std::mem::take(&mut exec.full_gc)) {
                context.moved = report.moved();
                // A completely live nursery needs immediate promotion to
                // make room, or, with threads running, one with too little
                // left to grant each thread a buffer. Even if promotion
                // fails, publish the first move.
                if heap.starved(unsafe { team::parallel(exec) }.is_some()) {
                    match heap.collect(&mut roots, false) {
                        Ok(report) => context.moved += report.moved(),
                        Err(_) => failure = exec.storage_error,
                    }
                }
                slots.copy_from_slice(&roots[..slots.len()]);
                context
                    .external
                    .copy_from_slice(&roots[slots.len()..handoff_start]);
                // In the order collected: the handoff, then the handshake.
                let mut moved = roots[handoff_start..team_start].iter();
                for value in context
                    .handoff
                    .as_mut()
                    .map(threads::Handoff::root)
                    .into_iter()
                    .chain(context.handshake.as_mut())
                    .chain(context.arity_signaller.as_mut())
                    .chain(context.callback_dispatcher.as_mut())
                {
                    *value = *moved.next().unwrap();
                }
                assert!(moved.next().is_none());
                if let Some(team) = team {
                    let mut updated = roots[team_start..literal_start].iter();
                    team.trace(|root| *root = *updated.next().unwrap());
                    assert!(updated.next().is_none());
                }
                literals.copy_from_slice(&roots[literal_start..helper_start]);
                if let Some(arena) = helpers.as_deref() {
                    arena.update_roots(pc, &roots[helper_start..closure_bindings_start]);
                }
                for ((&slot, record), pair) in context
                    .closure_bindings
                    .iter_mut()
                    .zip(roots[closure_bindings_start..packet_start].chunks_exact(2))
                {
                    // Relocation preserves identity and the publication epoch.
                    context.bindings[slot as usize].store(pair[0], Ordering::Release);
                    record.original = pair[1];
                }
                let mut rewritten = roots[packet_start..].iter();
                context.packet_moves = 0;
                for (root, moved) in packets.roots().zip(&mut rewritten) {
                    context.packet_moves += usize::from(*root != *moved);
                    *root = *moved;
                }
                for (root, moved) in chain.local_roots().zip(&mut rewritten) {
                    *root = *moved;
                }
                for (root, moved) in chain.shared_roots().zip(&mut rewritten) {
                    root.store(*moved, Ordering::Relaxed);
                }
                debug_assert!(rewritten.next().is_none());
                #[cfg(any(target_os = "linux", target_os = "macos"))]
                team::diagnostics::report::collected(heap);
                events::finish("gc-moved", context.moved, started);
            } else {
                failure = exec.storage_error;
            }
            unsafe { team::refill(exec) };
            exec.poll_requested = context.force
                || context.route.is_some()
                || heap.objects.due()
                || heap.capture_pending();
            if !context.keep_armed && !exec.poll_requested {
                exec.poll = None;
            }
        };
        homes.visit(&mut collect);
        if failure == 0
            && let Some(route) = context.route.as_deref_mut()
            && let Some((at, slot, value)) = route.rebind
            && at == pc
        {
            publish(
                &context.bindings[slot as usize],
                &context.epochs[slot as usize],
                value,
                context.bodies,
                context.dependents.get(&slot),
            );
            route.rebind = None;
        }
        Ok::<_, ()>(failure)
    }));
    if let Some(start) = poll_started {
        eprintln!("gc poll_us={} thread={}", start.elapsed().as_micros(), exec.thread_id);
    }
    match outcome {
        Ok(Ok(0)) => 0,
        Ok(Ok(token)) => {
            exec.pending = token;
            1
        }
        Ok(Err(())) => {
            exec.pending = 5;
            1
        }
        // A panic can occur mid-evacuation. Resuming with stale roots
        // would corrupt the heap. Do not unwind through generated frames.
        Err(_) => std::process::abort(),
    }
}

#[repr(C, align(16))]
struct Callable {
    header: u64,
    entry: AtomicUsize,
    environment: usize,
    version: u64,
}

const _: () = {
    assert!(std::mem::offset_of!(Callable, environment) == ENVIRONMENT_OFFSET as usize);
    assert!(std::mem::offset_of!(Callable, version) == CALLABLE_VERSION_OFFSET as usize);
    assert!(size_of::<Callable>() == CLOSURE_BODY_OFFSET as usize);
};

// Safety: the native caller supplies a valid tagged value and no GC
// can run here. Both callable forms start with the same aligned header.
// Only a four-word pinned body is a legal closure target. A movable
// closure has a fifth word pointing back to its pinned body.
unsafe fn pinned_body_version(body: usize) -> Option<u64> {
    if body & TAG_MASK as usize != CALLABLE_TAG as usize {
        return None;
    }
    let descriptor = std::ptr::with_exposed_provenance::<Callable>(body - CALLABLE_TAG as usize);
    if unsafe { (*descriptor).header } != header(CALLABLE_LAYOUT, 4).unwrap() {
        return None;
    }
    Some(unsafe { (*descriptor).version })
}

struct Body {
    #[cfg(windows)]
    _unwind: windows::FunctionTable,
    name: Option<String>,
    counter: Option<NonNull<profile::Counts>>,
    version: publication::Version,
    start: usize,
    len: usize,
    specialized: bool,
    // A saved T2 body owns its slot and has no speculative fallback.
    precompiled_t2: bool,
    osr_baseline: Option<usize>,
    // A per-version invalidation word in the pinned RW guard suffix
    // and the same-revision T1 entry for future invocations.
    revocation: Option<(NonNull<AtomicUsize>, usize)>,
    callable: Box<Callable>,
    metadata: Metadata,
}

// The bootstrap host assigns identity and package/name pairs. The runtime
// only creates one pinned object per supplied index.
#[repr(C, align(16))]
struct Symbol {
    header: u64,
    // The pinned slot belongs to this window. Rebinding publishes a
    // new callable in the slot without changing the symbol.
    linkage: AtomicUsize,
}

impl Symbol {
    fn table(n: usize, _compiler: bool) -> crate::heap::storage::Storage<Self> {
        let new = || Self {
            header: header(SYMBOL_LAYOUT, 2).unwrap(),
            linkage: AtomicUsize::new(0),
        };
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        if _compiler && n != 0 {
            const _: () = assert!(size_of::<Symbol>() == 16);
            // SAFETY: both symbol fields are zeroable words. The table
            // is uniquely owned until all headers have been initialized.
            if let Some(mut table) = unsafe { crate::heap::storage::Storage::symbol_table(n) } {
                table.fill_with(new);
                return table;
            }
        }
        (0..n).map(|_| new()).collect::<Box<[_]>>().into()
    }
}

// All publication occurs on the single mutator, including cooperative
// redefinition during a poll. A revoked version never becomes valid again.
fn publish(
    cell: &AtomicUsize,
    epoch: &std::cell::Cell<u64>,
    value: usize,
    bodies: &[Body],
    dependents: Option<&Vec<usize>>,
) {
    if cell.load(Ordering::Acquire) == value {
        return;
    }
    if let Some(ids) = dependents {
        for &id in ids {
            let body = &bodies[id];
            let (word, fallback) = body.revocation.unwrap();
            // The guard suffix and both bodies live for the whole window.
            unsafe { word.as_ref() }.store(1, Ordering::Release);
            let old = body.callable.entry.swap(fallback, Ordering::AcqRel);
            if old != fallback {
                let owner = &bodies[body.version.baseline.unwrap()];
                // A retired version cannot demote a newer installation.
                if owner
                    .callable
                    .entry
                    .compare_exchange(old, fallback, Ordering::AcqRel, Ordering::Acquire)
                    .is_ok()
                {
                    owner.version.advance();
                }
            }
        }
    }
    publication::bump(epoch);
    cell.store(value, Ordering::Release);
}

/// While a saved image's helpers are linked, nothing runs them. Their
/// text is packed into one run, made executable once at the end, and
/// their profile counters go to a separate writable area beyond the
/// largest the text can grow: no `mprotect` and no partly used page for
/// each body.
struct ProtectionBatch {
    mapped: bool,
    // Prepared helpers are installed in a fresh arena in definition order.
    // No profile lookup can observe them until the batch is sealed.
    sites: Vec<(profile::Site, usize)>,
    /// Text is writable from where the batch began to here.
    text_writable_end: usize,
    /// Where the counter area begins, past the most text the batch holds.
    data_begin: usize,
    data_next: usize,
    data_writable_end: usize,
    /// Text ranges to make executable, in increasing order.
    executable: Vec<(usize, usize)>,
}

/// A batch makes this much more of the window writable at a time.
const BATCH_STEP: usize = 64 << 20;

pub struct Window {
    #[cfg(target_os = "linux")]
    jit: jit::Registry,
    protection_batch: Option<ProtectionBatch>,
    // Unused, aligned suffix of the last live helper counter page.
    // The entire page precedes next and remains RW for the window's life.
    helper_counters: std::ops::Range<usize>,
    // Unpublished suffix of the last sealed helper page and body size.
    helper_text: Option<(std::ops::Range<usize>, usize)>,
    // Unused, aligned suffix of the last sealed live helper text page,
    // where append_text can add a body (ppc64le only).
    helper_tail: std::ops::Range<usize>,
    closure_bindings: std::collections::BTreeMap<u32, ClosureBinding>,
    helpers: Option<Box<helpers::Arena>>,
    identity: std::sync::Arc<()>,
    epochs: Vec<std::cell::Cell<u64>>,
    dependents: std::collections::BTreeMap<u32, Vec<usize>>,
    base: NonNull<u8>,
    next: usize,
    slots: usize,
    bodies: Vec<Body>,
    pages: helpers::trace::Pages,
    // Keep diagnostic labels out of reflection and named T2 eligibility.
    perf_labels: std::collections::BTreeMap<usize, String>,
    profiles: std::collections::BTreeMap<profile::Site, usize>,
    symbols: crate::heap::storage::Storage<Symbol>,
    writers: Vec<usize>,
    strings: Vec<PackedString>,
    pool_capacity: usize,
    literal_roots: *mut [usize],
    text_state: text::TextState,
    keyword_adoption: AtomicUsize,
    globals: Box<[AtomicUsize]>,
    plists: Box<[AtomicUsize]>,
    pub conses: ConsSpace,
    pub numbers: Numbers,
    pub last_deopts: usize,
    fp_traps: u32,
    before_env_write: Option<Box<EnvironmentGuard>>,
    team: team::Team,
    dump_symbols: team::diagnostics::Symbols,
    packets: Packets,
    inline_data: Vec<usize>,
    environment_writable: bool,
    directory_writable: bool,
    directory_removal: bool,
    directory_creation: bool,
    file_output: bool,
    file_management: bool,
    subprocesses: bool,
    native_libraries: bool,
    network: bool,
    compiler_id: u64,
    inputs: files::Inputs,
}

enum LiteralNode<'a> {
    Pair(&'a [u64]),
    Vector(&'a [u64]),
    Bits(usize, &'a [u64]),
}

fn literal_size(descriptor: u64) -> Result<usize, LoadError> {
    let len = descriptor as u32 as usize;
    match descriptor >> 32 {
        0 if len == 0 => Ok(2),
        0 if len < u32::MAX as usize => Ok(len - 1),
        1 if len <= (u32::MAX - 2) as usize => Ok(len.div_ceil(64)),
        _ => Err(LoadError::Bounds),
    }
}

// Decode the private preview stream before sizing the nursery. A zero
// descriptor reserves a cons. Ordinary vectors encode length + 1.
// A high word of one marks packed data with the bit count in the low word.
fn literal_nodes(mut graph: &[u64]) -> Result<Vec<LiteralNode<'_>>, LoadError> {
    let mut nodes = Vec::new();
    while let Some((&descriptor, rest)) = graph.split_first() {
        let len = descriptor as u32 as usize;
        let size = literal_size(descriptor)?;
        let (words, remaining) = rest.split_at_checked(size).ok_or(LoadError::Format)?;
        nodes.push(if descriptor == 0 {
            LiteralNode::Pair(words)
        } else if descriptor >> 32 == 0 {
            LiteralNode::Vector(words)
        } else {
            if !len.is_multiple_of(64) && words[size - 1] >> (len % 64) != 0 {
                return Err(LoadError::Format);
            }
            LiteralNode::Bits(len, words)
        });
        graph = remaining;
    }
    Ok(nodes)
}

#[derive(Clone, Copy)]
enum LinkMode<'a> {
    Live,
    Helper(Option<helpers::Run<'a>>),
    // The writer has verified and checked all fixed displacements,
    // including the relative addresses of the writable counter records.
    PreparedHelper,
    Unit,
    // The unpublished compiler window owns the span up to end.
    Packed { end: usize, originals: Option<usize>, mapped: bool },
}

enum InitialHeap {
    Program,
    Compiler,
    RestoringCompiler { nodes: usize, pairs: usize },
}

impl Window {
    pub fn reserve(slots: usize) -> Result<Self, LoadError> {
        Self::with_symbols(slots, 0)
    }

    pub fn with_symbols(slots: usize, symbols: usize) -> Result<Self, LoadError> {
        Self::with_literals(slots, symbols, &[], 0, &[], 0, InitialHeap::Program)
    }

    fn with_literals(
        slots: usize,
        symbols: usize,
        strings: &[&str],
        root_count: usize,
        graph: &[u64],
        pool_capacity: usize,
        heap: InitialHeap,
    ) -> Result<Self, LoadError> {
        let nodes = literal_nodes(graph)?;
        let (count, pairs) = match heap {
            InitialHeap::RestoringCompiler { nodes, pairs } => (nodes, pairs),
            _ => (nodes.len(), nodes.iter().filter(|n| matches!(n, LiteralNode::Pair(_))).count()),
        };
        if root_count > count || (root_count == 0 && count != 0) {
            return Err(LoadError::Bounds);
        }
        let size = slots
            .checked_add(symbols)
            .and_then(|n| n.checked_add(strings.len().max(pool_capacity)))
            .and_then(|n| n.checked_add(root_count.max(pool_capacity)))
            .ok_or(LoadError::Bounds)?
            .checked_mul(size_of::<AtomicUsize>())
            .and_then(|n| n.checked_next_multiple_of(protection_granule()))
            .filter(|&n| n > 0 && n < WINDOW)
            .ok_or(LoadError::Bounds)?;
        let strings = strings
            .iter()
            .map(|s| PackedString::literal(s).ok_or(LoadError::Bounds))
            .collect::<Result<Vec<_>, _>>()?;
        // No requested address or fixed mapping. The window owns this whole range.
        let p = unsafe { mmap(std::ptr::null_mut(), WINDOW, NONE, CODE_WINDOW, -1, 0) };
        if p.addr() == usize::MAX {
            return Err(LoadError::Memory);
        }
        let Some(base) = NonNull::new(p) else {
            // A successful zero-address mapping cannot back Rust references.
            unsafe { munmap(p, WINDOW) };
            return Err(LoadError::Memory);
        };
        #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
        stack_guard::register_window(base.as_ptr().addr());
        // Layout of the writable part is slots, symbols, strings, moving roots.
        let first = slots + symbols + strings.len().max(pool_capacity);
        let literal_roots = std::ptr::slice_from_raw_parts_mut(
            unsafe { base.as_ptr().cast::<usize>().add(first) },
            root_count,
        );
        // Choose space before constructing literals. Their tagged addresses
        // cannot be invalidated by resizing the nursery after linking.
        let cells = 4096 + pool_capacity + pairs;
        let conses = if !matches!(heap, InitialHeap::Program) {
            ConsSpace::compiler(cells)
        } else {
            ConsSpace::program(cells)
        };
        let mut window = Self {
            helpers: None,
            identity: Default::default(),
            epochs: (0..slots).map(|_| std::cell::Cell::new(0)).collect(),
            literal_roots,
            pool_capacity,
            base,
            next: size,
            slots,
            bodies: Vec::new(),
            pages: Default::default(),
            #[cfg(target_os = "linux")]
            jit: Default::default(),
            perf_labels: Default::default(),
            profiles: Default::default(),
            closure_bindings: Default::default(),
            dependents: Default::default(),
            strings,
            text_state: text::TextState::default(),
            keyword_adoption: AtomicUsize::new(0),
            globals: (0..symbols)
                .map(|_| AtomicUsize::new(MARKER_TAG as usize))
                .collect(),
            writers: Vec::new(),
            symbols: Symbol::table(symbols, !matches!(heap, InitialHeap::Program)),
            plists: (0..=symbols).map(|_| AtomicUsize::new(conses.nil())).collect(),
            conses,
            numbers: Numbers::default(),
            last_deopts: 0,
            fp_traps: 0x0d,
            team: team::Team::default(),
            dump_symbols: Default::default(),
            packets: Packets::default(),
            inline_data: Vec::new(),
            protection_batch: None,
            helper_counters: 0..0,
            helper_text: None,
            helper_tail: 0..0,
            environment_writable: false,
            before_env_write: None,
            directory_writable: false,
            directory_removal: false,
            directory_creation: false,
            file_output: false,
            file_management: false,
            subprocesses: false,
            native_libraries: false,
            network: false,
            compiler_id: 0,
            inputs: Default::default(),
        };
        window.protect(0, size, RW)?;
        // Pinned literal roots follow the binding slots on RW pages.
        let roots = (0..symbols)
            .map(|i| window.symbol(i).unwrap())
            .chain(window.strings.iter().map(PackedString::tagged));
        for (index, value) in roots.enumerate() {
            unsafe {
                window
                    .base
                    .as_ptr()
                    .cast::<usize>()
                    .add(slots + index)
                    .write(value)
            };
        }
        // A restoring compiler gets all its moving roots from the saved
        // heap before its first call. Keep the same nursery and root table.
        if !matches!(heap, InitialHeap::RestoringCompiler { .. }) {
            window.install_literals(&nodes, 0)?;
        }
        Ok(window)
    }

    fn install_literals(
        &mut self,
        nodes: &[LiteralNode<'_>],
        start: usize,
    ) -> Result<(), LoadError> {
        // Reserve every address before following even one edge. No
        // collection or publication can occur while the graph is partial.
        let mut addresses = Vec::with_capacity(nodes.len());
        for node in nodes {
            let address = match node {
                LiteralNode::Pair(_) => self.conses.cons(0, 0),
                LiteralNode::Vector(edges) => self.conses.vector(edges.len(), 0),
                LiteralNode::Bits(len, words) => self.conses.objects.literal_bits(*len, words),
            };
            addresses.push(address.ok_or(LoadError::Memory)?);
        }
        for (&address, node) in addresses.iter().zip(nodes) {
            let edges = match node {
                LiteralNode::Pair(edges) | LiteralNode::Vector(edges) => *edges,
                LiteralNode::Bits(..) => continue,
            };
            for (i, &edge) in edges.iter().enumerate() {
                let index = (edge >> 4) as usize;
                let value = if edge & 1 == 0 {
                    edge as usize
                } else {
                    match (edge as u32) & TAG_MASK {
                        EDGE_NIL if index == 0 => self.conses.nil(),
                        EDGE_NODE => *addresses.get(index).ok_or(LoadError::Bounds)?,
                        EDGE_SYMBOL => self.symbol(index).ok_or(LoadError::Bounds)?,
                        EDGE_STRING => self.strings.get(index).ok_or(LoadError::Bounds)?.tagged(),
                        CHARACTER_TAG
                            if u32::try_from(index).ok().and_then(char::from_u32).is_some() =>
                        {
                            edge as usize
                        }
                        _ => return Err(LoadError::Format),
                    }
                };
                let stored = if matches!(node, LiteralNode::Pair(_)) {
                    self.conses.store(address, i == 1, value)
                } else {
                    self.conses.store_element(address, i, value)
                };
                if !stored {
                    return Err(LoadError::Bounds);
                }
            }
        }
        // This prefix was bounds checked before reserving the RW table.
        let roots = &mut unsafe { &mut *self.literal_roots }[start..];
        roots.copy_from_slice(&addresses[..roots.len()]);
        Ok(())
    }

    /// Reserve stable PC-relative slots for a single-mutator interactive image.
    pub fn interactive() -> Result<Self, LoadError> {
        Self::with_literals(16384, 16384, &[], 0, &[], 16384, InitialHeap::Program)
    }

    /// Install a trusted T1 batch between invocations. Existing closures retain
    /// their bodies and all named callers see the newly published bindings.
    pub fn extend_interactive(
        &mut self,
        objects: Vec<Verified<'_>>,
        strings: &[&str],
        root_count: usize,
        graph: &[u64],
    ) -> Result<Vec<usize>, LoadError> {
        let nodes = literal_nodes(graph)?;
        let start = self.literal_roots.len();
        if self.pool_capacity == 0
            || strings.len() > self.pool_capacity
            || strings.len() < self.strings.len()
            || root_count > self.pool_capacity
            || root_count
                .checked_sub(start)
                .is_none_or(|n| n > nodes.len())
        {
            return Err(LoadError::Bounds);
        }
        for (i, text) in strings.iter().enumerate().skip(self.strings.len()) {
            let string = PackedString::literal(text).ok_or(LoadError::Bounds)?;
            // The RW prefix reserves pool_capacity words before the moving roots.
            unsafe {
                self.base
                    .as_ptr()
                    .cast::<usize>()
                    .add(self.slots + self.symbols.len() + i)
                    .write(string.tagged())
            };
            self.strings.push(string);
        }
        self.literal_roots =
            std::ptr::slice_from_raw_parts_mut(self.literal_roots.cast::<usize>(), root_count);
        if let Err(error) = self.install_literals(&nodes, start) {
            self.literal_roots =
                std::ptr::slice_from_raw_parts_mut(self.literal_roots.cast::<usize>(), start);
            return Err(error);
        }
        let slots = objects
            .iter()
            .map(|obj| {
                let slot = obj
                    .metadata
                    .definition
                    .checked_sub(1)
                    .ok_or(LoadError::Format)?;
                self.slot(slot)?;
                Ok(slot)
            })
            .collect::<Result<Vec<_>, LoadError>>()?;
        let mut ids = Vec::new();
        for obj in objects {
            for (_, dest) in &obj.patches {
                if let Destination::Slot(i) = dest
                    && self.slot(*i)?.load(Ordering::Acquire) == 0
                    && !slots.contains(i)
                {
                    return Err(LoadError::Undefined(*i));
                }
            }
            ids.push(self.install_body(obj, None, &[], LinkMode::Unit, 0)?);
        }
        #[cfg(target_family = "wasm")]
        self.install_module()?;
        for (slot, &id) in slots.into_iter().zip(&ids) {
            self.bind(slot, id)?;
        }
        Ok(ids)
    }

    fn symbol_offset(&self, index: u32) -> Result<usize, LoadError> {
        self.symbols.get(index as usize).ok_or(LoadError::Bounds)?;
        Ok((self.slots + index as usize) * size_of::<usize>())
    }

    /// Link an interned name once, before executing the unit. Symbol
    /// indices come from the compiler's identity table, never display text.
    pub fn link_symbol(&mut self, index: usize, slot: u32) -> Result<(), LoadError> {
        self.link_function(index, slot, false)
    }

    /// SETF names have independent slots. Allocate the side table only
    /// for windows with writers and leave the fast symbol call unchanged.
    pub fn link_function(
        &mut self,
        index: usize,
        slot: u32,
        writer: bool,
    ) -> Result<(), LoadError> {
        let address = std::ptr::from_ref(self.slot(slot)?).expose_provenance();
        let symbol = self.symbols.get_mut(index).ok_or(LoadError::Bounds)?;
        let link = if writer {
            if self.writers.len() <= index {
                self.writers.resize(index + 1, 0);
            }
            &mut self.writers[index]
        } else {
            symbol.linkage.get_mut()
        };
        if *link != 0 && *link != address {
            return Err(LoadError::Format);
        }
        *link = address;
        Ok(())
    }

    pub fn symbol(&self, index: usize) -> Option<usize> {
        self.symbols
            .get(index)
            .map(|symbol| std::ptr::from_ref(symbol).expose_provenance() | HEAP_TAG as usize)
    }

    pub fn global_string(&self, index: usize) -> Option<String> {
        self.string_value(self.globals.get(index)?.load(Ordering::Acquire))
    }

    pub fn dynamic_symbol_text(&self, value: usize) -> Option<String> {
        text::symbol_text(&self.conses, value, true, |v| self.string_value(v))
    }

    pub fn string_value(&self, value: usize) -> Option<String> {
        self.strings
            .iter()
            .find(|s| s.tagged() == value)
            .map(PackedString::text)
            .or_else(|| self.conses.string_value(value))
    }

    /// Build a rooted bootstrap special from the compiler's symbol pool.
    pub fn initialize_symbol_list(
        &mut self,
        index: usize,
        items: &[usize],
    ) -> Result<(), LoadError> {
        let mut list = self.conses.nil();
        for &item in items.iter().rev() {
            let key = self.symbol(item).ok_or(LoadError::Bounds)?;
            list = self.conses.cons(key, list).ok_or(LoadError::Memory)?;
        }
        self.globals
            .get(index)
            .ok_or(LoadError::Bounds)?
            .store(list, Ordering::Release);
        Ok(())
    }

    /// Install helper bodies, at most TEXT_BOUND bytes of text, without
    /// changing page protection for each, until `end_protection_batch`.
    /// Nothing may run code installed meanwhile.
    pub(super) fn begin_protection_batch(&mut self, text_bound: usize) -> Result<(), LoadError> {
        let granule = protection_granule();
        debug_assert!(self.next.is_multiple_of(granule));
        let data_begin = self
            .next
            .checked_add(text_bound)
            .and_then(|n| n.checked_next_multiple_of(granule))
            .filter(|&n| n < WINDOW)
            .ok_or(LoadError::Memory)?;
        self.protection_batch = Some(ProtectionBatch {
            mapped: false,
            sites: Vec::new(),
            text_writable_end: self.next,
            data_begin,
            data_next: data_begin,
            data_writable_end: data_begin,
            executable: Vec::new(),
        });
        Ok(())
    }

    /// Make the batch's text executable, a run of adjacent bodies at a
    /// time, and return the unused writable tails to no access. Later
    /// bodies go after the counter area.
    pub(super) fn end_protection_batch(&mut self) -> Result<(), LoadError> {
        let Some(batch) = self.protection_batch.take() else { return Ok(()) };
        let granule = protection_granule();
        if !batch.sites.is_empty() {
            let count = batch.sites.len();
            if !self.profiles.is_empty() {
                return Err(LoadError::Format);
            }
            self.profiles = batch.sites.into_iter().collect();
            if self.profiles.len() != count {
                return Err(LoadError::Fixup);
            }
        }
        let mut runs: Vec<(usize, usize)> = Vec::new();
        for (start, size) in batch.executable {
            match runs.last_mut() {
                Some((_, end)) if *end == start => *end = start + size,
                _ => runs.push((start, start + size)),
            }
        }
        for (start, end) in runs {
            let (from, to) = (start / granule * granule, end.next_multiple_of(granule));
            self.protect(from, to - from, RX)?;
        }
        let text_end = self.next.next_multiple_of(granule);
        if batch.text_writable_end > text_end {
            self.protect(text_end, batch.text_writable_end - text_end, NONE)?;
        }
        let data_end = batch.data_next.next_multiple_of(granule);
        if batch.data_writable_end > data_end {
            self.protect(data_end, batch.data_writable_end - data_end, NONE)?;
        }
        self.next = data_end;
        #[cfg(target_family = "wasm")]
        self.install_module()?;
        Ok(())
    }

    /// Make a new body's pages writable.
    fn open_body(&mut self, start: usize, size: usize) -> Result<(), LoadError> {
        let Some(batch) = self.protection_batch.as_mut() else {
            return self.protect(start, size, RW);
        };
        let (text, limit) = (&mut batch.text_writable_end, batch.data_begin);
        Self::extend_writable(self.base, text, start, size, limit)
    }

    /// Make a batched body's packed text and its counters writable.
    fn open_batched(&mut self, text: usize, n: usize, data: usize, size: usize) -> Result<(), LoadError> {
        let batch = self.protection_batch.as_mut().ok_or(LoadError::Format)?;
        if text + n > batch.data_begin {
            return Err(LoadError::Memory);
        }
        if !batch.mapped {
            Self::extend_writable(self.base, &mut batch.text_writable_end, text, n, batch.data_begin)?;
        }
        Self::extend_writable(self.base, &mut batch.data_writable_end, data, size, WINDOW)
    }

    fn extend_writable(base: NonNull<u8>, writable_end: &mut usize, start: usize, size: usize, limit: usize) -> Result<(), LoadError> {
        let granule = protection_granule();
        let end = start + size;
        if end > *writable_end {
            let from = (*writable_end).max(start / granule * granule);
            let to = end.next_multiple_of(granule).max(*writable_end + BATCH_STEP).min(limit);
            if to < end {
                return Err(LoadError::Memory);
            }
            if unsafe { mprotect(base.as_ptr().add(from), to - from, RW) } != 0 {
                return Err(LoadError::Memory);
            }
            *writable_end = to;
        }
        Ok(())
    }

    /// Make a new body's text executable, now or when the batch ends.
    fn seal_body(&mut self, start: usize, size: usize) -> Result<(), LoadError> {
        match self.protection_batch.as_mut() {
            Some(batch) => {
                batch.executable.push((start, size));
                Ok(())
            }
            None => self.protect(start, size, RX),
        }
    }

    /// Write TEXT at START, in the unused end of a sealed page that other
    /// threads may be running. Seal a private copy of the page with TEXT
    /// added and move it over the original. The kernel replaces a mapping
    /// atomically, so no page is ever both writable and executable and the
    /// bodies already there stay valid throughout.
    #[cfg(all(target_os = "linux", target_arch = "powerpc64"))]
    fn append_text(&self, start: usize, text: &[u8]) -> Result<(), LoadError> {
        let granule = protection_granule();
        let page = start / granule * granule;
        assert!(start + text.len() <= page + granule && page + granule <= WINDOW);
        // SAFETY: helper_tail lies in one readable page of this window that
        // no one writes. The copy is private until mremap moves it.
        unsafe {
            let target = self.base.as_ptr().add(page);
            let copy = mmap(std::ptr::null_mut(), granule, RW, PRIVATE_ANONYMOUS, -1, 0);
            if copy.addr() == usize::MAX {
                return Err(LoadError::Memory);
            }
            copy.copy_from_nonoverlapping(target, granule);
            copy.add(start - page).copy_from_nonoverlapping(text.as_ptr(), text.len());
            sync_text(copy, copy.add(granule));
            let flags = libc::MREMAP_MAYMOVE | libc::MREMAP_FIXED;
            if mprotect(copy, granule, RX) != 0
                || libc::mremap(copy.cast(), granule, granule, flags, target) == libc::MAP_FAILED
            {
                munmap(copy, granule);
                return Err(LoadError::Memory);
            }
        }
        Ok(())
    }

    #[cfg(not(all(target_os = "linux", target_arch = "powerpc64")))]
    fn append_text(&self, _start: usize, _text: &[u8]) -> Result<(), LoadError> {
        Err(LoadError::Format)
    }

    fn protect(&self, start: usize, size: usize, prot: i32) -> Result<(), LoadError> {
        // Private callers supply page-aligned, disjoint subranges.
        assert!(start <= WINDOW && size <= WINDOW - start);
        debug_assert!(start.is_multiple_of(protection_granule()));
        debug_assert!(size.is_multiple_of(protection_granule()));
        if unsafe { mprotect(self.base.as_ptr().add(start), size, prot) } != 0 {
            return Err(LoadError::Memory);
        }
        Ok(())
    }

    fn slot(&self, index: u32) -> Result<&AtomicUsize, LoadError> {
        if index as usize >= self.slots {
            return Err(LoadError::Bounds);
        }
        // The aligned RW prefix is zero-initialized and only accessed atomically.
        Ok(unsafe { &*self.base.as_ptr().cast::<AtomicUsize>().add(index as usize) })
    }

    pub fn install(&mut self, obj: Verified<'_>) -> Result<usize, LoadError> {
        self.install_body(obj, None, &[], LinkMode::Live, 0)
    }

    pub fn install_specialized(
        &mut self,
        obj: Verified<'_>,
        baseline: usize,
        observed: &[usize],
    ) -> Result<usize, LoadError> {
        self.install_at_offset(obj, Some(baseline), observed, 0)
    }

    /// Control entry placement for paired code layout experiments. Padding
    /// precedes the entry and is never executed or part of the PC maps.
    pub fn install_at_offset(
        &mut self,
        obj: Verified<'_>,
        baseline: Option<usize>,
        observed: &[usize],
        offset: usize,
    ) -> Result<usize, LoadError> {
        if offset >= PAGE {
            return Err(LoadError::Bounds);
        }
        let Some(baseline) = baseline else {
            if !observed.is_empty() {
                return Err(LoadError::Fixup);
            }
            return self.install_body(obj, None, &[], LinkMode::Live, offset);
        };
        let old = self.bodies.get(baseline).ok_or(LoadError::Bounds)?;
        let a = &old.metadata;
        let b = &obj.metadata;
        if old.specialized
            || a.definition != b.definition
            || a.revision != b.revision
            || a.arity != b.arity
            || a.rest_start != b.rest_start
        {
            return Err(LoadError::Resume);
        }
        // Independent frames can have different spill extents. Check each
        // transfer separately so a resizing exit cannot excuse a legacy
        // jump elsewhere in the same body that retains SP.
        for entry in &b.osr_entries {
            if !a.osr_sources.iter().any(|s| {
                s.operation == entry.operation && s.homes == entry.homes && s.depth == entry.depth
            }) {
                return Err(LoadError::Resume);
            }
        }
        for (_, dest) in &obj.patches {
            let extent = match dest {
                Destination::Inline(t) if t.base == 0 => t.homes * WORD,
                Destination::Resume(_, _, Some(bytes)) => *bytes,
                Destination::Resume(_, _, None) => {
                    if a.frame.size != b.frame.size {
                        return Err(LoadError::Resume);
                    }
                    b.frame.tagged_end
                }
                _ => continue,
            };
            if extent != a.frame.tagged_end {
                return Err(LoadError::Resume);
            }
        }
        self.install_body(obj, Some(baseline), observed, LinkMode::Live, offset)
    }

    /// Link a whole compilation unit in a private window. Every slot has
    /// exactly one definition, so forward and recursive references are safe
    /// to relocate. A failed installation drops the entire unpublished unit.
    pub fn link_unit(
        objects: Vec<Verified<'_>>,
        symbols: usize,
        strings: &[&str],
    ) -> Result<Self, LoadError> {
        Self::link_with_graph(objects, symbols, strings, 0, &[])
    }

    pub fn link_with_graph(
        objects: Vec<Verified<'_>>,
        symbols: usize,
        strings: &[&str],
        root_count: usize,
        graph: &[u64],
    ) -> Result<Self, LoadError> {
        Self::link_graph(objects, symbols, strings, root_count, graph, false)
    }

    /// Link a compiler image with space for transient IR and native output.
    pub fn link_compiler(
        objects: Vec<Verified<'_>>,
        symbols: usize,
        strings: &[&str],
        root_count: usize,
        graph: &[u64],
    ) -> Result<Self, LoadError> {
        Self::link_graph(objects, symbols, strings, root_count, graph, true)
    }

    // Packed guards compare a slot with the original callable identity.
    // These addresses are process-local even when the text is shareable.
    fn seal_originals(&self, start: usize, count: usize) -> Result<(), LoadError> {
        for id in 0..count {
            let identity = self.callable(id)?;
            // SAFETY: this private table has one aligned word per body.
            unsafe { self.base.as_ptr().add(start).cast::<usize>().add(id).write(identity) };
        }
        self.protect(start, (count * size_of::<usize>()).next_multiple_of(protection_granule()), RO)
    }

    fn link_graph(
        objects: Vec<Verified<'_>>,
        symbols: usize,
        strings: &[&str],
        root_count: usize,
        graph: &[u64],
        compiler: bool,
    ) -> Result<Self, LoadError> {
        if objects.is_empty() {
            return Err(LoadError::Format);
        }
        let mut w = Self::with_literals(
            objects.len(),
            symbols,
            strings,
            root_count,
            graph,
            0,
            if compiler { InitialHeap::Compiler } else { InitialHeap::Program },
        )?;
        let granule = protection_granule();
        // Pack each uninterrupted run in this unpublished unit. Instrumented
        // bodies keep their own text and writable counter pages in slot order.
        // One 64 KiB page per function can exhaust the code window
        // before the compiler has finished loading on Power and Arm.
        let pack = compiler && (cfg!(target_arch = "x86_64") || granule > PAGE);
        // Prebuilt callers may guard a later definition. Reserve one
        // immutable identity table for the entire unpublished image.
        let originals = if pack && objects.iter().any(|obj| obj.guard_definitions().next().is_some()) {
            for def in objects.iter().flat_map(|obj| obj.guard_definitions()) {
                let index = def.checked_sub(1).ok_or(LoadError::Fixup)? as usize;
                if objects.get(index).ok_or(LoadError::Fixup)?.metadata.revision != 1 {
                    return Err(LoadError::Fixup);
                }
            }
            let start = w.next;
            let bytes = (objects.len() * size_of::<usize>()).next_multiple_of(granule);
            if bytes > WINDOW - start {
                return Err(LoadError::Memory);
            }
            w.protect(start, bytes, RW)?;
            w.next += bytes;
            Some(start)
        } else {
            None
        };
        let mut pending = objects.into_iter();
        let mut slot = 0;
        while !pending.as_slice().is_empty() {
            let first = w.next;
            let mut end = first;
            let mut count = 0;
            if pack {
                for obj in pending.as_slice() {
                    if obj
                        .patches
                        .iter()
                        .any(|(_, d)| matches!(d, Destination::Profile { .. }))
                    {
                        break;
                    }
                    end = end
                        .checked_add(obj.text.len().next_multiple_of(16))
                        .filter(|&end| end <= WINDOW)
                        .ok_or(LoadError::Memory)?;
                    count += 1;
                }
            }
            let mode = if count == 0 {
                count = 1;
                LinkMode::Unit
            } else {
                end = end.next_multiple_of(granule);
                w.protect(first, end - first, RW)?;
                LinkMode::Packed { end, originals, mapped: false }
            };
            for obj in pending.by_ref().take(count) {
                if obj.metadata.definition as usize != slot + 1 {
                    return Err(LoadError::Format);
                }
                let id = w.install_body(obj, None, &[], mode, 0)?;
                w.bind(slot as u32, id)?;
                slot += 1;
            }
            if let LinkMode::Packed { end, .. } = mode {
                w.protect(first, end - first, RX)?;
                w.next = end;
            }
        }
        if let Some(start) = originals {
            w.seal_originals(start, slot)?;
        }
        #[cfg(target_family = "wasm")]
        w.install_module()?;
        Ok(w)
    }

    fn install_body(
        &mut self,
        obj: Verified<'_>,
        baseline: Option<usize>,
        observed: &[usize],
        mode: LinkMode<'_>,
        offset: usize,
    ) -> Result<usize, LoadError> {
        // Install only text verified for the host instruction set.
        if host_target() != Some(obj.target) {
            return Err(LoadError::Format);
        }
        if !obj.metadata.osr_entries.is_empty() && baseline.is_none() {
            return Err(LoadError::Resume);
        }
        let granule = protection_granule();
        // A batched helper packs its text and keeps its counters apart.
        // Any other body during a batch starts on a page of its own.
        let helper = matches!(mode, LinkMode::Helper(_) | LinkMode::PreparedHelper);
        let batched = self.protection_batch.is_some() && helper && offset == 0;
        if self.protection_batch.is_some() && !batched {
            self.next = self.next.next_multiple_of(granule);
        }
        let run = match mode {
            LinkMode::Helper(run) if !batched && baseline.is_none() => run,
            _ => None,
        };
        let candidate = self
            .helper_text
            .take()
            .filter(|(range, len)| run.is_some() && *len == obj.text.len() && range.len() >= *len);
        let staged = candidate.is_some();
        let pad =
            if !batched && helper && offset == 0 && !run.is_some_and(|r| r.follows(obj.text.len()))
            {
                entry_padding(obj.text.len(), self.bodies.len())
            } else {
                offset
            };
        let packed = matches!(mode, LinkMode::Packed { .. });
        // Each live helper would otherwise take a page of text. With 64 KiB
        // pages a session runs out of window after about 28,000 bodies.
        let appends = cfg!(all(target_os = "linux", target_arch = "powerpc64"))
            && helper
            && offset == 0
            && self.protection_batch.is_none();
        let appended = appends && !obj.text.is_empty() && obj.text.len() <= self.helper_tail.len();
        // Bytes of new text pages.
        let n = if appended {
            0
        } else {
            (pad + obj.text.len()).next_multiple_of(if packed || batched { 16 } else { granule })
        };
        let revocable = obj
            .patches
            .iter()
            .any(|(_, d)| matches!(d, Destination::ReturnBarrier(_)));
        if revocable && baseline.is_none() {
            return Err(LoadError::Resume);
        }
        let mut dependencies = std::collections::BTreeSet::new();
        // Helper guards are already patched into the code by the owner.
        // Their observed children need recovery targets but no data page.
        let expected = if helper {
            &[][..]
        } else {
            observed
        };
        let guard_bytes = expected
            .len()
            .checked_add(usize::from(revocable))
            .ok_or(LoadError::Bounds)?
            .checked_mul(8)
            .and_then(|n| n.checked_next_multiple_of(granule))
            .ok_or(LoadError::Bounds)?;
        let independent = cfg!(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))
            && helper && self.protection_batch.is_none() && !staged && n != 0
            && !run.is_some_and(|r| r.follows(obj.text.len()));
        let shape = helpers::trace::Shape {
            text: n,
            guards: guard_bytes,
            counters: obj.patches.iter().filter(|(_, d)| matches!(d, Destination::Profile { .. })).count(),
        };
        let recycled = if independent { self.pages.find(shape) } else { None };
        let (id, page) = recycled.map_or((self.bodies.len(), self.next), |(id, page, _)| (id, page));
        let pad = if recycled.is_some() {
            entry_padding(obj.text.len(), id)
        } else {
            pad
        };
        let start = if appended {
            self.helper_tail.start
        } else {
            candidate.as_ref().map_or(page + pad, |(r, _)| r.start)
        };
        if n > WINDOW - page || guard_bytes > WINDOW - page - n {
            return Err(LoadError::Memory);
        }
        let guards = expected
            .iter()
            .map(|&id| self.callable(id))
            .collect::<Result<Vec<_>, _>>()?;
        // Independent helper compilations may reuse an object definition
        // number. Keep the object metadata intact. Give the immutable
        // callable the same arena index as its heat, in a disjoint space
        // from primary definitions. Closure copies inherit this token.
        let profile_definition = if helper {
            u32::try_from(id + 1).map_err(|_| LoadError::Bounds)?
        } else {
            obj.metadata.definition
        };
        let callable_definition = if cfg!(any(target_arch = "x86_64", target_arch = "aarch64")) {
            if profile_definition & HELPER_DEFINITION_BIT != 0 {
                return Err(LoadError::Bounds);
            }
            if helper {
                profile_definition | HELPER_DEFINITION_BIT
            } else {
                profile_definition
            }
        } else {
            obj.metadata.definition
        };
        let mut new_sites = Vec::new();
        let batched = batched && guard_bytes == 0;
        if self.protection_batch.is_some() && !batched && !page.is_multiple_of(granule) {
            return Err(LoadError::Bounds);
        }
        // Live helpers must seal text before returning a callable. Keep
        // adjacent text pages together by packing counters into the unused
        // tail of an earlier RW page. Never split a body's counters.
        let live_helper = cfg!(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "powerpc64")))
            && helper
            && self.protection_batch.is_none();
        let stride = size_of::<profile::Counts>();
        let reuse = live_helper
            && !self.helper_counters.is_empty()
            && obj
                .patches
                .iter()
                .filter(|(_, dest)| matches!(dest, Destination::Profile { .. }))
                .count()
                <= self.helper_counters.len() / stride;
        let data_start = match (recycled, &self.protection_batch) {
            (Some((_, _, data)), _) => data,
            (_, None) if reuse => self.helper_counters.start,
            (_, Some(batch)) if batched => batch.data_next,
            _ => page + n + guard_bytes,
        };
        let mapped = matches!(mode, LinkMode::Packed { mapped: true, .. })
            || batched && self.protection_batch.as_ref().is_some_and(|b| b.mapped);
        let mut text = if mapped {
            std::borrow::Cow::Borrowed(obj.text)
        } else {
            std::borrow::Cow::Owned(obj.text.to_vec())
        };
        let mut guard_slots = Vec::new();
        let mut next_arity = None;
        let mut staging = 0;
        for &(pos, ref to) in &obj.patches {
            let target = match *to {
                Destination::Profile { kind, operation } => {
                    let site = profile::Site {
                        definition: profile_definition,
                        revision: obj.metadata.revision,
                        operation,
                        kind,
                    };
                    if matches!(mode, LinkMode::PreparedHelper) {
                        Self::fresh_profile_offset(site, data_start, &mut new_sites)?
                    } else {
                        self.profile_offset(site, data_start, &mut new_sites)?
                    }
                }
                Destination::Local(off) => start + off as usize,
                Destination::Inline(ref t) => {
                    // A helper child is identified by its arena version.
                    // The root still uses the compilation unit's definition.
                    let matches_target = |body: &Body| {
                        if t.base != 0 && helper {
                            body.callable.version
                                == (u64::from(t.definition) << 32 | u64::from(t.revision))
                        } else {
                            body.metadata.definition == t.definition
                                && body.metadata.revision == t.revision
                        }
                    };
                    let id = if t.base == 0 {
                        baseline.ok_or(LoadError::Resume)?
                    } else {
                        if next_arity.take() != Some(t.arity) {
                            return Err(LoadError::Resume);
                        }
                        *observed
                            .iter()
                            .find(|&&id| matches_target(&self.bodies[id]))
                            .ok_or(LoadError::Resume)?
                    };
                    let body = &self.bodies[id];
                    let m = &body.metadata;
                    if body.specialized
                        || !matches_target(body)
                        || m.frame.tagged_end != t.homes * WORD
                        || m.arity != (t.arity..=t.arity)
                        || m.rest_start.is_some()
                    {
                        return Err(LoadError::Resume);
                    }
                    let phase = if t.descend {
                        Phase::AfterCall
                    } else {
                        Phase::Before
                    };
                    let label = m
                        .resume_points()
                        .find(|r| r.operation == t.operation && r.phase == phase)
                        .ok_or(LoadError::Resume)?;
                    if label.primary_register.is_some()
                        || (label.live_results && !t.descend)
                        || label.packet != t.packet
                        || label.direct_bind != t.direct_bind
                    {
                        return Err(LoadError::Resume);
                    }
                    staging = staging.max(t.total as usize);
                    let pc = if t.descend {
                        let (pc, arity) = label.direct_call.ok_or(LoadError::Resume)?;
                        next_arity = Some(arity);
                        pc
                    } else {
                        label.pc
                    };
                    body.start + pc as usize
                }
                Destination::ReturnBarrier(_) => page + n + expected.len() * 8,
                Destination::Resume(op, phase, _) => {
                    let body = &self.bodies[baseline.ok_or(LoadError::Resume)?];
                    let label = body
                        .metadata
                        .resume_points()
                        .find(|r| r.operation == op && r.phase == phase)
                        .ok_or(LoadError::Resume)?;
                    let mut pc = label.pc;
                    if phase == Phase::AfterCall {
                        let source = obj
                            .metadata
                            .resume_points()
                            .find(|r| r.operation == op && r.phase == phase)
                            .ok_or(LoadError::Resume)?;
                        if source.primary_register.is_some()
                            || label.primary_register.is_some()
                            || label.live_results
                        {
                            return Err(LoadError::Resume);
                        }
                        if source.live_results {
                            // Raw ABI results are still live. Skip only
                            // the verified T1 saved-packet recovery load.
                            if !label.direct_bind {
                                return Err(LoadError::Resume);
                            }
                            pc += 25;
                        } else if source.packet != label.packet {
                            return Err(LoadError::Resume);
                        }
                    }
                    body.start + pc as usize
                }
                Destination::Expected(def, slot) if packed => {
                    let LinkMode::Packed { originals: Some(start), .. } = mode else {
                        return Err(LoadError::Fixup);
                    };
                    if def.checked_sub(1) != Some(slot) || slot as usize >= self.slots {
                        return Err(LoadError::Fixup);
                    }
                    start + slot as usize * size_of::<usize>()
                }
                Destination::Expected(def, slot) => {
                    let i = expected
                        .iter()
                        .position(|&id| {
                            let m = &self.bodies[id].metadata;
                            m.definition == def && m.revision == 1
                        })
                        .ok_or(LoadError::Fixup)?;
                    guard_slots.push((slot, Some(expected[i])));
                    page + n + i * 8
                }
                Destination::Literal(i) => {
                    if i as usize >= self.literal_roots.len() {
                        return Err(LoadError::Bounds);
                    }
                    (self.slots
                        + self.symbols.len()
                        + self.strings.len().max(self.pool_capacity)
                        + i as usize)
                        * size_of::<usize>()
                }
                Destination::String(i) => {
                    self.strings.get(i as usize).ok_or(LoadError::Bounds)?;
                    (self.slots + self.symbols.len() + i as usize) * size_of::<usize>()
                }
                Destination::Symbol(i) => self.symbol_offset(i)?,
                Destination::Slot(i) => {
                    let slot = self.slot(i)?;
                    if revocable {
                        dependencies.insert(i);
                    }
                    if matches!(mode, LinkMode::Live) && slot.load(Ordering::Acquire) == 0 {
                        return Err(LoadError::Undefined(i));
                    }
                    i as usize * size_of::<AtomicUsize>()
                }
            };
            let p = pos as usize;
            let end = (p + 8).min(text.len());
            if mapped {
                // The writer checked every counter displacement before saving
                // these private helper records. Avoid touching the entire RX
                // section again just to read four bytes from each function.
                if matches!(mode, LinkMode::PreparedHelper) && matches!(to, Destination::Profile { .. }) {
                    continue;
                }
                let mut expected = [0; 8];
                relative_field(start + p, target, &mut expected)?;
                if text[p..p + 4] != expected[..4] {
                    return Err(LoadError::Fixup);
                }
            } else {
                relative_field(start + p, target, &mut text.to_mut()[p..end])?;
            }
        }
        // Recheck the entire image after ordinary slot resolution, object
        // verification and relocation. A changed input, import or profile
        // address discards the suffix and retries on a fresh writable page.
        if staged {
            // SAFETY: Only a successful RX transition sets helper_text.
            // The unpublished range is disjoint from all installed bodies.
            let sealed =
                unsafe { std::slice::from_raw_parts(self.base.as_ptr().add(start), text.len()) };
            if (!reuse && !new_sites.is_empty()) || guard_bytes != 0 || sealed != text.as_ref() {
                return self.install_body(obj, baseline, observed, mode, offset);
            }
        }
        let counter_bytes = new_sites.len() * stride;
        // Only newly opened pages participate in rollback on seal failure.
        let data_size = if recycled.is_some() {
            if new_sites.len() != shape.counters { return Err(LoadError::Bounds); }
            0
        } else if reuse {
            if counter_bytes > self.helper_counters.len() {
                return Err(LoadError::Bounds);
            }
            0
        } else {
            counter_bytes.next_multiple_of(if batched { 16 } else { granule })
        };
        if data_size > WINDOW - data_start {
            return Err(LoadError::Memory);
        }
        // One mutator owns this buffer. It holds tagged data only in
        // a no-poll interval, ending before the first T1 instruction.
        if staging > self.inline_data.len() {
            self.inline_data
                .try_reserve(staging - self.inline_data.len())
                .map_err(|_| LoadError::Memory)?;
            self.inline_data.resize(staging, 0);
        }
        if let LinkMode::Packed { end, .. } = mode {
            if data_start > end || guard_bytes != 0 || data_size != 0 {
                return Err(LoadError::Bounds);
            }
        } else if batched {
            self.open_batched(page, n, data_start, data_size)?;
        } else if !staged && n + guard_bytes + data_size != 0 {
            self.open_body(page, n + guard_bytes + data_size)?;
        }
        // A prepared image installs the entire private counter mapping
        // before it publishes any code. Strict replay initializes each site.
        if !(mapped && matches!(mode, LinkMode::PreparedHelper)) {
            unsafe { self.initialize_profiles(&new_sites) };
        }
        if !guards.is_empty() {
            // The extra page holds pinned expected identities, never executable.
            unsafe {
                self.base
                    .as_ptr()
                    .add(page + n)
                    .cast::<usize>()
                    .copy_from_nonoverlapping(guards.as_ptr(), guards.len());
            }
        }
        let revocation = if revocable {
            // Guard words are naturally aligned and disjoint from identities.
            let ptr = unsafe {
                self.base
                    .add(page + n + expected.len() * 8)
                    .cast::<AtomicUsize>()
            };
            unsafe { ptr.write(AtomicUsize::new(0)) };
            Some((
                ptr,
                self.base.as_ptr().addr() + self.bodies[baseline.unwrap()].start,
            ))
        } else {
            None
        };
        // This unshared range is writable only until the RX transition.
        let entry = unsafe {
            let dest = self.base.as_ptr().add(start);
            if appended {
                self.append_text(start, &text)?;
            } else if !staged && !mapped {
                dest.copy_from_nonoverlapping(text.as_ptr(), text.len());
            }
            // No entry can be observed until after cache maintenance.
            sync_text(dest, dest.add(text.len()));
            dest
        };
        #[cfg(windows)]
        let unwind = windows::FunctionTable::register(self.base, start, obj.text)?;
        let mut remaining = None;
        if let Some((mut range, len)) = candidate {
            range.start += len.next_multiple_of(16);
            if !range.is_empty() {
                remaining = Some((range, len));
            }
        } else if let Some(run) = run
            && pad == 0
            && n == granule
            && guard_bytes == 0
            && !text.is_empty()
            && run.follows(text.len())
        {
            let limit = if reuse {
                self.helper_counters.end
            } else {
                data_start + data_size
            };
            // SAFETY: open_body made this entire private text page RW.
            let buffer = unsafe { std::slice::from_raw_parts_mut(entry, n) };
            let end = run.fill(buffer, page, text.len(), data_start + counter_bytes..limit);
            // Do not seal a partially patched final candidate.
            buffer[end..].fill(0);
            let next = text.len().next_multiple_of(16);
            if end > next {
                remaining = Some((page + next..page + end, text.len()));
            }
        }
        if !staged
            && !packed
            && !appended
            && let Err(e) = self.seal_body(page, n)
        {
            self.protect(page, n + guard_bytes + data_size, NONE)?;
            return Err(e);
        }
        self.helper_text = remaining;
        if appended {
            self.helper_tail.start = (start + text.len()).next_multiple_of(16);
        } else {
            // PC lookups need the bodies in address order, so only the
            // newest body's page can take another.
            let end = (start + text.len()).next_multiple_of(16);
            self.helper_tail = if appends { end..(page + n).max(end) } else { 0..0 };
        }
        let callable = Box::new(Callable {
            header: header(CALLABLE_LAYOUT, 4).unwrap(),
            // The engine assigns a table index once the module is ready.
            entry: AtomicUsize::new(if cfg!(target_family = "wasm") { 0 } else { entry.addr() }),
            environment: 0,
            version: (u64::from(callable_definition) << 32) | u64::from(obj.metadata.revision),
        });
        if recycled.is_some() {
            assert_eq!(self.pages.vacant.get_mut(&shape).unwrap().pop(), Some(id));
        } else if batched {
            self.next = page + n;
            if let Some(batch) = self.protection_batch.as_mut() {
                batch.data_next = data_start + data_size;
            }
        } else if staged || reuse {
            if !staged {
                self.next = page + n + guard_bytes;
            }
            self.helper_counters.start += counter_bytes;
        } else {
            self.next = data_start + data_size;
            if live_helper && counter_bytes != 0 {
                self.helper_counters = data_start + counter_bytes..self.next;
            }
        }
        let entry_site = profile::Site {
            definition: profile_definition,
            revision: obj.metadata.revision,
            operation: 0,
            kind: PROFILE_ENTRY,
        };
        let entry_offset = if matches!(mode, LinkMode::PreparedHelper) {
            let offset = new_sites.iter().find(|(k, _)| *k == entry_site).map(|&(_, v)| v);
            self.protection_batch.as_mut().ok_or(LoadError::Format)?.sites.extend(new_sites);
            offset
        } else {
            self.profiles.extend(new_sites);
            self.profiles.get(&entry_site).copied()
        };
        if independent {
            self.pages.allocations.insert(id, helpers::trace::Allocation {
                shape, page, data: data_start, children: observed.to_vec(),
            });
        }
        for slot in dependencies {
            guard_slots.push((slot, None));
            self.dependents.entry(slot).or_default().push(id);
        }
        let name = baseline.and_then(|id| self.bodies[id].name.clone());
        let counter = entry_offset.map(|offset| unsafe {
            NonNull::new_unchecked(self.base.as_ptr().add(offset).cast())
        });
        let body = Body {
            #[cfg(windows)]
            _unwind: unwind,
            name,
            counter,
            version: publication::Version::new(baseline, guard_slots),
            revocation,
            start,
            len: text.len(),
            specialized: baseline.is_some(),
            precompiled_t2: false,
            osr_baseline: baseline,
            callable,
            metadata: obj.metadata,
        };
        if recycled.is_some() {
            self.dump_symbols.publish(self.base.as_ptr().addr(), &body);
            self.bodies[id] = body;
            #[cfg(target_os = "linux")]
            self.register_replacement(id);
        } else {
            self.push_body(body);
        }
        if let Some(label) = self.bodies[id]
            .name
            .as_ref()
            .or_else(|| baseline.and_then(|original| self.perf_labels.get(&original)))
        {
            perf::publish("T2", label, self.text(id).unwrap());
        }
        // A unit or an image installs all its bodies in one module.
        #[cfg(target_family = "wasm")]
        if !batched && !matches!(mode, LinkMode::Unit | LinkMode::Packed { .. }) {
            self.install_module()?;
        }
        Ok(id)
    }

    fn push_body(&mut self, body: Body) {
        self.dump_symbols.publish(self.base.as_ptr().addr(), &body);
        self.bodies.push(body);
    }

    pub fn name_body(&mut self, id: usize, name: &str, precompiled_t2: bool) {
        let Some(body) = self.bodies.get_mut(id) else {
            return;
        };
        if body.name.is_none() {
            body.name = Some(name.to_owned());
            body.precompiled_t2 = precompiled_t2;
            self.dump_symbols.publish(self.base.as_ptr().addr(), body);
            let tier = if body.specialized || precompiled_t2 {
                "T2"
            } else {
                "T1"
            };
            perf::publish(tier, name, self.text(id).unwrap());
        }
    }

    fn callable(&self, id: usize) -> Result<usize, LoadError> {
        let body = self.bodies.get(id).ok_or(LoadError::Bounds)?;
        Ok((&*body.callable as *const Callable).expose_provenance() | CALLABLE_TAG as usize)
    }

    pub fn bind(&self, slot: u32, id: usize) -> Result<(), LoadError> {
        publish(
            self.slot(slot)?,
            &self.epochs[slot as usize],
            self.callable(id)?,
            &self.bodies,
            self.dependents.get(&slot),
        );
        Ok(())
    }

    pub fn metadata(&self, id: usize) -> Option<&Metadata> {
        self.bodies.get(id).map(|b| &b.metadata)
    }

    pub fn text(&self, id: usize) -> Option<&[u8]> {
        let body = self.bodies.get(id)?;
        // Body text stays RX and is retained until this window is dropped.
        Some(unsafe { std::slice::from_raw_parts(self.base.as_ptr().add(body.start), body.len) })
    }

    pub fn entry(&self, id: usize) -> Option<usize> {
        self.bodies
            .get(id)
            .map(|b| b.callable.entry.load(Ordering::Acquire))
    }

    /// Invoke a bootstrap template, returning the count and three prefix registers.
    /// Unused registers are unspecified. A transfer returns its pending token.
    ///
    /// # Safety
    /// The complete reachable call graph must be trusted, noncollecting,
    /// fit the available stack and obey the ABI. Excess values are discarded.
    /// Arguments must be valid tagged words for that graph.
    pub unsafe fn invoke(&mut self, id: usize, args: &[usize]) -> Result<[usize; 4], usize> {
        // Same call contract, no cooperative visitor.
        unsafe { self.invoke_with_gc(id, args, None) }
    }

    /// Copy the exact returned values before scratch is reused.
    ///
    /// # Safety
    /// See [Self::invoke_with_gc] for stack and rooting requirements.
    pub unsafe fn invoke_values(
        &mut self,
        id: usize,
        args: &[usize],
        external: Option<&mut [usize]>,
    ) -> Result<Vec<usize>, usize> {
        let prefix = unsafe { self.invoke_with_gc(id, args, external) }?;
        Ok(self.copy_values(prefix))
    }

    fn copy_values(&self, prefix: [usize; 4]) -> Vec<usize> {
        let n = prefix[0];
        let mut result = Vec::with_capacity(n);
        result.extend_from_slice(&prefix[1..1 + n.min(3)]);
        result.extend_from_slice(&self.packets.scratch[..n.saturating_sub(3)]);
        result
    }

    /// With external roots supplied, force nursery evacuation on every poll.
    /// An empty slice enables this even when all roots are in native frames.
    ///
    /// # Safety
    /// The call graph must obey the bounds and tagging rules of [Self::invoke].
    /// Every live managed reference outside the mapped frames must be in
    /// the supplied root slice. Original argument words may be stale on exit.
    pub unsafe fn invoke_with_gc(
        &mut self,
        id: usize,
        args: &[usize],
        external: Option<&mut [usize]>,
    ) -> Result<[usize; 4], usize> {
        unsafe { self.enter(id, args, external, None, PollMode::Forced, None) }
    }

    /// Keep the poll callback armed for inline cons allocation, but
    /// evacuate only when the nursery or object budget is exhausted.
    ///
    /// # Safety
    /// See [Self::invoke_with_gc]. No external managed references may
    /// survive outside the live roots in this invocation.
    pub unsafe fn invoke_allocating(
        &mut self,
        id: usize,
        args: &[usize],
    ) -> Result<Vec<usize>, usize> {
        let prefix =
            unsafe { self.enter(id, args, Some(&mut []), None, PollMode::Allocating, None) }?;
        Ok(self.copy_values(prefix))
    }

    /// Run a string-allocating unit. Service allocation pressure at mapped
    /// polls, leaving the poll flag clear while below the nursery budget.
    ///
    /// # Safety
    /// The rooting rules of [Self::invoke_with_gc] apply. Units allocating
    /// conses require the forced visitor except in interactive windows,
    /// which keep a pressure-driven visitor armed across loop polls.
    pub unsafe fn invoke_with_strings(
        &mut self,
        id: usize,
        args: &[usize],
        external: &mut [usize],
    ) -> Result<Vec<usize>, usize> {
        let prefix =
            unsafe { self.enter(id, args, Some(external), None, PollMode::Strings, None) }?;
        Ok(self.copy_values(prefix))
    }

    /// # Safety
    /// As for invoke_allocating. Worker results must originate from the
    /// trusted resident OSR compiler for this image and request.
    pub unsafe fn invoke_live(
        &mut self,
        id: usize,
        args: &[usize],
        worker: &mut dyn LiveWorker,
        stress: bool,
    ) -> Result<Vec<usize>, usize> {
        let candidate = self.bodies.len();
        let prefix = unsafe {
            self.enter(
                id,
                args,
                Some(&mut []),
                None,
                if stress {
                    PollMode::Forced
                } else {
                    PollMode::Allocating
                },
                Some(worker),
            )
        };
        if self.bodies.len() > candidate
            && let Some(body) = self.bodies.last()
            && !body.metadata.osr_entries.is_empty()
            && let Some(owner) = body.osr_baseline
            && self.bodies[owner].callable.entry.load(Ordering::Acquire)
                == self.base.as_ptr().addr() + body.start
        {
            let m = &body.metadata;
            worker.published(
                self.bodies.len() - 1,
                m.definition,
                m.revision,
                self.arithmetic_heat(m.definition, m.revision),
            );
        }
        Ok(self.copy_values(prefix?))
    }

    unsafe fn enter(
        &mut self,
        id: usize,
        args: &[usize],
        external: Option<&mut [usize]>,
        route: Option<&mut recovery::Route>,
        mode: PollMode,
        worker: Option<&mut dyn LiveWorker>,
    ) -> Result<[usize; 4], usize> {
        let callable = self.callable(id).unwrap();
        unsafe { self.enter_callable(callable, args, external, route, mode, worker) }
    }

    // A closure carries its environment in the callable itself. Looking
    // up its underlying body by ID here would discard the captured values.
    unsafe fn enter_callable(
        &mut self,
        callable: usize,
        args: &[usize],
        external: Option<&mut [usize]>,
        route: Option<&mut recovery::Route>,
        mode: PollMode,
        worker: Option<&mut dyn LiveWorker>,
    ) -> Result<[usize; 4], usize> {
        #[cfg(target_os = "linux")]
        self.register_code();
        // A live helper may install an inline exit while Execution borrows
        // this buffer. Reserve the full verified bound before taking its pointer.
        if worker.is_some() && self.inline_data.len() < crate::abi::HOME_LIMIT as usize {
            self.inline_data.resize(crate::abi::HOME_LIMIT as usize, 0);
        }
        let force = mode == PollMode::Forced;
        if args.len() >= COUNT_LIMIT as usize {
            return Err(1);
        }
        let nil = self.conses.nil();
        let (cons_next, cons_end) = self.conses.allocation_range();
        self.prepare_dump_symbols();
        let mut context = external.map(|external| PollContext {
            before_env_write: self.before_env_write.as_deref(),
            handoff: None,
            handshake: None,
            arity_signaller: None,
            callback_dispatcher: None,
            live: worker.map(|worker| live::Live {
                dump_symbols: &self.dump_symbols,
                worker,
                base: self.base,
                start: self.next,
                symbols: self.symbols.len(),
                strings: self.strings.len(),
                capacity: self.strings.len().max(self.pool_capacity),
                literals: self.literal_roots.len(),
                seen_entries: Default::default(),
                installed: Vec::new(),
            }),
            bodies: &self.bodies,
            profiles: &self.profiles,
            profile_base: self.base.as_ptr(),
            keep_armed: mode == PollMode::Allocating
                || self.helpers.is_some()
                || self.pool_capacity != 0,
            helpers: self.helpers.as_deref_mut(),
            closure_bindings: &mut self.closure_bindings,
            dependents: &self.dependents,
            // The aligned linkage prefix is pinned for the whole invocation.
            epochs: &self.epochs,
            bindings: unsafe { std::slice::from_raw_parts(self.base.as_ptr().cast(), self.slots) },
            literal_roots: self.literal_roots,
            route,
            moved: 0,
            packet_moves: 0,
            callers: 0,
            external,
            thread_handle: None,
            force,
            registry: self
                .bodies
                .iter()
                .map(|b| crate::walk::CodeRange {
                    start: self.base.as_ptr().addr() + b.start,
                    len: b.len,
                    metadata: &b.metadata,
                })
                .collect(),
        });
        let mut padded = [0; 7];
        let vector = &mut self.packets.vector;
        let argv = if args.len() > STACK_ARGUMENT_LIMIT as usize {
            vector.begin(args.len() - 6).map_err(|_| 3usize)?;
            for &word in &args[6..] {
                vector.push(word);
            }
            padded[..6].copy_from_slice(&args[..6]);
            padded[6] = vector.tagged();
            &padded[..]
        } else if args.len() < 6 {
            padded[..args.len()].copy_from_slice(args);
            &padded[..]
        } else {
            args
        };
        let mut prefix = [0; 4];
        let mut chain = control::Chain::new(
            &self.keyword_adoption,
            &self.globals,
            &self.symbols,
            &self.plists,
            &self.writers,
        );
        // An armed allocation slow path alone requires no loop exit.
        let poll_requested = context.as_ref().is_some_and(|ctx| {
            force || ctx.route.is_some() || self.conses.objects.due() || self.conses.capture_pending()
        });
        let requested = poll_requested || context.as_ref().is_some_and(|ctx| ctx.keep_armed);
        let mut exec = Execution {
            team: std::ptr::null(),
            scope: std::ptr::null(),
            thread_id: 0,
            fiber: std::ptr::null_mut(),
            yield_now: false,
            slice_end: 0,
            slot_cards: self.conses.objects.slot_cards.base(),
            satb: self.conses.satb_buffer(),
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            fp_region: float::region,
            fp_fault: 0,
            fp_traps: self.fp_traps,
            requested_gc: false,
            full_gc: false,
            parallel: false,
            local_objects: std::ptr::null_mut(),
            boundary: std::ptr::null(),
            interrupted: AtomicBool::new(false),
            stack_request: Default::default(),
            foreign_errno: 0,
            helper_fp: 0,
            #[cfg(all(target_arch = "x86_64", not(target_os = "linux")))]
            double_chunk_pad: 0,
            double_chunk: &raw mut self.conses.objects.double_chunk,
            #[cfg(target_family = "wasm")]
            lisp_sp: 0,
            #[cfg(target_family = "wasm")]
            lisp_limit: 0,
            #[cfg(target_family = "wasm")]
            lisp_status: 0,
            #[cfg(target_family = "wasm")]
            lisp_count: 0,
            #[cfg(target_family = "wasm")]
            lisp_values: [0; 2],
            #[cfg(target_family = "wasm")]
            lisp_suspend: wasm::suspend,
            #[cfg(target_family = "wasm")]
            lisp_tick: wasm::tick,
            #[cfg(target_family = "wasm")]
            lisp_heat: wasm::SAMPLE,
            #[cfg(target_family = "wasm")]
            lisp_call: [0; 8],
            #[cfg(target_family = "wasm")]
            lisp_suspended: 0,
            #[cfg(target_family = "wasm")]
            lisp_floor: 0,
            runtime_error,
            heap: std::ptr::from_mut(&mut self.conses).cast(),
            format: text::text_op,
            text_state: std::ptr::from_mut(&mut self.text_state).cast(),
            literals: std::ptr::from_ref(&self.strings).cast(),
            checkpoint: if context.is_some() {
                Some(recovery::checkpoint)
            } else {
                None
            },
            chain: std::ptr::from_mut(&mut chain).cast(),
            control: control::control,
            controls: control::ACTIONS,
            scratch: self.packets.scratch.as_mut_ptr(),
            capacity: self.packets.scratch.len(),
            packets: std::ptr::from_mut(&mut self.packets).cast(),
            prepare: packets::prepare,
            capture: packets::capture,
            restore: packets::restore,
            combine: packets::combine,
            peek_primary: packets::peek_primary,
            pop_value: packets::pop_value,
            extend_values: packets::extend_values,
            pack: packets::pack,
            save_rest: packets::save_rest,
            instance,
            store_slot,
            vector: allocate_vector,
            packed: packed::access,
            key: key_operation,
            undefined_function: 9,
            symbol_cell: control::symbol_cell,
            install_code: helpers::install,
            process_env: environment::entry(),
            environment_writable: self.environment_writable
                && (self.before_env_write.is_none() || context.is_some()),
            directory_writable: self.directory_writable,
            directory_removal: self.directory_removal,
            directory_creation: self.directory_creation,
            file_output: self.file_output,
            file_management: self.file_management,
            subprocesses: self.subprocesses,
            native_libraries: self.native_libraries,
            network: self.network,
            compiler_id: self.compiler_id,
            inputs: (&mut self.inputs as *mut files::Inputs).cast(),
            inline_entry: 0,
            inline_data: self.inline_data.as_mut_ptr(),
            pending: 0,
            arity_error: 1,
            nil,
            cons_start: cons_next,
            exclude_char,
            string_copy,
            cons_next,
            cons_end,
            type_error: 2,
            storage_error: 3,
            number_error: 4,
            poll_requested,
            poll: if requested && context.is_some() {
                Some(poll)
            } else {
                None
            },
            host_fp: 0,
            arithmetic,
            deopts: 0,
            arity_stub: shared_arity_stub(),
            miss_stub: shared_miss_stub(),
            numbers: std::ptr::from_mut(&mut self.numbers).cast(),
            context: context
                .as_mut()
                .map_or(std::ptr::null_mut(), |ctx| std::ptr::from_mut(ctx).cast()),
        };
        // Prefix, padded argv and execution remain live through the synchronous call.
        let status = unsafe {
            team::enter(
                &mut self.team,
                &self.dump_symbols,
                &mut exec,
                callable,
                args.len(),
                argv.as_ptr(),
                prefix.as_mut_ptr(),
            )
        };
        assert!(chain.empty(), "native return left live dynamic records");
        // A stepped REPL resumes in a fresh Execution on the next input.
        // Preserve its Lisp mask independently of the worker and host FP state.
        self.fp_traps = exec.fp_traps;
        let installed = context
            .and_then(|c| c.live)
            .map(|live| {
                self.next = live.start;
                live.installed
            })
            .unwrap_or_default();
        for (body, pending) in installed {
            let owner = body.osr_baseline.unwrap();
            let dependencies: Vec<_> = pending
                .guards
                .iter()
                .map(|&(slot, _)| (slot, slot as usize))
                .collect();
            let candidate = self.bodies.len();
            self.bodies.push(body);
            if !self.bodies[candidate].metadata.osr_entries.is_empty()
                && exec.deopts == 0
                && self.epochs[owner].get() == pending.owner_epoch
                && pending
                    .guards
                    .iter()
                    .all(|&(slot, epoch)| self.epochs[slot as usize].get() == epoch)
                && let Ok(ticket) = self.begin_compilation(owner as u32, owner, &dependencies)
            {
                let _ = self.promote(ticket, candidate);
            }
        }
        if status == 0 {
            assert_eq!(self.packets.depth(), 0, "unbalanced native result stack");
        }
        // An escaping transfer can abandon pending consumers.
        self.packets.reset();
        if exec.deopts != 0 {
            events::record("deopts-at-return", exec.deopts);
        }
        self.last_deopts = exec.deopts;
        self.conses.advance(exec.cons_next);
        if status == 0 {
            Ok(prefix)
        } else {
            Err(exec.pending)
        }
    }
}

#[cfg(target_os = "linux")]
impl Window {
    /// Consume the CLI's final application window immediately before process
    /// exit. Leave memory-only tables to Linux, but still run the regular
    /// shutdown for files, collectors, debugger registrations and code pages.
    /// Embedders and reusable sessions must drop their windows normally.
    pub fn release_at_process_exit(mut self) {
        fn leave_tables(window: &mut Window) {
            std::mem::forget(std::mem::take(&mut window.bodies));
            std::mem::forget(std::mem::take(&mut window.profiles));
            window.conses.leave_objects_to_process_exit();
            if let Some(helpers) = &mut window.helpers {
                leave_tables(&mut helpers.code);
            }
        }
        leave_tables(&mut self);
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        // Exclusive ownership and synchronous invocation exclude active PCs.
        #[cfg(target_os = "linux")]
        drop(std::mem::take(&mut self.jit));
        #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "s390x", target_arch = "powerpc64", target_arch = "aarch64")))]
        stack_guard::unregister_window(self.base.as_ptr().addr());
        // Deregister all function tables before releasing their unwind data.
        #[cfg(windows)]
        self.bodies.clear();
        unsafe { munmap(self.base.as_ptr(), WINDOW) };
    }
}

#[test]
fn packed_text_and_counters_end_on_distinct_kernel_pages() {
    let granule = protection_granule();
    let mut w = Window::reserve(1).unwrap();
    let text = w.next;
    assert_eq!(text, granule);
    w.begin_protection_batch(32).unwrap();
    let data = w.protection_batch.as_ref().unwrap().data_begin;
    assert_eq!(data, text + granule);
    // Two small bodies share a text page. The following page must
    // remain writable when the batch becomes executable.
    for i in [0, 16] {
        w.open_batched(text + i, 16, data + i, 16).unwrap();
        w.seal_body(text + i, 16).unwrap();
        w.next += 16;
        w.protection_batch.as_mut().unwrap().data_next += 16;
    }
    w.end_protection_batch().unwrap();
    assert_eq!(w.next, data + granule);
    // SAFETY: The batch reserved this counter word in the RW area.
    unsafe { w.base.as_ptr().add(data).write_volatile(1) };
    w.open_body(w.next, granule).unwrap();
    w.seal_body(w.next, granule).unwrap();
}

#[test]
fn only_pinned_callables_can_supply_a_closure_body() {
    let descriptor = Callable {
        header: header(CALLABLE_LAYOUT, 4).unwrap(),
        entry: AtomicUsize::new(0),
        environment: 0,
        version: 42,
    };
    let body = std::ptr::from_ref(&descriptor).expose_provenance() + CALLABLE_TAG as usize;
    let mut heap = ConsSpace::new(16);
    let nil = heap.nil();
    let mut roots = [heap.objects.closure(0, nil, 42, body).unwrap()];
    // The descriptor stays live and collection updates the movable root.
    assert_eq!(unsafe { pinned_body_version(body) }, Some(42));
    assert_eq!(unsafe { pinned_body_version(nil) }, None);
    assert_eq!(unsafe { pinned_body_version(roots[0]) }, None);
    heap.collect(&mut roots, false).unwrap();
    assert_eq!(unsafe { pinned_body_version(roots[0]) }, None);
}

#[test]
fn packed_literal_nodes_validate_lengths_and_padding() {
    let tag = 1u64 << 32;
    for invalid in [&[tag + 1][..], &[tag + 65, 0], &[tag + 1, 2], &[tag * 2]] {
        assert!(literal_nodes(invalid).is_err());
    }
    let graph = [tag, tag + 65, u64::MAX, 1, 1];
    let nodes = literal_nodes(&graph).unwrap();
    assert!(matches!(nodes[0], LiteralNode::Bits(0, [])));
    assert!(matches!(nodes[1], LiteralNode::Bits(65, [u64::MAX, 1])));
    assert!(matches!(nodes[2], LiteralNode::Vector([])));
}

// Independently sealed bodies otherwise enter at the same cache set.
// Spread their first cache lines over the page padding that W^X already
// requires. Neither the number of pages nor the sealed PC range grows.
fn entry_padding(bytes: usize, ordinal: usize) -> usize {
    if !cfg!(target_arch = "x86_64") {
        return 0;
    }
    const LINE: usize = 64;
    let lines = (bytes.next_multiple_of(PAGE) - bytes) / LINE + 1;
    let hash = (ordinal as u32).wrapping_mul(0x9e37_79b9);
    ((hash as usize * lines) >> 32) * LINE
}

#[test]
fn entry_offsets_fit_the_existing_sealed_pages() {
    for bytes in [1, PAGE - 64, PAGE - 1, PAGE, PAGE + 1, 2 * PAGE - 64] {
        for ordinal in 0..128 {
            let pad = entry_padding(bytes, ordinal);
            assert!(pad.is_multiple_of(64));
            assert!(bytes + pad <= bytes.next_multiple_of(PAGE));
        }
    }
    #[cfg(target_arch = "x86_64")]
    assert_ne!(entry_padding(64, 0), entry_padding(64, 1));
}
