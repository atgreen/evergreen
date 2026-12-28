// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Foreign callbacks for EGCL-FFI:MAKE-CALLBACK (eg2-6i0.4).
//!
//! Each callback owns a small entry stub in an executable page. The stub
//! loads its identity and jumps to one common entry, which saves the
//! argument registers and calls [`dispatch`]. That copies the C
//! arguments as raw words into a buffer, then runs the registered Lisp
//! dispatcher (EGCL-FFI::%CALLBACK-DISPATCH) nested below the Lisp frame
//! that made the enclosing foreign call. The dispatcher reads the
//! arguments with MEM-REF, calls the Lisp function, writes the result
//! into the buffer and answers 1.
//!
//! Lisp reaches a foreign call through a small body (EGCL-FFI::
//! %FOREIGN-ENTER) that keeps nothing live across it. The PROCESS-ENV
//! shim records that body's frame, and the nested Lisp treats its caller,
//! stopped at an ordinary mapped call, as the suspended segment, as the
//! arity signaller does. The entry is a barrier: no Lisp transfer crosses
//! the C frames. A callback that fails or tries to leave returns zero to
//! C; its diagnostic text goes to CALLBACK-ERROR and to the enclosing
//! foreign call, which then signals FFI-ERROR.
//!
//! Supported on Linux and Windows x86-64 and Linux AArch64, s390x and ppc64le
//! with scalar arguments and results. Elsewhere operation 16 answers NIL.
//! Callbacks entered on a thread with no foreign
//! call in progress (a thread C created, or a call deferred while other
//! Lisp threads run) fail the same way, without entering Lisp.
// Without entry stubs the table, dispatcher and stub pages are unused.
#![cfg_attr(not(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64")))), allow(dead_code))]
use super::Execution;
use std::cell::{Cell, RefCell};
use std::sync::Mutex;

const FLOATING: u8 = 32;

struct Entry {
    result: u8,
    arguments: Vec<u8>,
    live: bool,
    active: usize,
    error: Option<String>,
}

static TABLE: Mutex<Vec<Entry>> = Mutex::new(Vec::new());

fn table() -> std::sync::MutexGuard<'static, Vec<Entry>> {
    TABLE.lock().unwrap_or_else(|e| e.into_inner())
}

/// A foreign call in progress on this thread: the suspended Lisp call site
/// callbacks nest at, and the first failure of a callback it entered.
struct Frame {
    exec: *mut Execution,
    fp: usize,
    pc: usize,
    failure: Option<String>,
    prev: *mut Frame,
}

thread_local! {
    static CURRENT: Cell<*mut Frame> = const { Cell::new(std::ptr::null_mut()) };
    // The failure of the last foreign call to finish on this thread, or of
    // a callback that ran outside any, until operation 25 takes it.
    static LAST: RefCell<Option<String>> = const { RefCell::new(None) };
}

/// Make the foreign call CALL, letting callbacks it enters run Lisp nested
/// at the caller of the body that called the PROCESS-ENV helper.
///
/// # Safety
/// Only from a foreign-call operation reached through that helper, so
/// `exec.helper_fp` is the frame of the body making the call.
pub(super) unsafe fn around<R>(exec: &mut Execution, call: impl FnOnce() -> R) -> R {
    // Consume the frame, so a call that did not come through the shim
    // finds none rather than a stale one. A body entered straight from the
    // host has no Lisp caller to suspend.
    let helper = std::mem::take(&mut exec.helper_fp);
    let (fp, pc) = match helper {
        0 => (0, 0),
        f => match unsafe { (*(f as *const usize), *((f + 8) as *const usize)) } {
            (fp, _) if fp == exec.host_fp => (0, 0),
            caller => caller,
        },
    };
    let mut frame = Frame {
        exec: std::ptr::from_mut(exec),
        fp,
        pc,
        failure: None,
        prev: CURRENT.get(),
    };
    CURRENT.set(&raw mut frame);
    let result = call();
    CURRENT.set(frame.prev);
    LAST.set(frame.failure);
    result
}

/// Operation 25: the failure text of this thread's last foreign call, or
/// None, clearing it.
pub(super) fn take_failure() -> Option<String> {
    LAST.take()
}

