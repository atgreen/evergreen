// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Foreign memory, libraries and scalar C calls for the EGCL-FFI package.
//!
//! Lisp marshals every value to raw bits before it reaches this module:
//! integers as two's-complement words and floats as their IEEE bits. The
//! runtime only moves bits between Lisp integers, C memory and registers,
//! with Lisp keeping borrowed nonmoving buffers rooted across calls.
//! A call that re-enters Lisp needs callbacks (eg2-6i0.4).
//! Buffered calls (operation 12) read each argument from foreign storage
//! and write the result to foreign storage, so structures and unions pass
//! by value under each target's aggregate rules.
//!
//! A type code is a byte: bits 0-3 the size in bytes (0 for void), bit 4
//! set for a signed integer and bit 5 set for a float or double.
use super::{ConsSpace, Execution, PackedString, allocation_result};
use crate::bignum::Int;
use std::collections::HashMap;
#[cfg(any(unix, test))]
use std::ffi::CStr;
use std::ffi::{CString, c_char, c_void};
use std::sync::{Mutex, OnceLock};

#[cfg(not(target_family = "wasm"))]
unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(p: *mut c_void);
}
#[cfg(target_family = "wasm")]
use super::wasm::{dlclose, dlopen, dlsym, free, loader_error, malloc};
#[cfg(windows)]
use super::windows::{dlclose, dlopen, dlsym};
#[cfg(unix)]
unsafe extern "C" {
    fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
    fn dlclose(handle: *mut c_void) -> i32;
}

#[cfg(target_family = "wasm")]
const WCHAR: usize = 4;
#[cfg(not(target_family = "wasm"))]
const WCHAR: usize = std::mem::size_of::<libc::wchar_t>();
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

