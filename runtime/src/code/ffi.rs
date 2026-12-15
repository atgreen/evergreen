// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Foreign memory, libraries and scalar C calls for the EGCL-FFI package.
//!
//! Lisp marshals every value to raw bits before it reaches this module:
//! integers as two's-complement words and floats as their IEEE bits. The
//! runtime only moves bits between Lisp integers, C memory and registers,
//! so no Lisp object is live across a foreign call and nothing here can
//! collect. A call that re-enters Lisp needs callbacks (eg2-6i0.4).
//!
//! A type code is a byte: bits 0-3 the size in bytes (0 for void), bit 4
//! set for a signed integer and bit 5 set for a float or double.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use crate::bignum::Int;
use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::{Mutex, OnceLock};

unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(p: *mut c_void);
    fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
    fn dlclose(handle: *mut c_void) -> i32;
}

const SIGNED: u8 = 16;
const FLOATING: u8 = 32;
const RTLD_NOW: i32 = 2;
const RTLD_GLOBAL: i32 = 0x100;

/// Owned allocations by identity. Identities are never reused, so a pointer
/// derived from a freed block stays invalid after the address is recycled.
#[derive(Default)]
struct Allocations {
    next: usize,
    live: HashMap<usize, (usize, usize)>,
    by_base: HashMap<usize, usize>,
}

fn allocations() -> std::sync::MutexGuard<'static, Allocations> {
    static TABLE: OnceLock<Mutex<Allocations>> = OnceLock::new();
    let table = TABLE.get_or_init(Default::default);
    table.lock().unwrap_or_else(|e| e.into_inner())
}

/// Libraries this process opened, so a handle from a saved image or a
/// closed library is rejected rather than passed to the loader.
fn libraries() -> std::sync::MutexGuard<'static, HashMap<usize, usize>> {
    static TABLE: OnceLock<Mutex<HashMap<usize, usize>>> = OnceLock::new();
    let table = TABLE.get_or_init(Default::default);
    table.lock().unwrap_or_else(|e| e.into_inner())
}