/// Operation 16: a new callback with the given result and argument type
/// codes. None when this target has no callback entries.
pub(super) fn create(result: u8, arguments: &[u8]) -> Option<usize> {
    if !cfg!(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64")))) {
        return None;
    }
    let mut table = table();
    let id = match table.iter().position(|e| !e.live && e.active == 0) {
        Some(id) => id,
        None => {
            table.push(Entry { result: 0, arguments: Vec::new(), live: false, active: 0, error: None });
            table.len() - 1
        }
    };
    stub(id)?;
    table[id] = Entry { result, arguments: arguments.to_vec(), live: true, active: 0, error: None };
    Some(id)
}

/// Operation 17: the C entry of a live callback.
pub(super) fn pointer(id: usize) -> Option<usize> {
    table().get(id).filter(|e| e.live)?;
    stub(id)
}

/// Operation 18: release a live callback. Err when it is running.
pub(super) fn free(id: usize) -> Option<Result<(), ()>> {
    let mut table = table();
    let entry = table.get_mut(id).filter(|e| e.live)?;
    if entry.active != 0 {
        return Some(Err(()));
    }
    entry.live = false;
    entry.error = None;
    Some(Ok(()))
}

/// Operation 19: record TEXT as the latest failure of a callback, or
/// with None take the recorded text.
pub(super) fn error(id: usize, text: Option<String>) -> Option<Option<String>> {
    let mut table = table();
    let entry = table.get_mut(id).filter(|e| e.live || e.active != 0)?;
    Some(match text {
        Some(text) => {
            entry.error = Some(text);
            None
        }
        None => entry.error.take(),
    })
}

/// Record a failed call of callback ID: the dispatcher's text when it
/// recorded one, else TEXT, for CALLBACK-ERROR and the enclosing call.
fn fail(id: usize, frame: *mut Frame, text: &str) {
    let text = match table().get_mut(id) {
        Some(entry) => entry.error.get_or_insert_with(|| text.to_string()).clone(),
        None => text.to_string(),
    };
    match unsafe { frame.as_mut() } {
        Some(frame) => {
            frame.failure.get_or_insert(text);
        }
        None => LAST.set(Some(text)),
    }
}

#[repr(C)]
struct Returned {
    int: u64,
    float: u64,
}

/// The common entry's Rust half: ID names the callback, REGS holds the
/// integer then floating-point argument registers and STACK the caller's
/// stack arguments.
extern "C" fn dispatch(id: u32, regs: *const u64, stack: *const u64) -> Returned {
    let run = std::panic::AssertUnwindSafe(|| unsafe { enter(id as usize, regs, stack) });
    // A panic cannot unwind into C.
    std::panic::catch_unwind(run).unwrap_or_else(|_| std::process::abort())
}

/// The s390x ELF ABI returns a 16-byte struct through a hidden pointer,
/// so the entry passes that pointer explicitly.
#[cfg(target_arch = "s390x")]
extern "C" fn dispatch_into(out: *mut Returned, id: u32, regs: *const u64, stack: *const u64) {
    let returned = dispatch(id, regs, stack);
    unsafe { out.write(returned) };
}