#[cfg(windows)]
fn loader_error() -> String {
    std::io::Error::last_os_error().to_string()
}
#[cfg(unix)]
fn loader_error() -> String {
    let p = unsafe { dlerror() };
    if p.is_null() {
        "dynamic loader failure".into()
    } else {
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

/// Make the C math library global once, as SBCL's runtime does, so a
/// library that uses it without linking it still loads. Where libm is
/// part of libc the call simply fails.
#[cfg(unix)]
fn preload_libm() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        for name in [c"libm.so.6", c"libm.so"] {
            if !unsafe { dlopen(name.as_ptr(), RTLD_NOW | RTLD_GLOBAL) }.is_null() {
                break;
            }
        }
    });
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
pub(super) fn extend(code: u8, raw: u64) -> u64 {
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
/// | 12 | function, buffered descriptor octets | T, after writing the result |
/// | 13 | | the result of a call 9 or 12 deferred to the thread's park |
/// | 14 | [errno] | errno after this thread's last call 9 or 12, set first if given |
/// | 15 | | #(sizeof(long) sizeof(wchar_t) sizeof(size_t) char-signed-p) |
/// | 16 | result code, argument code octets | callback identity, or NIL without callbacks |
/// | 17 | callback identity | its C entry address, or NIL when freed |
/// | 18 | callback identity | T when freed, 0 while it runs, NIL when not live |
/// | 19 | callback identity [, text] | records TEXT, or takes the recorded failure text or NIL |
/// | 25 | | failure text of this thread's last call 9 or 12, or NIL, clearing it |
/// | 20 | EGCL-POSIX call (posix.rs) | |
/// | 21 | Unicode names (unicode.rs) | |
/// | 22 | EGCL-TERMINAL (terminal.rs) | |
/// | 23 | EGCL-PROFILE sampler (sampler.rs) | |
/// | 24 | EGCL-EXT processes (process.rs) | |
/// | 26 | length | zeroed nonmoving octet vector |
/// | 28 | request (lisp/javascript.lisp) | JavaScript's answer, a string; WebAssembly only |
/// | 29 | simple numeric vector, start, end | JavaScript's number for a copy, or NIL for other vectors; WebAssembly only |
/// | 30 | simple numeric vector, start, JavaScript's number for a typed array | how many elements it copied to the vector, or NIL if the element types differ or they do not fit; WebAssembly only |
/// | 27 | vector, scalar code | stable native data address, or NIL to copy |
///
/// Calls 9 and 12 start the callee with errno as operation 14 reports it
/// and save errno as the callee left it before any other code runs, so
/// neither the collector nor the runtime can replace it.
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
        // EGCL-POSIX: Unix calls that report their own errno.
        #[cfg(any(unix, target_family = "wasm"))]
        (Some(20), args) => unsafe { super::posix::operation(exec, args) },
        // Child processes for EGCL-EXT:LAUNCH-PROGRAM.
        (Some(24), args) => unsafe { super::process::operation(exec, args) },
        // CHAR-NAME and NAME-CHAR beyond the control characters.
        (Some(21), args) => unsafe { super::unicode::operation(exec, args) },
        // EGCL-TERMINAL: raw mode, window size, resizes and raw reads.
        #[cfg(any(unix, target_family = "wasm"))]
        (Some(22), args) => unsafe { super::terminal::operation(exec, args) },
        // EGCL-PROFILE: the statistical profiler.
        (Some(23), args) => unsafe { super::sampler::operation(exec, args) },
        (Some(26), &[len]) => {
            let Some(n @ 0..=0xffff_fffd) = fixnum(len) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let objects = unsafe { &mut (*exec.heap.cast::<ConsSpace>()).objects };
            allocation_result(exec, objects.shareable_octets(n as usize), objects.due())
        }
        (Some(27), &[v, code]) => {
            let objects = unsafe { &(*exec.heap.cast::<ConsSpace>()).objects };
            match unsafe { super::packed::foreign_data(objects, v, code >> 1) } {
                Some(address) => result_integer(exec, 8, address as u64),
                None => exec.nil,
            }
        }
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
            let raw = unsafe { read(address as *const u8, size) };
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
            unsafe { write(address as *mut u8, size, bits) };
            2
        }
        (Some(6), &[path]) => {
            let result = (|| {
                let path = text(exec, path).ok_or("library path must be a string")?;
                let path = CString::new(path).map_err(|_| "NUL in library path")?;
                super::embedded::STARTED.store(true, std::sync::atomic::Ordering::Release);
                #[cfg(unix)]
                preload_libm();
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
                // RTLD_DEFAULT is a null handle on glibc and musl, but not on macOS.
                #[cfg(target_os = "macos")]
                let handle = if handle == 0 { libc::RTLD_DEFAULT as usize } else { handle };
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
            let code = match call.result {
                Returned::Scalar(code) if code & FLOATING != 0 => code & 15,
                Returned::Scalar(code) => code,
                _ => 0,
            };
            // The decoded call owns raw words only. While other threads
            // run, make it at the next park so collections need not wait.
            let mut errno = exec.foreign_errno;
            let arguments = call.arguments.len();
            let job = Box::new(move || {
                let started = super::events::begin();
                let result = match unsafe { call.invoke_saving_errno(function as usize, &mut errno) } {
                    Some(Output::Bits(raw)) => Some((code, raw)),
                    _ => None,
                };
                super::events::finish("foreign", arguments, started);
                Called(result, errno)
            });
            match unsafe { super::team::defer_native(exec, job) } {
                None => exec.nil,
                Some(job) => {
                    let result = unsafe { super::callback::around(exec, job) };
                    called(exec, result)
                }
            }
        }
        // The result of a call deferred by operation 9 or 12.
        (Some(13), &[]) => match unsafe { super::team::take_native_result::<Called>(exec) } {
            Some(result) => called(exec, result),
            None => {
                exec.pending = exec.type_error;
                0
            }
        },
        // FOREIGN-LAST-ERROR: errno as this thread's last foreign call left
        // it. With an argument, set the saved value first; the next call
        // starts with errno set to it.
        (Some(14), args @ ([] | [_])) => {
            if let &[code] = args {
                match fixnum(code).and_then(|n| i32::try_from(n).ok()) {
                    Some(code) => exec.foreign_errno = code,
                    None => {
                        exec.pending = exec.type_error;
                        return 0;
                    }
                }
            }
            (exec.foreign_errno as isize as usize) << 1
        }
        // The C ABI of this target, as #(sizeof(long) sizeof(wchar_t)
        // sizeof(size_t) char-signed-p).
        (Some(15), &[]) => {
            let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
            let words = [
                std::mem::size_of::<std::ffi::c_long>() << 1,
                WCHAR << 1,
                std::mem::size_of::<usize>() << 1,
                if c_char::MIN != 0 { 2 } else { exec.nil },
            ];
            let value = heap.objects.vector(words.into_iter());
            allocation_result(exec, value, heap.objects.due())
        }
        (Some(12), &[function, descriptor]) => {
            let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
            let call = (|| {
                let function = word(function).filter(|&f| f != 0)?;
                let bytes = heap.objects.octet_slice(descriptor)?;
                let (call, output) = unsafe { Call::decode_buffered(bytes) }?;
                Some((function, call, output))
            })();
            let Some((function, call, output)) = call else {
                exec.pending = exec.type_error;
                return 0;
            };
            // The output buffer is foreign memory, so the job may run
            // after a collection has moved managed objects.
            let output = output as usize;
            let mut errno = exec.foreign_errno;
            let arguments = call.arguments.len();
            let job = Box::new(move || {
                let started = super::events::begin();
                let result = unsafe { call.invoke_saving_errno(function as usize, &mut errno) };
                super::events::finish("foreign", arguments, started);
                let Some(result) = result else {
                    return Called(None, errno);
                };
                let p = output as *mut u8;
                match (&call.result, result) {
                    (Returned::Scalar(code), Output::Bits(bits)) => unsafe {
                        write(p, (code & 15) as usize, bits)
                    },
                    (Returned::Aggregate(_), Output::Bytes(bytes)) => unsafe {
                        std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len())
                    },
                    _ => {}
                }
                // Raw zero: operation 13 answers 0 for a deferred call.
                Called(Some((8, 0)), errno)
            });
            let job = match unsafe { super::team::defer_native(exec, job) } {
                None => return exec.nil,
                Some(job) => job,
            };
            let Called(result, errno) = unsafe { super::callback::around(exec, job) };
            exec.foreign_errno = errno;
            if result.is_none() {
                exec.pending = exec.type_error;
                return 0;
            }
            2
        }
        // Callbacks (callback.rs): create from a result code and argument
        // code octets, entry address, free, and failure text.
        (Some(16), &[result, codes]) => {
            let heap = unsafe { &*exec.heap.cast::<ConsSpace>() };
            let codes = heap.objects.octet_slice(codes).map(<[u8]>::to_vec);
            match (fixnum(result).and_then(|r| u8::try_from(r).ok()), codes) {
                (Some(result), Some(codes)) => match super::callback::create(result, &codes) {
                    Some(id) => id << 1,
                    None => exec.nil,
                },
                _ => {
                    exec.pending = exec.type_error;
                    0
                }
            }
        }
        (Some(17), &[id]) => match fixnum(id).and_then(|id| super::callback::pointer(id as usize)) {
            Some(address) => result_integer(exec, 8, address as u64),
            None => exec.nil,
        },
        (Some(18), &[id]) => match fixnum(id).and_then(|id| super::callback::free(id as usize)) {
            Some(Ok(())) => 2,
            Some(Err(())) => 0,
            None => exec.nil,
        },
        (Some(19), &[id, ref text @ ..]) if text.len() <= 1 => {
            let text = match text {
                [] => None,
                &[t] => match self::text(exec, t) {
                    Some(t) => Some(t),
                    None => {
                        exec.pending = exec.type_error;
                        return 0;
                    }
                },
                _ => unreachable!(),
            };
            match fixnum(id).and_then(|id| super::callback::error(id as usize, text)) {
                Some(Some(message)) => reply(exec, Err(message)),
                _ => exec.nil,
            }
        }
        // EGCL-JS: one request to JavaScript.
        #[cfg(target_family = "wasm")]
        (Some(28), &[request]) => {
            let Some(request) = self::text(exec, request) else {
                exec.pending = exec.type_error;
                return 0;
            };
            let answer = unsafe { super::callback::around(exec, || super::wasm::run_javascript(&request)) };
            reply(exec, Err(answer))
        }
        // EGCL-JS: a reference to a copy of a simple numeric vector's elements.
        #[cfg(target_family = "wasm")]
        (Some(29), &[vector, start, end]) => {
            let range = fixnum(start).zip(fixnum(end)).map(|(s, e)| (s as usize, e as usize));
            match (unsafe { super::packed::elements(vector) }, range) {
                (Some((base, code, len)), Some((s, e))) if s <= e && e <= len => {
                    let size = code & 15;
                    let size = if size == 0 { 8 } else { size };
                    result_integer(exec, 8, super::wasm::share_elements(base + s * size, e - s, code) as u64)
                }
                (Some(_), _) => {
                    exec.pending = exec.type_error;
                    0
                }
                (None, _) => exec.nil,
            }
        }
        // EGCL-JS: copy a typed array's elements to a simple numeric vector.
        #[cfg(target_family = "wasm")]
        (Some(30), &[vector, start, array]) => {
            let (Some(start), Some(array)) = (fixnum(start), fixnum(array)) else {
                exec.pending = exec.type_error;
                return 0;
            };
            match unsafe { super::packed::elements(vector) } {
                Some((base, code, len)) if (0..=len as i64).contains(&(start as i64)) => {
                    let start = start as usize;
                    let size = code & 15;
                    let size = if size == 0 { 8 } else { size };
                    match super::wasm::take_elements(base + start * size, len - start, code, array as usize) {
                        Some(count) => result_integer(exec, 8, count as u64),
                        None => exec.nil,
                    }
                }
                _ => exec.nil,
            }
        }
        (Some(25), &[]) => match super::callback::take_failure() {
            Some(message) => reply(exec, Err(message)),
            None => exec.nil,
        },
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

/// A finished foreign call: the result code and raw bits, or None when
/// the call could not be made, and errno as the callee left it.
struct Called(Option<(u8, u64)>, i32);

/// Record a finished call's errno and answer its result.
fn called(exec: &mut Execution, Called(result, errno): Called) -> usize {
    exec.foreign_errno = errno;
    match result {
        Some((code, raw)) => result_integer(exec, code, raw),
        None => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(not(target_family = "wasm"))]
fn errno_location() -> *mut i32 {
    #[cfg(target_os = "linux")]
    return unsafe { libc::__errno_location() };
    #[cfg(target_os = "android")]
    return unsafe { libc::__errno() };
    #[cfg(target_os = "macos")]
    return unsafe { libc::__error() };
    #[cfg(windows)]
    {
        unsafe extern "C" {
            fn _errno() -> *mut i32;
        }
        unsafe { _errno() }
    }
}

#[cfg(not(target_family = "wasm"))]
fn get_errno() -> i32 {
    unsafe { *errno_location() }
}

#[cfg(not(target_family = "wasm"))]
unsafe fn set_errno(code: i32) {
    unsafe { *errno_location() = code };
}

/// The layout Lisp computed for a structure or union: its size, alignment
/// and every scalar leaf with its byte offset. Union members overlap.
#[derive(Clone, Debug)]
struct Shape {
    size: usize,
    leaves: Vec<(usize, u8)>,
}

impl Shape {
    /// The member type and count when every leaf is the same float type
    /// and the aggregate is an array of at most MAX of them: an AAPCS64
    /// HFA or an ELFv2 homogeneous float aggregate.
    #[cfg_attr(any(target_arch = "x86_64", target_arch = "s390x"), allow(dead_code))]
    fn homogeneous(&self, max: usize) -> Option<(u8, usize)> {
        let code = self.leaves.first()?.1;
        let width = size_of(code)?;
        let n = self.size / width;
        (code & FLOATING != 0
            && self.size.is_multiple_of(width)
            && (1..=max).contains(&n)
            && self.leaves.iter().all(|&(at, c)| c == code && at.is_multiple_of(width)))
            .then_some((code, n))
    }
}

/// One argument: raw scalar bits, or an aggregate's bytes.
#[derive(Clone, Debug)]
enum Value {
    Scalar(u8, u64),
    Aggregate(Shape, Vec<u8>),
}

#[derive(Clone, Debug)]
enum Returned {
    Void,
    Scalar(u8),
    Aggregate(Shape),
}

/// What the callee returned: scalar bits, or an aggregate's bytes.
enum Output {
    Bits(u64),
    Bytes(Vec<u8>),
}

/// A decoded call: result, fixed count when variadic, and arguments.
struct Call {
    result: Returned,
    fixed: Option<usize>,
    arguments: Vec<Value>,
}

/// Arguments beyond this are rejected; C guarantees at least 127.
const MAX_ARGUMENTS: usize = 256;
/// Larger aggregates are rejected, as are deeper or wider descriptions.
const MAX_AGGREGATE: usize = 1 << 16;
const AGGREGATE: u8 = 0xff;

/// A little reader over a descriptor.
struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn bytes(&mut self, n: usize) -> Option<&[u8]> {
        let (head, rest) = self.0.split_at_checked(n)?;
        self.0 = rest;
        Some(head)
    }
    fn u8(&mut self) -> Option<u8> {
        Some(self.bytes(1)?[0])
    }
    fn u32(&mut self) -> Option<usize> {
        Some(u32::from_le_bytes(self.bytes(4)?.try_into().ok()?) as usize)
    }
    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.bytes(8)?.try_into().ok()?))
    }
    /// The header: a reserved byte, the 16-bit fixed count or 0xffff, and
    /// another reserved byte.
    fn fixed(&mut self) -> Option<Option<usize>> {
        let head = self.bytes(4)?;
        Some(match u16::from_le_bytes([head[1], head[2]]) {
            0xffff => None,
            n => Some(n as usize),
        })
    }
    /// An aggregate's size, alignment, leaf count and leaves.
    fn shape(&mut self) -> Option<Shape> {
        let size = self.u32()?;
        let alignment = self.u32()?;
        let n = self.u32()?;
        if !(1..=MAX_AGGREGATE).contains(&size)
            || !matches!(alignment, 1 | 2 | 4 | 8)
            || size % alignment != 0
            || !(1..=MAX_AGGREGATE).contains(&n)
        {
            return None;
        }
        let leaves = (0..n)
            .map(|_| {
                let at = self.u32()?;
                let code = self.u8()?;
                (at.checked_add(size_of(code)?)? <= size).then_some((at, code))
            })
            .collect::<Option<Vec<_>>>()?;
        Some(Shape { size, leaves })
    }
}

