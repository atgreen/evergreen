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
//! Supported on Linux and Windows x86-64 with scalar arguments and results. Elsewhere
//! operation 16 answers NIL. Callbacks entered on a thread with no foreign
//! call in progress (a thread C created, or a call deferred while other
//! Lisp threads run) fail the same way, without entering Lisp.
// Entry stubs exist on x86-64 Linux and Windows only. Elsewhere the
// table, dispatcher and stub pages are never used.
#![cfg_attr(not(all(any(target_os = "linux", windows), target_arch = "x86_64")), allow(dead_code))]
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
    if !cfg!(all(any(target_os = "linux", windows), target_arch = "x86_64")) {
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

/// The common entry's Rust half: ID names the callback, REGS holds the six
/// integer then eight vector argument registers and STACK the caller's
/// stack arguments.
extern "C" fn dispatch(id: u32, regs: *const u64, stack: *const u64) -> Returned {
    let run = std::panic::AssertUnwindSafe(|| unsafe { enter(id as usize, regs, stack) });
    // A panic cannot unwind into C.
    std::panic::catch_unwind(run).unwrap_or_else(|_| std::process::abort())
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
    #[cfg(not(windows))]
    {
        let (mut gprs, mut fprs, mut spilled) = (0, 0, 0);
        for (word, &code) in words[1..].iter_mut().zip(&arguments) {
            *word = unsafe {
                if code & FLOATING != 0 && fprs < 8 {
                    fprs += 1;
                    *regs.add(5 + fprs)
                } else if code & FLOATING == 0 && gprs < 6 {
                    gprs += 1;
                    *regs.add(gprs - 1)
                } else {
                    spilled += 1;
                    *stack.add(spilled - 1)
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
    if result & FLOATING != 0 {
        let float = if result & 15 == 4 { raw & 0xffff_ffff } else { raw };
        Returned { int: 0, float }
    } else {
        Returned { int: super::ffi::extend(result, raw), float: 0 }
    }
}

const STUB_BYTES: usize = 32;
const PAGE: usize = 4096;
const STUBS_PER_PAGE: usize = PAGE / STUB_BYTES;

static PAGES: Mutex<Vec<usize>> = Mutex::new(Vec::new());

/// The entry stub of callback ID, mapping a new page of stubs when needed.
/// Pages are written, then made executable, and never unmapped: C may
/// keep an entry after it is freed, and a reused identity reuses its stub.
#[cfg(all(any(target_os = "linux", windows), target_arch = "x86_64"))]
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
        bytes.fill(0xcc);
        let common = egcl_callback_entry as *const () as u64;
        for k in 0..STUBS_PER_PAGE {
            let identity = u32::try_from(first + k).ok()?;
            let at = &mut bytes[k * STUB_BYTES..];
            // mov r11d,identity; movabs r10,common; jmp r10
            at[..2].copy_from_slice(&[0x41, 0xbb]);
            at[2..6].copy_from_slice(&identity.to_le_bytes());
            at[6..8].copy_from_slice(&[0x49, 0xba]);
            at[8..16].copy_from_slice(&common.to_le_bytes());
            at[16..19].copy_from_slice(&[0x41, 0xff, 0xe2]);
        }
        if unsafe { super::mprotect(page, PAGE, super::RX) } != 0 {
            unsafe { super::munmap(page, PAGE) };
            return None;
        }
        pages.push(page as usize);
    }
    Some(pages[id / STUBS_PER_PAGE] + id % STUBS_PER_PAGE * STUB_BYTES)
}

#[cfg(not(all(any(target_os = "linux", windows), target_arch = "x86_64")))]
fn stub(_id: usize) -> Option<usize> {
    None
}

#[cfg(all(any(target_os = "linux", windows), target_arch = "x86_64"))]
unsafe extern "C" {
    fn egcl_callback_entry();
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