unsafe fn enter(id: usize, regs: *const u64, stack: *const u64) -> Returned {
    let zero = Returned { int: 0, float: 0 };
    let Some((result, arguments)) = ({
        let mut table = table();
        table.get_mut(id).filter(|e| e.live).map(|e| {
            e.active += 1;
            (e.result, e.arguments.clone())
        })
    }) else {
        return zero;
    };
    let leave = || {
        if let Some(entry) = table().get_mut(id) {
            entry.active -= 1;
        }
    };
    let frame = CURRENT.get();
    let Some(&mut Frame { exec, fp, pc, .. }) = (unsafe { frame.as_mut() }).filter(|f| f.fp != 0) else {
        fail(id, frame, "foreign callback entered outside a foreign call made by this Lisp thread");
        leave();
        return zero;
    };
    // Word 0 receives the result; words 1.. are the arguments, in order.
    let mut words = vec![0u64; 1 + arguments.len()];
    #[cfg(windows)]
    for (i, (word, &code)) in words[1..].iter_mut().zip(&arguments).enumerate() {
        // Windows assigns slots by position across both register banks.
        *word = unsafe {
            if i >= 4 {
                *stack.add(i - 4)
            } else {
                *regs.add(i + if code & FLOATING != 0 { 4 } else { 0 })
            }
        };
    }
    // ELFv2: argument K has doubleword K of the parameter save area, the
    // first eight in r3-r10. A float takes the next of f1-f13 instead, as
    // a double, and leaves its doubleword unused.
    #[cfg(target_arch = "powerpc64")]
    {
        let mut fprs = 0;
        for (k, (word, &code)) in words[1..].iter_mut().zip(&arguments).enumerate() {
            *word = unsafe {
                if code & FLOATING != 0 && fprs < 13 {
                    fprs += 1;
                    let bits = *regs.add(7 + fprs);
                    if code & 15 == 4 { u64::from((f64::from_bits(bits) as f32).to_bits()) } else { bits }
                } else if k < 8 {
                    *regs.add(k)
                } else {
                    *stack.add(k)
                }
            };
        }
    }
    #[cfg(not(any(windows, target_arch = "powerpc64")))]
    {
        let (mut gprs, mut fprs, mut spilled) = (0, 0, 0);
        for (word, &code) in words[1..].iter_mut().zip(&arguments) {
            *word = unsafe {
                if code & FLOATING != 0 && fprs < FLOAT_REGISTERS {
                    fprs += 1;
                    *regs.add(INTEGER_REGISTERS + fprs - 1)
                } else if code & FLOATING == 0 && gprs < INTEGER_REGISTERS {
                    gprs += 1;
                    big_endian_argument(code, *regs.add(gprs - 1), false)
                } else {
                    spilled += 1;
                    big_endian_argument(code, *stack.add(spilled - 1), true)
                }
            };
        }
    }
    let exec = unsafe { &mut *exec };
    let address = words.as_mut_ptr() as usize;
    let value = unsafe { super::run_callback(exec, fp, pc, &[id << 1, address << 1]) };
    // The dispatcher answers the fixnum 1 once it has stored the result.
    if value != Some(1 << 1) {
        fail(id, frame, "foreign callback did not return normally");
        leave();
        return zero;
    }
    leave();
    let raw = words[0];
    if cfg!(target_endian = "big") {
        // MEM-SET stored the result in the first bytes of word 0, where a
        // single float already sits in the high half its FPR expects.
        let width = 8 * u32::from(result & 15);
        let int = match width {
            8..=56 if result & FLOATING == 0 => super::ffi::extend(result, raw >> (64 - width)),
            _ => raw,
        };
        return if result & FLOATING != 0 { Returned { int: 0, float: raw } } else { Returned { int, float: 0 } };
    }
    if result & FLOATING != 0 {
        // f1 holds a float result in double format on ppc64le.
        let float = match result & 15 {
            4 if cfg!(target_arch = "powerpc64") => f64::from(f32::from_bits(raw as u32)).to_bits(),
            4 => raw & 0xffff_ffff,
            _ => raw,
        };
        Returned { int: 0, float }
    } else {
        Returned { int: super::ffi::extend(result, raw), float: 0 }
    }
}

/// JavaScript calls the Lisp function that EGCL-JS knows as ID. The
/// dispatcher gets the address 0. Its arguments and result stay in the host.
#[cfg(target_family = "wasm")]
#[unsafe(no_mangle)]
extern "C" fn egcl_enter_javascript(id: usize) -> u32 {
    let Some(&mut Frame { exec, fp, pc, .. }) = (unsafe { CURRENT.get().as_mut() }).filter(|f| f.fp != 0) else {
        return 0;
    };
    u32::from(unsafe { super::run_callback(&mut *exec, fp, pc, &[id << 1, 0]) } == Some(1 << 1))
}

/// C argument registers saved by the common entry, integer bank first.
#[cfg(not(target_arch = "s390x"))]
#[cfg_attr(any(windows, target_arch = "powerpc64"), allow(dead_code))]
const INTEGER_REGISTERS: usize = if cfg!(target_arch = "aarch64") { 8 } else { 6 };
#[cfg(not(target_arch = "s390x"))]
#[cfg_attr(any(windows, target_arch = "powerpc64"), allow(dead_code))]
const FLOAT_REGISTERS: usize = 8;
/// s390x ELF: r2-r6, then f0, f2, f4 and f6.
#[cfg(target_arch = "s390x")]
const INTEGER_REGISTERS: usize = 5;
#[cfg(target_arch = "s390x")]
const FLOAT_REGISTERS: usize = 4;