impl Call {
    /// The scalar descriptor of operation 9: the result code in the first
    /// header byte, then nine bytes per argument: its code and its
    /// little-endian bits.
    fn decode(bytes: &[u8]) -> Option<Self> {
        let mut reader = Reader(bytes);
        let result = bytes.first().copied()?;
        let fixed = reader.fixed()?;
        let mut arguments = Vec::new();
        while !reader.0.is_empty() {
            let code = reader.u8()?;
            size_of(code)?;
            arguments.push(Value::Scalar(code, reader.u64()?));
        }
        let result = match result {
            0 => Returned::Void,
            code => {
                size_of(code)?;
                Returned::Scalar(code)
            }
        };
        Self::checked(result, fixed, arguments)
    }

    /// The buffered descriptor of operation 12: the header, then the
    /// result and each argument as a code (0xff for an aggregate) and the
    /// address of its storage, followed by an aggregate's shape. A void
    /// result has code 0. Each argument is read from its storage now.
    ///
    /// # Safety
    /// Each argument address must be readable for its type's size.
    unsafe fn decode_buffered(bytes: &[u8]) -> Option<(Self, u64)> {
        let mut reader = Reader(bytes);
        let fixed = reader.fixed()?;
        let mut entries = Vec::new();
        while !reader.0.is_empty() {
            let code = reader.u8()?;
            let address = reader.u64()?;
            let shape = if code == AGGREGATE {
                Some(reader.shape()?)
            } else {
                if code != 0 || !entries.is_empty() {
                    size_of(code)?;
                }
                None
            };
            entries.push((code, address, shape));
        }
        let mut entries = entries.into_iter();
        let (code, output, shape) = entries.next()?;
        let result = match (code, shape) {
            (0, _) => Returned::Void,
            (_, Some(shape)) => Returned::Aggregate(shape),
            (code, None) => Returned::Scalar(code),
        };
        if !matches!(result, Returned::Void) && output == 0 {
            return None;
        }
        let arguments = entries
            .map(|(code, address, shape)| {
                let p = (address != 0).then_some(address as *const u8)?;
                Some(match shape {
                    Some(shape) => {
                        let bytes = unsafe { std::slice::from_raw_parts(p, shape.size) }.to_vec();
                        Value::Aggregate(shape, bytes)
                    }
                    None => Value::Scalar(code, unsafe { read(p, size_of(code)?) }),
                })
            })
            .collect::<Option<Vec<_>>>()?;
        Some((Self::checked(result, fixed, arguments)?, output))
    }