fn loader_error() -> String {
    let p = unsafe { dlerror() };
    if p.is_null() {
        "dynamic loader failure".into()
    } else {
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

/// The low 64 bits of a Lisp integer, as C sees a value of any width.
fn word(v: usize) -> Option<u64> {
    let n = unsafe { crate::data::integer(v) }?;
    let wide = n.to_i128()?;
    (-(1i128 << 63)..1i128 << 64).contains(&wide).then_some(wide as u64)
}

fn size_of(code: u8) -> Option<usize> {
    match (code & 15, code & FLOATING != 0) {
        (s @ (1 | 2 | 4 | 8), false) => Some(s as usize),
        (4 | 8, true) => Some((code & 15) as usize),
        _ => None,
    }
}

/// Extend RAW to 64 bits by the type's width and signedness.
fn extend(code: u8, raw: u64) -> u64 {
    let bits = 8 * (code & 15) as u32;
    if bits == 0 || bits == 64 {
        return raw;
    }
    let low = raw & ((1u64 << bits) - 1);
    if code & SIGNED != 0 && low >> (bits - 1) & 1 == 1 {
        low | !((1u64 << bits) - 1)
    } else {
        low
    }
}

/// The Lisp integer for raw bits of type CODE: signed types are negative
/// when their sign bit is set, everything else is unsigned.
fn result_integer(exec: &mut Execution, code: u8, raw: u64) -> usize {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let raw = extend(code, raw);
    let n = if code & SIGNED != 0 {
        Int::from_i128(raw as i64 as i128)
    } else {
        Int::from_i128(raw as i128)
    };
    let value = crate::data::integer_value(&mut heap.objects, &n);
    allocation_result(exec, value, heap.objects.due())
}

/// A string argument, whether a heap string or a compiled literal.
fn text(exec: &Execution, v: usize) -> Option<String> {
    let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    heap.string_value(v)
        .or_else(|| literals.iter().find(|s| s.tagged() == v).map(PackedString::text))
}

fn reply(exec: &mut Execution, result: Result<usize, String>) -> usize {
    match result {
        Ok(word) => word,
        Err(message) => {
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            let value = heap.string(&message);
            allocation_result(exec, value, heap.objects.due())
        }
    }
}

/// Runtime mode 35. ARGS starts with a fixnum operation:
///
/// | op | arguments | result |
/// |----|-----------|--------|
/// | 0 | bytes | identity, or NIL when malloc fails |
/// | 1 | identity | base address of a live allocation, or NIL |
/// | 2 | identity | T when freed, or NIL when not live |
/// | 3 | identity, address, bytes | T when the range lies in the live block |
/// | 4 | address, code | raw value as an integer |
/// | 5 | address, code, bits | T |
/// | 6 | path | handle, or the loader's message |
/// | 7 | handle | T, or a message |
/// | 8 | handle or 0, name | address, or NIL |
/// | 9 | function, descriptor octets | raw result as an integer |
/// | 10 | base address | T when freed, or NIL when not owned |
/// | 11 | embedded library name, symbol name | address, or NIL |
///
/// # Safety
/// The words are live tagged values from a native frame. Operations 4, 5
/// and 9 trust the address and signature the Lisp caller supplies.
pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    let fixnum = |v: usize| (v & 1 == 0).then_some((v as isize >> 1) as i64);
    let Some((&op, args)) = args.split_first() else {
        exec.pending = exec.type_error;
        return 0;
    };
    let truth = |exec: &Execution, b: bool| if b { 2 } else { exec.nil };
    match (fixnum(op), args) {
        (Some(0), &[bytes]) => {
            let Some(bytes) = fixnum(bytes).and_then(|n| usize::try_from(n).ok()) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let base = unsafe { malloc(bytes.max(1)) } as usize;
            if base == 0 {
                return exec.nil;
            }
            let mut table = allocations();
            table.next += 1;
            let id = table.next;
            table.live.insert(id, (base, bytes));
            table.by_base.insert(base, id);
            id << 1
        }
        (Some(1), &[id]) => {
            let base = fixnum(id)
                .and_then(|id| allocations().live.get(&(id as usize)).map(|e| e.0));
            match base {
                Some(base) => result_integer(exec, 8, base as u64),
                None => exec.nil,
            }
        }
        // Free by identity (2) or, for a pointer read back from foreign
        // memory that kept only its address, by a block's base (10).
        (Some(op @ (2 | 10)), &[key]) => {
            let mut table = allocations();
            let id = if op == 2 {
                fixnum(key).map(|id| id as usize)
            } else {
                word(key).and_then(|base| table.by_base.get(&(base as usize)).copied())
            };
            match id.and_then(|id| table.live.remove(&id)) {
                Some((base, _)) => {
                    table.by_base.remove(&base);
                    drop(table);
                    unsafe { free(base as *mut c_void) };
                    2
                }
                None => exec.nil,
            }
        }
        (Some(3), &[id, address, bytes]) => {
            let table = allocations();
            let ok = (|| {
                let (base, size) = *table.live.get(&(fixnum(id)? as usize))?;
                let address = word(address)? as usize;
                let end = address.checked_add(usize::try_from(fixnum(bytes)?).ok()?)?;
                Some(address >= base && end <= base + size)
            })()
            .unwrap_or(false);
            drop(table);
            truth(exec, ok)
        }
        (Some(4), &[address, code]) => {
            let (Some(address), Some(code)) = (word(address), fixnum(code)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let code = code as u8;
            let Some(size) = size_of(code) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let p = address as *const u8;
            let raw = unsafe {
                match size {
                    1 => p.read() as u64,
                    2 => p.cast::<u16>().read_unaligned() as u64,
                    4 => p.cast::<u32>().read_unaligned() as u64,
                    _ => p.cast::<u64>().read_unaligned(),
                }
            };
            let code = if code & FLOATING != 0 { code & 15 } else { code };
            result_integer(exec, code, raw)
        }
        (Some(5), &[address, code, bits]) => {
            let (Some(address), Some(code), Some(bits)) = (word(address), fixnum(code), word(bits))
            else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(size) = size_of(code as u8) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let p = address as *mut u8;
            unsafe {
                match size {
                    1 => p.write(bits as u8),
                    2 => p.cast::<u16>().write_unaligned(bits as u16),
                    4 => p.cast::<u32>().write_unaligned(bits as u32),
                    _ => p.cast::<u64>().write_unaligned(bits),
                }
            }
            2
        }
        (Some(6), &[path]) => {
            let result = (|| {
                let path = text(exec, path).ok_or("library path must be a string")?;
                let path = CString::new(path).map_err(|_| "NUL in library path")?;
                super::embedded::STARTED.store(true, std::sync::atomic::Ordering::Release);
                let handle = unsafe { dlopen(path.as_ptr(), RTLD_NOW | RTLD_GLOBAL) } as usize;
                if handle == 0 {
                    return Err(loader_error());
                }
                *libraries().entry(handle).or_default() += 1;
                Ok(handle)
            })();
            match result {
                Ok(handle) => result_integer(exec, 8, handle as u64),
                Err(message) => reply(exec, Err(message.to_string())),
            }
        }
        (Some(7), &[handle]) => {
            let result = (|| {
                let handle = word(handle).ok_or("invalid library handle")? as usize;
                let mut table = libraries();
                let count = table.get_mut(&handle).ok_or("library is not open")?;
                *count -= 1;
                if *count == 0 {
                    table.remove(&handle);
                }
                drop(table);
                if unsafe { dlclose(handle as *mut c_void) } != 0 {
                    return Err(loader_error());
                }
                Ok(2)
            })();
            reply(exec, result.map_err(|e| e.to_string()))
        }
        (Some(8), &[handle, name]) => {
            let address = (|| {
                let handle = word(handle)? as usize;
                if handle != 0 && !libraries().contains_key(&handle) {
                    return None;
                }
                let name = CString::new(text(exec, name)?).ok()?;
                // RTLD_DEFAULT is a null handle on glibc and musl.
                Some(unsafe { dlsym(handle as *mut c_void, name.as_ptr()) } as usize)
                    .filter(|&p| p != 0)
            })();
            match address {
                Some(p) => result_integer(exec, 8, p as u64),
                None => exec.nil,
            }
        }
        (Some(11), &[library, name]) => {
            let address = text(exec, library)
                .zip(text(exec, name))
                .and_then(|(library, name)| super::embedded::address(&library, &name));
            match address {
                Some(p) => result_integer(exec, 8, p as u64),
                None => exec.nil,
            }
        }
        (Some(9), &[function, descriptor]) => {
            let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
            let call = (|| {
                let function = word(function).filter(|&f| f != 0)?;
                let call = Call::decode(heap.objects.octet_slice(descriptor)?)?;
                Some((function, call))
            })();
            let Some((function, call)) = call else {
                exec.pending = exec.type_error;
                return 0;
            };
            let Some(raw) = (unsafe { call.invoke(function as usize) }) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let code = if call.result & FLOATING != 0 { call.result & 15 } else { call.result };
            result_integer(exec, code, raw)
        }
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

/// A decoded call descriptor: result code, fixed count when variadic, and
/// each argument's code with its raw bits.
struct Call {
    result: u8,
    fixed: Option<usize>,
    arguments: Vec<(u8, u64)>,
}

/// Arguments beyond this are rejected; C guarantees at least 127.
const MAX_ARGUMENTS: usize = 256;

impl Call {
    /// Layout: result code, a 16-bit little-endian fixed count (0xffff when
    /// not variadic), a reserved byte, then nine bytes per argument: its
    /// code and its little-endian bits.
    fn decode(bytes: &[u8]) -> Option<Self> {
        let (head, rest) = bytes.split_at_checked(4)?;
        if rest.len() % 9 != 0 || rest.len() / 9 > MAX_ARGUMENTS {
            return None;
        }
        let result = head[0];
        if result != 0 {
            size_of(result)?;
        }
        let fixed = match u16::from_le_bytes([head[1], head[2]]) {
            0xffff => None,
            n => Some(n as usize),
        };
        let arguments = rest
            .chunks_exact(9)
            .map(|c| Some((c[0], u64::from_le_bytes(c[1..9].try_into().ok()?))))
            .collect::<Option<Vec<_>>>()?;
        if fixed.is_some_and(|n| n > arguments.len()) {
            return None;
        }
        for &(code, _) in &arguments {
            size_of(code)?;
        }
        Some(Self {
            result,
            fixed,
            arguments,
        })
    }

    fn variadic(&self, position: usize) -> bool {
        self.fixed.is_some_and(|n| position >= n)
    }

    /// The register and stack contents for this target, then the call.
    ///
    /// # Safety
    /// FUNCTION must have this C signature.
    unsafe fn invoke(&self, function: usize) -> Option<u64> {
        let mut frame = Frame::default();
        let mut stack = Vec::new();
        self.place(&mut frame, &mut stack)?;
        frame.stack = stack.as_ptr();
        frame.count = stack.len() as u64;
        unsafe { egcl_ffi_call(function, &mut frame) };
        Some(self.result_bits(&frame))
    }
}

/// The trampoline's view of one call. Every target uses the same layout;
/// each uses only the registers its ABI has.
#[repr(C)]
struct Frame {
    gpr: [u64; 8],
    fpr: [u64; 13],
    stack: *const u64,
    count: u64,
    vector: u64,
    ret: u64,
    fret: u64,
}

impl Default for Frame {
    fn default() -> Self {
        Self {
            gpr: [0; 8],
            fpr: [0; 13],
            stack: std::ptr::null(),
            count: 0,
            vector: 0,
            ret: 0,
            fret: 0,
        }
    }
}

const _: () = {
    assert!(std::mem::offset_of!(Frame, fpr) == 64);
    assert!(std::mem::offset_of!(Frame, stack) == 168);
    assert!(std::mem::offset_of!(Frame, count) == 176);
    assert!(std::mem::offset_of!(Frame, vector) == 184);
    assert!(std::mem::offset_of!(Frame, ret) == 192);
    assert!(std::mem::offset_of!(Frame, fret) == 200);
};

unsafe extern "C" {
    fn egcl_ffi_call(function: usize, frame: *mut Frame);
}

/// The bits of a float argument as a double, for the variadic promotion
/// and for registers that hold only doubles.
fn widen(raw: u64) -> u64 {
    f64::from(f32::from_bits(raw as u32)).to_bits()
}

/// The argument's bits, after the C default promotion in a variadic tail.
fn promoted(call: &Call, position: usize, code: u8, raw: u64) -> (u8, u64) {
    if code == FLOATING | 4 && call.variadic(position) {
        (FLOATING | 8, widen(raw))
    } else if code & FLOATING != 0 {
        (code, raw)
    } else {
        (code, extend(code, raw))
    }
}

#[cfg(target_arch = "x86_64")]
impl Call {
    /// System V: integers fill six GPRs and floats eight XMM registers,
    /// independently, and the rest go to the stack in order. AL carries
    /// the number of vector registers for a variadic callee.
    fn place(&self, frame: &mut Frame, stack: &mut Vec<u64>) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        for (position, &(code, raw)) in self.arguments.iter().enumerate() {
            let (code, raw) = promoted(self, position, code, raw);
            if code & FLOATING != 0 && fprs < 8 {
                frame.fpr[fprs] = raw;
                fprs += 1;
            } else if code & FLOATING == 0 && gprs < 6 {
                frame.gpr[gprs] = raw;
                gprs += 1;
            } else {
                stack.push(raw);
            }
        }
        frame.vector = fprs as u64;
        Some(())
    }

    fn result_bits(&self, frame: &Frame) -> u64 {
        if self.result & FLOATING != 0 { frame.fret } else { frame.ret }
    }
}

#[cfg(target_arch = "x86_64")]
std::arch::global_asm!(
    ".text",
    ".globl egcl_ffi_call",
    ".type egcl_ffi_call, @function",
    "egcl_ffi_call:",
    ".cfi_startproc",
    "push rbp",
    ".cfi_def_cfa_offset 16",
    ".cfi_offset rbp, -16",
    "mov rbp, rsp",
    ".cfi_def_cfa_register rbp",
    "push rbx",
    "push r12",
    ".cfi_offset rbx, -24",
    ".cfi_offset r12, -32",
    "mov rbx, rsi",
    "mov r11, rdi",
    "mov rcx, [rbx + 176]",
    "lea rax, [rcx * 8]",
    "sub rsp, rax",
    "and rsp, -16",
    "mov rsi, [rbx + 168]",
    "xor edx, edx",
    "2:",
    "cmp rdx, rcx",
    "jae 3f",
    "mov rax, [rsi + rdx * 8]",
    "mov [rsp + rdx * 8], rax",
    "inc rdx",
    "jmp 2b",
    "3:",
    "movq xmm0, [rbx + 64]",
    "movq xmm1, [rbx + 72]",
    "movq xmm2, [rbx + 80]",
    "movq xmm3, [rbx + 88]",
    "movq xmm4, [rbx + 96]",
    "movq xmm5, [rbx + 104]",
    "movq xmm6, [rbx + 112]",
    "movq xmm7, [rbx + 120]",
    "mov rdi, [rbx]",
    "mov rsi, [rbx + 8]",
    "mov rdx, [rbx + 16]",
    "mov rcx, [rbx + 24]",
    "mov r8, [rbx + 32]",
    "mov r9, [rbx + 40]",
    "mov rax, [rbx + 184]",
    "call r11",
    "mov [rbx + 192], rax",
    "movq [rbx + 200], xmm0",
    "lea rsp, [rbp - 16]",
    "pop r12",
    "pop rbx",
    "pop rbp",
    ".cfi_def_cfa rsp, 8",
    "ret",
    ".cfi_endproc",
    ".size egcl_ffi_call, . - egcl_ffi_call",
);

#[cfg(target_arch = "aarch64")]
impl Call {
    /// AAPCS64 as Linux and Android use it: integers fill x0-x7 and floats
    /// v0-v7, independently. The rest take eight-byte stack slots in order,
    /// including the variadic tail.
    fn place(&self, frame: &mut Frame, stack: &mut Vec<u64>) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        for (position, &(code, raw)) in self.arguments.iter().enumerate() {
            let (code, raw) = promoted(self, position, code, raw);
            if code & FLOATING != 0 && fprs < 8 {
                frame.fpr[fprs] = raw;
                fprs += 1;
            } else if code & FLOATING == 0 && gprs < 8 {
                frame.gpr[gprs] = raw;
                gprs += 1;
            } else {
                stack.push(raw);
            }
        }
        Some(())
    }

    fn result_bits(&self, frame: &Frame) -> u64 {
        if self.result & FLOATING != 0 { frame.fret } else { frame.ret }
    }
}

#[cfg(target_arch = "aarch64")]
std::arch::global_asm!(
    ".text",
    ".globl egcl_ffi_call",
    ".type egcl_ffi_call, %function",
    "egcl_ffi_call:",
    ".cfi_startproc",
    "stp x29, x30, [sp, #-32]!",
    ".cfi_def_cfa_offset 32",
    ".cfi_offset x29, -32",
    ".cfi_offset x30, -24",
    "mov x29, sp",
    ".cfi_def_cfa_register x29",
    "stp x19, x20, [sp, #16]",
    ".cfi_offset x19, -16",
    ".cfi_offset x20, -8",
    "mov x19, x1",
    "mov x16, x0",
    "ldr x9, [x19, #176]",
    "lsl x10, x9, #3",
    "add x10, x10, #15",
    "and x10, x10, #-16",
    "sub sp, sp, x10",
    "ldr x11, [x19, #168]",
    "mov x12, #0",
    "2:",
    "cmp x12, x9",
    "b.hs 3f",
    "ldr x13, [x11, x12, lsl #3]",
    "str x13, [sp, x12, lsl #3]",
    "add x12, x12, #1",
    "b 2b",
    "3:",
    "ldp d0, d1, [x19, #64]",
    "ldp d2, d3, [x19, #80]",
    "ldp d4, d5, [x19, #96]",
    "ldp d6, d7, [x19, #112]",
    "ldp x0, x1, [x19]",
    "ldp x2, x3, [x19, #16]",
    "ldp x4, x5, [x19, #32]",
    "ldp x6, x7, [x19, #48]",
    "blr x16",
    "str x0, [x19, #192]",
    "str d0, [x19, #200]",
    "mov sp, x29",
    "ldp x19, x20, [sp, #16]",
    "ldp x29, x30, [sp], #32",
    ".cfi_def_cfa sp, 0",
    "ret",
    ".cfi_endproc",
    ".size egcl_ffi_call, . - egcl_ffi_call",
);

#[cfg(target_arch = "powerpc64")]
impl Call {
    /// ELFv2: every argument owns the parameter-save doubleword at its
    /// position, and the first eight of those travel in r3-r10. Floats
    /// also take the next of f1-f13, as doubles, and leave their GPR
    /// unused unless the callee is variadic, which reads the save area.
    fn place(&self, frame: &mut Frame, stack: &mut Vec<u64>) -> Option<()> {
        let mut fprs = 0;
        for (position, &(code, raw)) in self.arguments.iter().enumerate() {
            let (code, raw) = promoted(self, position, code, raw);
            let mut slot = code & FLOATING == 0;
            if code & FLOATING != 0 {
                if fprs < 13 {
                    frame.fpr[fprs] = if code & 15 == 4 { widen(raw) } else { raw };
                    fprs += 1;
                    slot = self.variadic(position);
                } else {
                    slot = true;
                }
            }
            if position < 8 {
                if slot {
                    frame.gpr[position] = raw;
                }
            } else {
                stack.resize(position - 7, 0);
                if slot {
                    stack[position - 8] = raw;
                }
            }
        }
        Some(())
    }

    /// The result FPR holds a double even for a float result.
    fn result_bits(&self, frame: &Frame) -> u64 {
        match self.result {
            r if r == FLOATING | 4 => (f64::from_bits(frame.fret) as f32).to_bits() as u64,
            r if r & FLOATING != 0 => frame.fret,
            _ => frame.ret,
        }
    }
}

// build.rs assembles egcl_ffi_call for ppc64le from entry-ppc64le.S.

#[cfg(target_arch = "s390x")]
impl Call {
    /// s390x ELF: integers fill r2-r6 and floats f0, f2, f4 and f6, with
    /// independent counters. The rest take stack doublewords in order. A
    /// float sits in the high half of its FPR and, big-endian, in the low
    /// half of its stack doubleword.
    fn place(&self, frame: &mut Frame, stack: &mut Vec<u64>) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        for (position, &(code, raw)) in self.arguments.iter().enumerate() {
            let (code, raw) = promoted(self, position, code, raw);
            let single = code == FLOATING | 4;
            if code & FLOATING != 0 && fprs < 4 {
                frame.fpr[fprs] = if single { raw << 32 } else { raw };
                fprs += 1;
            } else if code & FLOATING == 0 && gprs < 5 {
                frame.gpr[gprs] = raw;
                gprs += 1;
            } else {
                stack.push(if single { raw & 0xffff_ffff } else { raw });
            }
        }
        Some(())
    }

    fn result_bits(&self, frame: &Frame) -> u64 {
        match self.result {
            r if r == FLOATING | 4 => frame.fret >> 32,
            r if r & FLOATING != 0 => frame.fret,
            _ => frame.ret,
        }
    }
}

// The outgoing frame keeps the callee's 160-byte register save area below
// the stack words, with the back chain at its base.
#[cfg(target_arch = "s390x")]
std::arch::global_asm!(
    ".text",
    ".globl egcl_ffi_call",
    ".type egcl_ffi_call, @function",
    "egcl_ffi_call:",
    ".cfi_startproc",
    // r6 carries the fifth integer argument but is callee-saved.
    "stmg %r6, %r15, 48(%r15)",
    ".cfi_offset %r6, -112",
    ".cfi_offset %r11, -72",
    ".cfi_offset %r12, -64",
    ".cfi_offset %r13, -56",
    ".cfi_offset %r14, -48",
    ".cfi_offset %r15, -40",
    "lgr %r11, %r15",
    ".cfi_def_cfa_register %r11",
    "lgr %r12, %r3",
    "lgr %r13, %r2",
    "lg %r1, 176(%r12)",
    "sllg %r0, %r1, 3",
    "aghi %r0, 160 + 7",
    "nill %r0, 0xfff8",
    "lgr %r4, %r15",
    "sgr %r4, %r0",
    "stg %r11, 0(%r4)",
    "lgr %r15, %r4",
    "lg %r4, 168(%r12)",
    "lghi %r5, 0",
    "2:",
    "clgr %r5, %r1",
    "jhe 3f",
    "sllg %r3, %r5, 3",
    "lg %r0, 0(%r3, %r4)",
    "stg %r0, 160(%r3, %r15)",
    "aghi %r5, 1",
    "j 2b",
    "3:",
    "ld %f0, 64(%r12)",
    "ld %f2, 72(%r12)",
    "ld %f4, 80(%r12)",
    "ld %f6, 88(%r12)",
    "lmg %r2, %r6, 0(%r12)",
    "basr %r14, %r13",
    "stg %r2, 192(%r12)",
    "std %f0, 200(%r12)",
    "lmg %r6, %r15, 48(%r11)",
    ".cfi_restore %r11",
    "br %r14",
    ".cfi_endproc",
    ".size egcl_ffi_call, . - egcl_ffi_call",
);

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" fn mixed(a: i8, b: f64, c: u16, d: f32, e: i64) -> f64 {
        a as f64 + b + c as f64 + d as f64 + e as f64
    }

    #[allow(clippy::too_many_arguments)]
    unsafe extern "C" fn many(
        a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32,
        x0: f64, x1: f64, x2: f64, x3: f64, x4: f64, x5: f64, x6: f64, x7: f64, x8: f64,
        x9: f64, x10: f64, x11: f64, x12: f64, x13: f64, x14: f32,
    ) -> i64 {
        let ints = [a, b, c, d, e, f, g, h, i, j];
        let floats = [x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14 as f64];
        let mut sum = 0i64;
        for (k, v) in ints.iter().enumerate() {
            sum += (k as i64 + 1) * *v as i64;
        }
        for (k, v) in floats.iter().enumerate() {
            sum += (k as i64 + 1) * 100 * *v as i64;
        }
        sum
    }

    unsafe extern "C" fn narrow() -> i8 {
        -3
    }

    unsafe extern "C" fn single(x: f32) -> f32 {
        x * 2.0
    }

    fn descriptor(result: u8, fixed: Option<u16>, args: &[(u8, u64)]) -> Vec<u8> {
        let mut bytes = vec![result];
        bytes.extend(fixed.unwrap_or(0xffff).to_le_bytes());
        bytes.push(0);
        for &(code, bits) in args {
            bytes.push(code);
            bytes.extend(bits.to_le_bytes());
        }
        bytes
    }

    fn call(function: usize, result: u8, fixed: Option<u16>, args: &[(u8, u64)]) -> u64 {
        let call = Call::decode(&descriptor(result, fixed, args)).unwrap();
        unsafe { call.invoke(function) }.unwrap()
    }

    const I8: u8 = 1 | SIGNED;
    const U16: u8 = 2;
    const I32: u8 = 4 | SIGNED;
    const I64: u8 = 8 | SIGNED;
    const F32: u8 = 4 | FLOATING;
    const F64: u8 = 8 | FLOATING;

    #[test]
    fn mixed_scalars_reach_their_registers() {
        let args = [
            (I8, (-5i64) as u64),
            (F64, 1.5f64.to_bits()),
            (U16, 65535),
            (F32, 2.5f32.to_bits() as u64),
            (I64, (-1000i64) as u64),
        ];
        let raw = call(mixed as *const () as usize, F64, None, &args);
        assert_eq!(f64::from_bits(raw), -5.0 + 1.5 + 65535.0 + 2.5 - 1000.0);
    }

    #[test]
    fn arguments_overflow_to_the_stack() {
        let mut args: Vec<(u8, u64)> = (1..=10).map(|v| (I32, v as u64)).collect();
        args.extend((1..=14).map(|v| (F64, (v as f64).to_bits())));
        args.push((F32, 15.0f32.to_bits() as u64));
        let expected: i64 = (1..=10).map(|k| k * k).sum::<i64>()
            + (1..=15).map(|k| k * 100 * k).sum::<i64>();
        assert_eq!(call(many as *const () as usize, I64, None, &args) as i64, expected);
    }

    #[test]
    fn narrow_results_extend_and_singles_round_trip() {
        assert_eq!(extend(I8, call(narrow as *const () as usize, I8, None, &[])) as i64, -3);
        let raw = call(single as *const () as usize, F32, None, &[(F32, 1.25f32.to_bits() as u64)]);
        assert_eq!(f32::from_bits(raw as u32), 2.5);
    }

    #[test]
    fn variadic_calls_promote_floats() {
        unsafe extern "C" {
            fn snprintf(buf: *mut c_char, n: usize, format: *const c_char, ...) -> i32;
        }
        let mut buffer = [0u8; 64];
        let format = c"%d %.2f %.1f %ld %s";
        let text = c"ok";
        let args = [
            (8, buffer.as_mut_ptr() as u64),
            (8, 64),
            (8, format.as_ptr() as u64),
            (I32, 7),
            (F64, 3.25f64.to_bits()),
            (F32, 0.5f32.to_bits() as u64),
            (I64, (-9i64) as u64),
            (8, text.as_ptr() as u64),
        ];
        let n = call(snprintf as *const () as usize, I32, Some(3), &args);
        let text = CStr::from_bytes_until_nul(&buffer).unwrap().to_str().unwrap();
        assert_eq!(text, "7 3.25 0.5 -9 ok");
        assert_eq!(n as usize, text.len());
    }

    #[test]
    fn malformed_descriptors_are_rejected() {
        assert!(Call::decode(&[0, 0xff, 0xff]).is_none());
        assert!(Call::decode(&descriptor(3, None, &[])).is_none());
        assert!(Call::decode(&descriptor(0, Some(2), &[(I32, 0)])).is_none());
        assert!(Call::decode(&descriptor(0, None, &[(0, 0)])).is_none());
    }
}