/// The argument word the dispatcher's MEM-REF reads, which starts at the
/// word's first byte. Little-endian words already hold the value there.
/// On big-endian targets C passes integers extended to the whole
/// doubleword, so move a narrow one to the front. A single float is in
/// the high half of its FPR but the low half of a stack doubleword.
#[cfg_attr(target_endian = "little", allow(unused_variables))]
#[cfg_attr(any(windows, target_arch = "powerpc64"), allow(dead_code))]
fn big_endian_argument(code: u8, raw: u64, stacked: bool) -> u64 {
    if cfg!(target_endian = "little") {
        return raw;
    }
    let width = 8 * u32::from(code & 15);
    match width {
        32 if code & FLOATING != 0 && stacked => raw << 32,
        8..=56 if code & FLOATING == 0 => raw << (64 - width),
        _ => raw,
    }
}

const STUB_BYTES: usize = 32;
const PAGE: usize = 4096;
const STUBS_PER_PAGE: usize = PAGE / STUB_BYTES;

static PAGES: Mutex<Vec<usize>> = Mutex::new(Vec::new());

/// The entry stub of callback ID, mapping a new page of stubs when needed.
/// Pages are written, then made executable, and never unmapped: C may
/// keep an entry after it is freed, and a reused identity reuses its stub.
#[cfg(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64"))))]
fn stub(id: usize) -> Option<usize> {
    let mut pages = PAGES.lock().unwrap_or_else(|e| e.into_inner());
    while pages.len() <= id / STUBS_PER_PAGE {
        let first = pages.len() * STUBS_PER_PAGE;
        let page = unsafe {
            super::mmap(std::ptr::null_mut(), PAGE, super::RW, super::PRIVATE_ANONYMOUS, -1, 0)
        };
        if page as usize == usize::MAX {
            return None;
        }
        let bytes = unsafe { std::slice::from_raw_parts_mut(page.cast::<u8>(), PAGE) };
        // INT3 on x86-64; on s390x a zero halfword and on ppc64le a zero
        // word are illegal instructions.
        bytes.fill(if cfg!(target_arch = "x86_64") { 0xcc } else { 0 });
        let common = egcl_callback_entry as *const () as u64;
        for k in 0..STUBS_PER_PAGE {
            let identity = u32::try_from(first + k).ok()?;
            write_stub(&mut bytes[k * STUB_BYTES..], identity, common);
        }
        #[cfg(target_arch = "aarch64")]
        unsafe { super::arm64::sync_text(page.cast(), page.cast::<u8>().add(PAGE)) };
        #[cfg(target_arch = "powerpc64")]
        unsafe { super::egcl_sync_text(page.cast(), page.cast::<u8>().add(PAGE)) };
        if unsafe { super::mprotect(page, PAGE, super::RX) } != 0 {
            unsafe { super::munmap(page, PAGE) };
            return None;
        }
        pages.push(page as usize);
    }
    Some(pages[id / STUBS_PER_PAGE] + id % STUBS_PER_PAGE * STUB_BYTES)
}

/// AAPCS64 reserves X16 and X17 for linkage. Leave X0-X7, D0-D7 and
/// the caller's return address untouched until the common entry.
#[cfg(all(target_os = "linux", target_arch = "aarch64"))]
fn write_stub(at: &mut [u8], identity: u32, common: u64) {
    let words = [
        0xd503_245f,                             // BTI c
        0x5280_0011 | ((identity & 0xffff) << 5), // MOVZ W17,lo
        0x72a0_0011 | ((identity >> 16) << 5),    // MOVK W17,hi,LSL #16
        0x5800_0070,                             // LDR X16, .+12
        0xd61f_0200,                             // BR X16
    ];
    for (slot, word) in at.chunks_exact_mut(4).zip(words) {
        slot.copy_from_slice(&word.to_le_bytes());
    }
    at[24..32].copy_from_slice(&common.to_le_bytes());
}

/// mov r11d,identity; movabs r10,common; jmp r10
#[cfg(target_arch = "x86_64")]
fn write_stub(at: &mut [u8], identity: u32, common: u64) {
    at[..2].copy_from_slice(&[0x41, 0xbb]);
    at[2..6].copy_from_slice(&identity.to_le_bytes());
    at[6..8].copy_from_slice(&[0x49, 0xba]);
    at[8..16].copy_from_slice(&common.to_le_bytes());
    at[16..19].copy_from_slice(&[0x41, 0xff, 0xe2]);
}