    fn checked(result: Returned, fixed: Option<usize>, arguments: Vec<Value>) -> Option<Self> {
        (arguments.len() <= MAX_ARGUMENTS && fixed.is_none_or(|n| n <= arguments.len())).then_some(
            Self {
                result,
                fixed,
                arguments,
            },
        )
    }

    fn variadic(&self, position: usize) -> bool {
        self.fixed.is_some_and(|n| position >= n)
    }

    /// The register and stack contents for this target, then the call.
    ///
    /// # Safety
    /// FUNCTION must have this C signature.
    #[cfg(test)]
    unsafe fn invoke(&self, function: usize) -> Option<Output> {
        unsafe { self.invoke_saving_errno(function, &mut 0) }
    }

    /// As `invoke`, with C errno set to *ERRNO for the callee and *ERRNO
    /// set to errno as the callee left it, read before anything else runs.
    #[cfg(not(target_family = "wasm"))]
    unsafe fn invoke_saving_errno(&self, function: usize, errno: &mut i32) -> Option<Output> {
        let mut frame = Frame::default();
        let mut stack = Vec::new();
        // Aggregates the ABI passes by reference, and a result returned
        // through a hidden pointer, live here until the call returns.
        let mut copies = Vec::new();
        let mut hidden = match &self.result {
            Returned::Aggregate(shape) if Self::returns_in_memory(shape) => {
                Some(vec![0u64; shape.size.div_ceil(8)])
            }
            _ => None,
        };
        let address = hidden.as_mut().map(|h| h.as_mut_ptr() as u64);
        self.place(&mut frame, &mut stack, &mut copies, address)?;
        frame.stack = stack.as_ptr();
        frame.count = stack.len() as u64;
        unsafe { set_errno(*errno) };
        unsafe { egcl_ffi_call(function, &mut frame) };
        *errno = get_errno();
        drop(copies);
        Some(match &self.result {
            Returned::Void => Output::Bits(0),
            Returned::Scalar(code) => Output::Bits(Self::scalar_result(*code, &frame)),
            Returned::Aggregate(shape) => Output::Bytes(match hidden {
                Some(words) => bytes_of(&words)[..shape.size].to_vec(),
                None => Self::aggregate_result(shape, &frame),
            }),
        })
    }

    /// WebAssembly has no C functions to call. The caller reports an error.
    #[cfg(target_family = "wasm")]
    unsafe fn invoke_saving_errno(&self, _function: usize, _errno: &mut i32) -> Option<Output> {
        None
    }
}

/// Read SIZE bytes at P as an unsigned native-endian integer.
///
/// # Safety
/// P must be readable for SIZE bytes.
unsafe fn read(p: *const u8, size: usize) -> u64 {
    unsafe {
        match size {
            1 => p.read() as u64,
            2 => p.cast::<u16>().read_unaligned() as u64,
            4 => p.cast::<u32>().read_unaligned() as u64,
            _ => p.cast::<u64>().read_unaligned(),
        }
    }
}

/// Write the low SIZE bytes of BITS at P in native order.
///
/// # Safety
/// P must be writable for SIZE bytes.
unsafe fn write(p: *mut u8, size: usize, bits: u64) {
    unsafe {
        match size {
            1 => p.write(bits as u8),
            2 => p.cast::<u16>().write_unaligned(bits as u16),
            4 => p.cast::<u32>().write_unaligned(bits as u32),
            _ => p.cast::<u64>().write_unaligned(bits),
        }
    }
}

/// An aggregate's bytes as the doublewords that hold it in memory,
/// padded with zeros.
fn words(bytes: &[u8]) -> Vec<u64> {
    bytes
        .chunks(8)
        .map(|chunk| {
            let mut word = [0u8; 8];
            word[..chunk.len()].copy_from_slice(chunk);
            u64::from_ne_bytes(word)
        })
        .collect()
}

fn bytes_of(words: &[u64]) -> Vec<u8> {
    words.iter().flat_map(|w| w.to_ne_bytes()).collect()
}

/// Member K of a homogeneous float aggregate, as its raw bits.
#[cfg_attr(any(target_arch = "x86_64", target_arch = "s390x"), allow(dead_code))]
fn member(bytes: &[u8], width: usize, k: usize) -> u64 {
    unsafe { read(bytes[k * width..].as_ptr(), width) }
}

/// The trampoline's view of one call. Every target uses the same layout;
/// each uses only the registers its ABI has. XR is the AArch64 indirect
/// result register.
#[repr(C)]
struct Frame {
    gpr: [u64; 8],
    fpr: [u64; 13],
    stack: *const u64,
    count: u64,
    vector: u64,
    ret: [u64; 2],
    xr: u64,
    fret: [u64; 8],
}

impl Default for Frame {
    fn default() -> Self {
        Self {
            gpr: [0; 8],
            fpr: [0; 13],
            stack: std::ptr::null(),
            count: 0,
            vector: 0,
            ret: [0; 2],
            xr: 0,
            fret: [0; 8],
        }
    }
}