/// lgfi %r0,identity; bras %r1,1f; .quad common; 1: lg %r1,0(%r1); br %r1.
/// R0 and R1 are volatile and carry no C arguments.
#[cfg(target_arch = "s390x")]
fn write_stub(at: &mut [u8], identity: u32, common: u64) {
    at[..2].copy_from_slice(&[0xc0, 0x01]);
    at[2..6].copy_from_slice(&identity.to_be_bytes());
    // BRAS's offset counts halfwords from itself: 4 + 8 bytes.
    at[6..10].copy_from_slice(&[0xa7, 0x15, 0x00, 0x06]);
    at[10..18].copy_from_slice(&common.to_be_bytes());
    at[18..24].copy_from_slice(&[0xe3, 0x10, 0x10, 0x00, 0x00, 0x04]);
    at[24..26].copy_from_slice(&[0x07, 0xf1]);
}

/// Entered through r12 as its own global entry, the stub loads the
/// identity into r11 and the common entry from the literal after it into
/// r12, which the common entry's global entry requires: lis r11,id@h;
/// ori r11,r11,id@l; ld r12,24(r12); mtctr r12; bctr; nop; .quad common.
#[cfg(target_arch = "powerpc64")]
fn write_stub(at: &mut [u8], identity: u32, common: u64) {
    let words = [
        0x3d60_0000 | identity >> 16,
        0x616b_0000 | identity & 0xffff,
        0xe98c_0018,
        0x7d89_03a6,
        0x4e80_0420,
        0x6000_0000,
    ];
    for (i, word) in words.iter().enumerate() {
        at[i * 4..i * 4 + 4].copy_from_slice(&word.to_le_bytes());
    }
    at[24..32].copy_from_slice(&common.to_le_bytes());
}

#[cfg(not(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64")))))]
fn stub(_id: usize) -> Option<usize> {
    None
}

#[cfg(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", any(target_arch = "aarch64", target_arch = "s390x", target_arch = "powerpc64"))))]
unsafe extern "C" {
    fn egcl_callback_entry();
}

/// entry-ppc64le.S calls this with r11, the identity, in r3, the eight
/// argument GPRs then f1-f13 at REGS, and the caller's parameter save
/// area at STACK. The pair comes back in r3 and r4.
#[cfg(all(target_os = "linux", target_arch = "powerpc64"))]
#[unsafe(no_mangle)]
extern "C" fn egcl_callback_dispatch(id: u32, regs: *const u64, stack: *const u64) -> Returned {
    dispatch(id, regs, stack)
}

// R11D holds the callback identity. Save RDI..R9 and XMM0..XMM7 below
// the frame, pass them and the stack arguments to `dispatch`, and return
// its pair as RAX and XMM0.
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_callback_entry",
    ".type egcl_callback_entry, @function",
    ".p2align 4",
    "egcl_callback_entry:",
    "push rbp",
    "mov rbp, rsp",
    "sub rsp, 112",
    "mov [rsp], rdi",
    "mov [rsp + 8], rsi",
    "mov [rsp + 16], rdx",
    "mov [rsp + 24], rcx",
    "mov [rsp + 32], r8",
    "mov [rsp + 40], r9",
    "movq qword ptr [rsp + 48], xmm0",
    "movq qword ptr [rsp + 56], xmm1",
    "movq qword ptr [rsp + 64], xmm2",
    "movq qword ptr [rsp + 72], xmm3",
    "movq qword ptr [rsp + 80], xmm4",
    "movq qword ptr [rsp + 88], xmm5",
    "movq qword ptr [rsp + 96], xmm6",
    "movq qword ptr [rsp + 104], xmm7",
    "mov edi, r11d",
    "mov rsi, rsp",
    "lea rdx, [rbp + 16]",
    "call {dispatch}",
    "movq xmm0, rdx",
    "mov rsp, rbp",
    "pop rbp",
    "ret",
    ".size egcl_callback_entry, . - egcl_callback_entry",
    dispatch = sym dispatch,
);