const _: () = {
    assert!(std::mem::offset_of!(Frame, fpr) == 64);
    assert!(std::mem::offset_of!(Frame, stack) == 168);
    assert!(std::mem::offset_of!(Frame, count) == 176);
    assert!(std::mem::offset_of!(Frame, vector) == 184);
    assert!(std::mem::offset_of!(Frame, ret) == 192);
    assert!(std::mem::offset_of!(Frame, xr) == 208);
    assert!(std::mem::offset_of!(Frame, fret) == 216);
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

/// Integer results from the first return register, floats from the first
/// float return register.
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
impl Call {
    fn scalar_result(code: u8, frame: &Frame) -> u64 {
        if code & FLOATING != 0 { frame.fret[0] } else { frame.ret[0] }
    }
}

#[cfg(all(target_arch = "x86_64", unix))]
impl Call {
    /// System V eightbyte classes: true for SSE. None when the aggregate
    /// is larger than 16 bytes or has an unaligned field, which makes it
    /// MEMORY. A union's overlapping leaves merge as the ABI says.
    fn classes(shape: &Shape) -> Option<Vec<Option<bool>>> {
        if shape.size > 16 {
            return None;
        }
        let mut classes = vec![None; shape.size.div_ceil(8)];
        for &(at, code) in &shape.leaves {
            let width = (code & 15) as usize;
            if at % width != 0 {
                return None;
            }
            let sse = code & FLOATING != 0;
            for class in &mut classes[at / 8..=(at + width - 1) / 8] {
                *class = Some(class.is_none_or(|c| c) && sse);
            }
        }
        Some(classes)
    }

    fn returns_in_memory(shape: &Shape) -> bool {
        Self::classes(shape).is_none()
    }

    /// Integers fill six GPRs and floats eight XMM registers, independently.
    /// An aggregate goes in registers only when all its eightbytes fit, and
    /// otherwise to the stack whole. AL carries the vector register count
    /// for a variadic callee.
    fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        _copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        if let Some(address) = hidden {
            frame.gpr[0] = address;
            gprs = 1;
        }
        for (position, value) in self.arguments.iter().enumerate() {
            match value {
                &Value::Scalar(code, raw) => {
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
                Value::Aggregate(shape, bytes) => {
                    let words = words(bytes);
                    let classes = Self::classes(shape).filter(|classes| {
                        let sse = classes.iter().filter(|c| **c == Some(true)).count();
                        let int = classes.iter().filter(|c| **c == Some(false)).count();
                        gprs + int <= 6 && fprs + sse <= 8
                    });
                    match classes {
                        Some(classes) => {
                            for (word, class) in words.iter().zip(classes) {
                                match class {
                                    Some(true) => {
                                        frame.fpr[fprs] = *word;
                                        fprs += 1;
                                    }
                                    Some(false) => {
                                        frame.gpr[gprs] = *word;
                                        gprs += 1;
                                    }
                                    None => {}
                                }
                            }
                        }
                        None => stack.extend(words),
                    }
                }
            }
        }
        frame.vector = fprs as u64;
        Some(())
    }

    /// Integer eightbytes come back in RAX then RDX, SSE eightbytes in
    /// XMM0 then XMM1.
    fn aggregate_result(shape: &Shape, frame: &Frame) -> Vec<u8> {
        let (mut ints, mut sses) = (frame.ret.iter(), frame.fret.iter());
        let words: Vec<u64> = Self::classes(shape)
            .unwrap_or_default()
            .iter()
            .map(|class| match class {
                Some(true) => *sses.next().unwrap(),
                Some(false) => *ints.next().unwrap(),
                None => 0,
            })
            .collect();
        bytes_of(&words)[..shape.size].to_vec()
    }
}

#[cfg(windows)]
mod win64;

#[cfg(all(target_arch = "x86_64", unix))]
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
    "mov [rbx + 200], rdx",
    "movq [rbx + 216], xmm0",
    "movq [rbx + 224], xmm1",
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
    fn returns_in_memory(shape: &Shape) -> bool {
        shape.homogeneous(4).is_none() && shape.size > 16
    }

    /// AAPCS64 as Linux and Android use it: integers fill x0-x7 and floats
    /// v0-v7, independently, and the rest take eight-byte stack slots in
    /// order. An HFA takes one vector register per member, other
    /// aggregates up to 16 bytes take consecutive GPRs, and larger ones
    /// pass a pointer to a copy. A part that does not fit goes to the
    /// stack and closes its register file. X8 carries a result's address.
    #[cfg(not(target_os = "macos"))]
    fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        frame.xr = hidden.unwrap_or(0);
        for (position, value) in self.arguments.iter().enumerate() {
            let (code, raw) = match value {
                &Value::Scalar(code, raw) => promoted(self, position, code, raw),
                Value::Aggregate(shape, bytes) => {
                    if let Some((code, n)) = shape.homogeneous(4) {
                        if fprs + n <= 8 {
                            for k in 0..n {
                                frame.fpr[fprs] = member(bytes, (code & 15) as usize, k);
                                fprs += 1;
                            }
                        } else {
                            fprs = 8;
                            stack.extend(words(bytes));
                        }
                        continue;
                    }
                    if shape.size > 16 {
                        copies.push(words(bytes));
                        (8, copies.last().unwrap().as_ptr() as u64)
                    } else {
                        let words = words(bytes);
                        if gprs + words.len() <= 8 {
                            frame.gpr[gprs..gprs + words.len()].copy_from_slice(&words);
                            gprs += words.len();
                        } else {
                            gprs = 8;
                            stack.extend(words);
                        }
                        continue;
                    }
                }
            };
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

    /// Apple's arm64 variant of AAPCS64: registers fill as on Linux, but
    /// a scalar on the stack takes its own size and alignment rather than
    /// an eight-byte slot, and every variadic argument goes to the stack
    /// in an eight-byte slot, even while registers remain.
    #[cfg(target_os = "macos")]
    fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        fn push(area: &mut Vec<u8>, bytes: &[u8], align: usize) {
            area.resize(area.len().next_multiple_of(align), 0);
            area.extend_from_slice(bytes);
        }
        let (mut gprs, mut fprs, mut area) = (0, 0, Vec::new());
        frame.xr = hidden.unwrap_or(0);
        for (position, value) in self.arguments.iter().enumerate() {
            let variadic = self.variadic(position);
            let (code, raw) = match value {
                &Value::Scalar(code, raw) => promoted(self, position, code, raw),
                Value::Aggregate(shape, bytes) => {
                    if !variadic && let Some((code, n)) = shape.homogeneous(4) {
                        if fprs + n <= 8 {
                            for k in 0..n {
                                frame.fpr[fprs] = member(bytes, (code & 15) as usize, k);
                                fprs += 1;
                            }
                        } else {
                            fprs = 8;
                            push(&mut area, bytes, ((code & 15) as usize).max(8));
                        }
                        continue;
                    }
                    if shape.size > 16 {
                        copies.push(words(bytes));
                        (8, copies.last().unwrap().as_ptr() as u64)
                    } else {
                        let words = words(bytes);
                        if !variadic && gprs + words.len() <= 8 {
                            frame.gpr[gprs..gprs + words.len()].copy_from_slice(&words);
                            gprs += words.len();
                        } else {
                            gprs = if variadic { gprs } else { 8 };
                            let image: Vec<u8> = words.iter().flat_map(|w| w.to_ne_bytes()).collect();
                            push(&mut area, &image, 8);
                        }
                        continue;
                    }
                }
            };
            if variadic {
                push(&mut area, &raw.to_ne_bytes(), 8);
            } else if code & FLOATING != 0 && fprs < 8 {
                frame.fpr[fprs] = raw;
                fprs += 1;
            } else if code & FLOATING == 0 && gprs < 8 {
                frame.gpr[gprs] = raw;
                gprs += 1;
            } else {
                let width = ((code & 15) as usize).clamp(1, 8);
                push(&mut area, &raw.to_ne_bytes()[..width], width);
            }
        }
        stack.extend(words(&area));
        Some(())
    }

    /// An HFA comes back in v0-v3, other small aggregates in x0 and x1.
    fn aggregate_result(shape: &Shape, frame: &Frame) -> Vec<u8> {
        let mut bytes = match shape.homogeneous(4) {
            Some((code, n)) => {
                let width = (code & 15) as usize;
                let mut bytes = vec![0u8; n * width];
                for k in 0..n {
                    unsafe { write(bytes[k * width..].as_mut_ptr(), width, frame.fret[k]) };
                }
                bytes
            }
            None => bytes_of(&frame.ret),
        };
        bytes.truncate(shape.size);
        bytes
    }
}