// Keep the incoming stack arguments in place and give dispatch the
// two register banks in the same order as enter reads them. Returned
// is a pair of integer words in X0/X1. Copy the floating result to D0.
#[cfg(all(target_os = "linux", target_arch = "aarch64"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_callback_entry",
    ".type egcl_callback_entry, %function",
    ".p2align 4",
    "egcl_callback_entry:",
    ".cfi_startproc",
    "hint #34", // BTI c
    "stp x29, x30, [sp, #-144]!",
    ".cfi_def_cfa_offset 144",
    ".cfi_offset x29, -144",
    ".cfi_offset x30, -136",
    "mov x29, sp",
    "stp x0, x1, [sp, #16]",
    "stp x2, x3, [sp, #32]",
    "stp x4, x5, [sp, #48]",
    "stp x6, x7, [sp, #64]",
    "stp d0, d1, [sp, #80]",
    "stp d2, d3, [sp, #96]",
    "stp d4, d5, [sp, #112]",
    "stp d6, d7, [sp, #128]",
    "mov w0, w17",
    "add x1, sp, #16",
    "add x2, sp, #144",
    "bl {dispatch}",
    "fmov d0, x1",
    "ldp x29, x30, [sp], #144",
    ".cfi_def_cfa_offset 0",
    ".cfi_restore x29",
    ".cfi_restore x30",
    "ret",
    ".cfi_endproc",
    ".size egcl_callback_entry, . - egcl_callback_entry",
    dispatch = sym dispatch,
);

// R0 holds the callback identity. Save r6-r15 in the caller's register
// save area, then r2-r6 and f0, f2, f4, f6 in this frame, above its own
// 160-byte save area and the 16-byte Returned. Stack arguments start 160
// bytes above the caller's r15. Return the pair as r2 and f0.
#[cfg(all(target_os = "linux", target_arch = "s390x"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_callback_entry",
    ".type egcl_callback_entry, @function",
    ".p2align 3",
    "egcl_callback_entry:",
    ".cfi_startproc",
    "stmg %r6, %r15, 48(%r15)",
    ".cfi_offset %r6, -112",
    ".cfi_offset %r7, -104",
    ".cfi_offset %r8, -96",
    ".cfi_offset %r9, -88",
    ".cfi_offset %r10, -80",
    ".cfi_offset %r11, -72",
    ".cfi_offset %r12, -64",
    ".cfi_offset %r13, -56",
    ".cfi_offset %r14, -48",
    ".cfi_offset %r15, -40",
    "lgr %r1, %r15",
    "aghi %r15, -248",
    ".cfi_adjust_cfa_offset 248",
    "stg %r1, 0(%r15)",
    "stmg %r2, %r6, 176(%r15)",
    "std %f0, 216(%r15)",
    "std %f2, 224(%r15)",
    "std %f4, 232(%r15)",
    "std %f6, 240(%r15)",
    "la %r2, 160(%r15)",
    "llgfr %r3, %r0",
    "la %r4, 176(%r15)",
    "la %r5, 160(%r1)",
    "brasl %r14, {dispatch}",
    "lg %r2, 160(%r15)",
    "ld %f0, 168(%r15)",
    "lmg %r6, %r15, 296(%r15)",
    ".cfi_restore %r6",
    ".cfi_restore %r7",
    ".cfi_restore %r8",
    ".cfi_restore %r9",
    ".cfi_restore %r10",
    ".cfi_restore %r11",
    ".cfi_restore %r12",
    ".cfi_restore %r13",
    ".cfi_restore %r14",
    ".cfi_restore %r15",
    ".cfi_def_cfa_offset 160",
    "br %r14",
    ".cfi_endproc",
    ".size egcl_callback_entry, . - egcl_callback_entry",
    dispatch = sym dispatch_into,
);

// The Windows ABI returns Returned indirectly in caller-owned memory.
// Reserve home space, both banks of arguments and the 16-byte return value.
// Entry RSP + 40 is the first argument above the four incoming home slots.
#[cfg(windows)]
std::arch::global_asm!(r#"
.text
.globl egcl_callback_entry
.seh_proc egcl_callback_entry
egcl_callback_entry:
    sub rsp, 120
    .seh_stackalloc 120
    .seh_endprologue
    mov [rsp+32], rcx
    mov [rsp+40], rdx
    mov [rsp+48], r8
    mov [rsp+56], r9
    movq [rsp+64], xmm0
    movq [rsp+72], xmm1
    movq [rsp+80], xmm2
    movq [rsp+88], xmm3
    lea rcx, [rsp+96]
    mov edx, r11d
    lea r8, [rsp+32]
    lea r9, [rsp+160]
    call {dispatch}
    mov rax, [rsp+96]
    movq xmm0, [rsp+104]
    add rsp, 120
    ret
.seh_endproc
"#, dispatch = sym dispatch);