// The start and end of an assembly function that C calls by NAME. Mach-O
// names C symbols with a leading underscore and has no .type or .size.
#[cfg(all(target_arch = "aarch64", not(target_os = "macos")))]
macro_rules! c_function {
    ($name:literal) => {
        concat!(".globl ", $name, "\n.type ", $name, ", %function\n", $name, ":")
    };
}
#[cfg(all(target_arch = "aarch64", not(target_os = "macos")))]
macro_rules! c_function_end {
    ($name:literal) => {
        concat!(".size ", $name, ", . - ", $name)
    };
}
#[cfg(target_os = "macos")]
macro_rules! c_function {
    ($name:literal) => {
        concat!(".globl _", $name, "\n_", $name, ":")
    };
}
#[cfg(target_os = "macos")]
macro_rules! c_function_end {
    ($name:literal) => {
        ""
    };
}

#[cfg(target_arch = "aarch64")]
std::arch::global_asm!(
    ".text",
    c_function!("egcl_ffi_call"),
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
    "ldr x8, [x19, #208]",
    "blr x16",
    "stp x0, x1, [x19, #192]",
    "stp d0, d1, [x19, #216]",
    "stp d2, d3, [x19, #232]",
    "mov sp, x29",
    "ldp x19, x20, [sp, #16]",
    "ldp x29, x30, [sp], #32",
    ".cfi_def_cfa sp, 0",
    "ret",
    ".cfi_endproc",
    c_function_end!("egcl_ffi_call"),
);

#[cfg(target_arch = "powerpc64")]
impl Call {
    fn returns_in_memory(shape: &Shape) -> bool {
        shape.homogeneous(8).is_none() && shape.size > 16
    }

    /// ELFv2: arguments fill consecutive parameter-save doublewords, an
    /// aggregate as its memory image, and the first eight of those travel
    /// in r3-r10. Floats, and the members of a homogeneous float aggregate,
    /// also take the next of f1-f13 as doubles. A float then leaves its
    /// doubleword unused unless the callee is variadic and reads the save
    /// area. A hidden result pointer takes the first doubleword.
    fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        _copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        let mut put = |slot: usize, word: u64| {
            if slot < 8 {
                frame.gpr[slot] = word;
            } else {
                if stack.len() <= slot - 8 {
                    stack.resize(slot - 7, 0);
                }
                stack[slot - 8] = word;
            }
        };
        let (mut slot, mut fprs) = (0, 0);
        let mut floats = Vec::new();
        if let Some(address) = hidden {
            put(0, address);
            slot = 1;
        }
        for (position, value) in self.arguments.iter().enumerate() {
            match value {
                &Value::Scalar(code, raw) => {
                    let (code, raw) = promoted(self, position, code, raw);
                    let mut used = code & FLOATING == 0;
                    if code & FLOATING != 0 {
                        if fprs < 13 {
                            floats.push((fprs, if code & 15 == 4 { widen(raw) } else { raw }));
                            fprs += 1;
                            used = self.variadic(position);
                        } else {
                            used = true;
                        }
                    }
                    if used {
                        put(slot, raw);
                    } else if slot >= 8 {
                        put(slot, 0);
                    }
                    slot += 1;
                }
                Value::Aggregate(shape, bytes) => {
                    if let Some((code, n)) = shape.homogeneous(8) {
                        let width = (code & 15) as usize;
                        for k in 0..n {
                            if fprs < 13 {
                                let bits = member(bytes, width, k);
                                floats.push((fprs, if width == 4 { widen(bits) } else { bits }));
                                fprs += 1;
                            }
                        }
                    }
                    // The image also fills the doublewords, which a variadic
                    // callee or members beyond f13 read.
                    for word in words(bytes) {
                        put(slot, word);
                        slot += 1;
                    }
                }
            }
        }
        for (index, bits) in floats {
            frame.fpr[index] = bits;
        }
        Some(())
    }

    /// The result FPR holds a double even for a float result.
    fn scalar_result(code: u8, frame: &Frame) -> u64 {
        match code {
            c if c == FLOATING | 4 => (f64::from_bits(frame.fret[0]) as f32).to_bits() as u64,
            c if c & FLOATING != 0 => frame.fret[0],
            _ => frame.ret[0],
        }
    }

    /// A homogeneous float aggregate comes back in f1-f8, as doubles, and
    /// other small aggregates in r3 and r4.
    fn aggregate_result(shape: &Shape, frame: &Frame) -> Vec<u8> {
        let mut bytes = match shape.homogeneous(8) {
            Some((code, n)) => {
                let width = (code & 15) as usize;
                let mut bytes = vec![0u8; n * width];
                for k in 0..n {
                    let bits = if width == 4 {
                        (f64::from_bits(frame.fret[k]) as f32).to_bits() as u64
                    } else {
                        frame.fret[k]
                    };
                    unsafe { write(bytes[k * width..].as_mut_ptr(), width, bits) };
                }
                bytes
            }
            None => bytes_of(&frame.ret),
        };
        bytes.truncate(shape.size);
        bytes
    }
}

// build.rs assembles egcl_ffi_call for ppc64le from entry-ppc64le.S.

#[cfg(target_arch = "s390x")]
impl Call {
    /// Every aggregate comes back through a hidden pointer in r2.
    fn returns_in_memory(_shape: &Shape) -> bool {
        true
    }

    /// s390x ELF: integers fill r2-r6 and floats f0, f2, f4 and f6, with
    /// independent counters, and the rest take stack doublewords in order.
    /// A float sits in the high half of its FPR and, big-endian, in the low
    /// half of its stack doubleword. An aggregate of one float or double
    /// passes as that value, one of 1, 2, 4 or 8 bytes as an integer, and
    /// any other by a pointer to a copy.
    fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        let (mut gprs, mut fprs) = (0, 0);
        if let Some(address) = hidden {
            frame.gpr[0] = address;
            gprs = 1;
        }
        for (position, value) in self.arguments.iter().enumerate() {
            let (code, raw) = match value {
                &Value::Scalar(code, raw) => promoted(self, position, code, raw),
                Value::Aggregate(shape, bytes) => match (shape.leaves.as_slice(), shape.size) {
                    (&[(0, code)], size) if code & FLOATING != 0 && size == (code & 15) as usize => {
                        (code, unsafe { read(bytes.as_ptr(), size) })
                    }
                    (_, size @ (1 | 2 | 4 | 8)) => (size as u8, unsafe { read(bytes.as_ptr(), size) }),
                    _ => {
                        copies.push(words(bytes));
                        (8, copies.last().unwrap().as_ptr() as u64)
                    }
                },
            };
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

    fn scalar_result(code: u8, frame: &Frame) -> u64 {
        match code {
            c if c == FLOATING | 4 => frame.fret[0] >> 32,
            c if c & FLOATING != 0 => frame.fret[0],
            _ => frame.ret[0],
        }
    }

    fn aggregate_result(_shape: &Shape, _frame: &Frame) -> Vec<u8> {
        unreachable!("s390x returns every aggregate in memory")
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
    "std %f0, 216(%r12)",
    "lmg %r6, %r15, 48(%r11)",
    ".cfi_restore %r11",
    "br %r14",
    ".cfi_endproc",
    ".size egcl_ffi_call, . - egcl_ffi_call",
);

#[cfg(all(test, not(target_family = "wasm")))]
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
        match unsafe { call.invoke(function) }.unwrap() {
            Output::Bits(bits) => bits,
            Output::Bytes(_) => panic!("scalar call returned bytes"),
        }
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

    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Pair {
        a: i32,
        b: i32,
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Mixed {
        x: f64,
        n: i64,
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Floats {
        x: f32,
        y: f32,
        z: f32,
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Quad {
        a: f64,
        b: f64,
        c: f64,
        d: f64,
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Big {
        v: [i64; 5],
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct Bytes3 {
        a: u8,
        b: u8,
        c: u8,
    }
    #[repr(C)]
    #[derive(Clone, Copy, Debug, PartialEq)]
    struct One {
        x: f64,
    }

    fn raw<T: Copy>(value: &T) -> Vec<u8> {
        let p = (value as *const T).cast::<u8>();
        unsafe { std::slice::from_raw_parts(p, std::mem::size_of_val(value)) }.to_vec()
    }

    fn shape(size: usize, leaves: &[(usize, u8)]) -> Shape {
        Shape {
            size,
            leaves: leaves.to_vec(),
        }
    }

    #[test]
    fn homogeneous_float_layouts_require_valid_width_and_alignment() {
        assert_eq!(floats_shape().homogeneous(4), Some((F32, 3)));
        assert_eq!(quad_shape().homogeneous(4), Some((F64, 4)));
        assert_eq!(quad_shape().homogeneous(3), None);
        assert_eq!(mixed_shape().homogeneous(4), None);
        assert_eq!(shape(8, &[(0, FLOATING)]).homogeneous(4), None);
        assert_eq!(shape(6, &[(0, F32)]).homogeneous(4), None);
        assert_eq!(shape(8, &[(2, F32)]).homogeneous(4), None);
    }

    fn pair_shape() -> Shape {
        shape(8, &[(0, I32), (4, I32)])
    }
    fn mixed_shape() -> Shape {
        shape(16, &[(0, F64), (8, I64)])
    }
    fn floats_shape() -> Shape {
        shape(12, &[(0, F32), (4, F32), (8, F32)])
    }
    fn quad_shape() -> Shape {
        shape(32, &[(0, F64), (8, F64), (16, F64), (24, F64)])
    }
    fn big_shape() -> Shape {
        shape(40, &(0..5).map(|k| (8 * k, I64)).collect::<Vec<_>>())
    }
    fn bytes3_shape() -> Shape {
        shape(3, &[(0, 1), (1, 1), (2, 1)])
    }
    fn one_shape() -> Shape {
        shape(8, &[(0, F64)])
    }

    fn aggregate<T: Copy>(shape: Shape, value: &T) -> Value {
        Value::Aggregate(shape, raw(value))
    }

    /// Call FUNCTION returning an aggregate of type T.
    fn returning<T: Copy>(function: usize, result: Shape, arguments: Vec<Value>) -> T {
        let call = Call {
            result: Returned::Aggregate(result),
            fixed: None,
            arguments,
        };
        let Some(Output::Bytes(bytes)) = (unsafe { call.invoke(function) }) else {
            panic!("aggregate call returned bits");
        };
        assert_eq!(bytes.len(), std::mem::size_of::<T>());
        unsafe { bytes.as_ptr().cast::<T>().read_unaligned() }
    }

    unsafe extern "C" fn swap(p: Pair, m: Mixed, f: Floats, q: Quad, b: Big, c: Bytes3, o: One) -> Mixed {
        Mixed {
            x: m.x + f.x as f64 * 10.0 + f.y as f64 * 100.0 + f.z as f64 * 1000.0
                + q.a + q.b * 2.0 + q.c * 3.0 + q.d * 4.0 + o.x,
            n: m.n + p.a as i64 * p.b as i64 + b.v.iter().sum::<i64>()
                + (c.a as i64) * 10000 + (c.b as i64) * 100 + c.c as i64,
        }
    }
    unsafe extern "C" fn make_pair(a: i32, b: i32) -> Pair {
        Pair { a: b, b: a }
    }
    unsafe extern "C" fn make_floats(x: f32) -> Floats {
        Floats { x, y: x * 2.0, z: x * 3.0 }
    }
    unsafe extern "C" fn make_quad(q: Quad) -> Quad {
        Quad { a: q.d, b: q.c, c: q.b, d: q.a }
    }
    unsafe extern "C" fn make_big(n: i64, b: Big) -> Big {
        Big { v: b.v.map(|v| v * n) }
    }
    unsafe extern "C" fn make_bytes3(c: Bytes3) -> Bytes3 {
        Bytes3 { a: c.c, b: c.b, c: c.a }
    }
    #[allow(clippy::too_many_arguments)]
    unsafe extern "C" fn nine(a: Pair, b: Pair, c: Pair, d: Pair, e: Pair, f: Pair, g: Pair, h: Pair, i: Pair, x: f64) -> i64 {
        [a, b, c, d, e, f, g, h, i]
            .iter()
            .enumerate()
            .map(|(k, p)| (k as i64 + 1) * (p.a as i64 * 1000 + p.b as i64))
            .sum::<i64>()
            + x as i64
    }

    #[test]
    fn aggregates_pass_by_value() {
        let p = Pair { a: 6, b: -7 };
        let m = Mixed { x: 0.5, n: 1 << 40 };
        let f = Floats { x: 1.0, y: 2.0, z: 3.0 };
        let q = Quad { a: 1.0, b: 2.0, c: 3.0, d: 4.0 };
        let b = Big { v: [1, 2, 3, 4, 5] };
        let c = Bytes3 { a: 1, b: 2, c: 3 };
        let o = One { x: 0.25 };
        let args = vec![
            aggregate(pair_shape(), &p),
            aggregate(mixed_shape(), &m),
            aggregate(floats_shape(), &f),
            aggregate(quad_shape(), &q),
            aggregate(big_shape(), &b),
            aggregate(bytes3_shape(), &c),
            aggregate(one_shape(), &o),
        ];
        let expected = unsafe { swap(p, m, f, q, b, c, o) };
        assert_eq!(returning::<Mixed>(swap as *const () as usize, mixed_shape(), args), expected);
    }

    #[test]
    fn aggregates_return_by_value() {
        let scalars = |values: &[i64]| values.iter().map(|&v| Value::Scalar(I32, v as u64)).collect();
        assert_eq!(
            returning::<Pair>(make_pair as *const () as usize, pair_shape(), scalars(&[1, -2])),
            Pair { a: -2, b: 1 }
        );
        let floats_result: Floats = returning(
            make_floats as *const () as usize,
            floats_shape(),
            vec![Value::Scalar(F32, 1.5f32.to_bits() as u64)],
        );
        assert_eq!(floats_result, Floats { x: 1.5, y: 3.0, z: 4.5 });
        let q = Quad { a: 1.0, b: 2.0, c: 3.0, d: 4.0 };
        assert_eq!(
            returning::<Quad>(make_quad as *const () as usize, quad_shape(), vec![aggregate(quad_shape(), &q)]),
            Quad { a: 4.0, b: 3.0, c: 2.0, d: 1.0 }
        );
        let b = Big { v: [1, -2, 3, -4, 5] };
        assert_eq!(
            returning::<Big>(
                make_big as *const () as usize,
                big_shape(),
                vec![Value::Scalar(I64, 3), aggregate(big_shape(), &b)]
            ),
            Big { v: [3, -6, 9, -12, 15] }
        );
        let c = Bytes3 { a: 7, b: 8, c: 9 };
        assert_eq!(
            returning::<Bytes3>(make_bytes3 as *const () as usize, bytes3_shape(), vec![aggregate(bytes3_shape(), &c)]),
            Bytes3 { a: 9, b: 8, c: 7 }
        );
    }

    #[test]
    fn aggregates_overflow_to_the_stack() {
        let pairs: Vec<Pair> = (1..=9).map(|k| Pair { a: k, b: -k }).collect();
        let mut args: Vec<Value> = pairs.iter().map(|p| aggregate(pair_shape(), p)).collect();
        args.push(Value::Scalar(F64, 100.0f64.to_bits()));
        let expected = unsafe {
            nine(pairs[0], pairs[1], pairs[2], pairs[3], pairs[4], pairs[5], pairs[6], pairs[7], pairs[8], 100.0)
        };
        let call = Call {
            result: Returned::Scalar(I64),
            fixed: None,
            arguments: args,
        };
        let Some(Output::Bits(bits)) = (unsafe { call.invoke(nine as *const () as usize) }) else {
            panic!();
        };
        assert_eq!(bits as i64, expected);
    }

    #[test]
    fn buffered_descriptors_read_their_storage() {
        let p = Pair { a: 3, b: 4 };
        let n = 5i32;
        let mut out = Pair { a: 0, b: 0 };
        let mut bytes = vec![0, 0xff, 0xff, 0];
        let mut entry = |code: u8, address: u64, shape: Option<&Shape>| {
            bytes.push(code);
            bytes.extend(address.to_le_bytes());
            if let Some(shape) = shape {
                bytes.extend((shape.size as u32).to_le_bytes());
                bytes.extend(4u32.to_le_bytes());
                bytes.extend((shape.leaves.len() as u32).to_le_bytes());
                for &(at, code) in &shape.leaves {
                    bytes.extend((at as u32).to_le_bytes());
                    bytes.push(code);
                }
            }
        };
        entry(AGGREGATE, &mut out as *mut Pair as u64, Some(&pair_shape()));
        entry(I32, &n as *const i32 as u64, None);
        entry(AGGREGATE, &p as *const Pair as u64, Some(&pair_shape()));
        let (call, output) = unsafe { Call::decode_buffered(&bytes) }.unwrap();
        assert_eq!(output, &mut out as *mut Pair as u64);
        assert!(matches!(call.arguments[0], Value::Scalar(I32, 5)));
        assert!(matches!(&call.arguments[1], Value::Aggregate(_, b) if *b == raw(&p)));
        // A leaf past the end and a misaligned size are rejected.
        let mut bad = bytes.clone();
        let leaf = bad.len() - 5;
        bad[leaf] = 7;
        assert!(unsafe { Call::decode_buffered(&bad) }.is_none());
    }

    #[test]
    fn errno_is_saved_as_the_callee_left_it() {
        extern "C" fn swap_errno(code: i32) -> i32 {
            let seen = get_errno();
            unsafe { set_errno(code) };
            seen
        }
        let call = Call::decode(&descriptor(I32, None, &[(I32, 42)])).unwrap();
        let mut errno = 7;
        let Some(Output::Bits(seen)) =
            (unsafe { call.invoke_saving_errno(swap_errno as *const () as usize, &mut errno) })
        else {
            panic!();
        };
        assert_eq!((seen as i32, errno), (7, 42));
    }

    #[test]
    fn malformed_descriptors_are_rejected() {
        assert!(Call::decode(&[0, 0xff, 0xff]).is_none());
        assert!(Call::decode(&descriptor(3, None, &[])).is_none());
        assert!(Call::decode(&descriptor(0, Some(2), &[(I32, 0)])).is_none());
        assert!(Call::decode(&descriptor(0, None, &[(0, 0)])).is_none());
    }
}
