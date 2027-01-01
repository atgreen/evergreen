// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Process environment for the single-threaded bootstrap CLI.
#[cfg(target_family = "wasm")]
use crate::host as std;
use crate::abi::{self, atomic_op};
use super::{ConsSpace, Execution, PackedString, Window, allocation_result};
#[cfg(unix)]
use std::ffi::{CString, c_char};

/// Who owns command-line parsing and whether a saved compiler can tier
/// newly generated code. Ordinary saved applications own all arguments.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ImageKind {
    Application,
    Repl,
    Language,
}

#[test]
#[cfg_attr(target_family = "wasm", ignore = "cannot map the executable")]
fn mapped_runtime_preserves_the_bytewise_cache_key() {
    use std::hash::{DefaultHasher, Hasher};
    let bytes = std::fs::read(std::env::current_exe().unwrap()).unwrap();
    let mapped = Window::executable_bytes().unwrap();
    assert!(bytes == mapped.as_ref());
    let mut hash = DefaultHasher::new();
    // macOS hashes the runtime as it was before signing.
    #[cfg(target_os = "macos")]
    let bytes = {
        let mut bytes = bytes;
        let _ = crate::macho::unsigned_base(&mut bytes);
        bytes
    };
    hash.write(&bytes);
    assert_eq!(
        Window::build_fingerprint(42),
        Some(format!("{:016x}{:016x}", hash.finish(), 42))
    );
}

#[cfg(unix)]
unsafe extern "C" {
    fn setenv(name: *const c_char, value: *const c_char, overwrite: i32) -> i32;
    fn unsetenv(name: *const c_char) -> i32;
}

impl Window {
    /// Keep compiler identity per window so an embedder may run different images.
    pub fn set_compiler_id(&mut self, id: u64) {
        self.compiler_id = id;
    }

    /// Enable the IEEE traps with the Lisp mask bits: invalid 1,
    /// division by zero 4, overflow 8 and underflow 16.
    pub fn set_fp_traps(&mut self, traps: u32) {
        assert_eq!(traps & !0x1d, 0, "unknown FP trap bits {traps:#x}");
        self.fp_traps = traps;
    }

    /// An application appends its image to the unmodified runtime.
    pub fn application_offset(file: &mut std::fs::File) -> std::io::Result<Option<u64>> {
        Ok(Self::application_footer(file)?.map(|(offset, _)| offset))
    }

    /// Preserve the original CLI-capable flag for external callers.
    pub fn application_footer(file: &mut std::fs::File) -> std::io::Result<Option<(u64, bool)>> {
        Ok(Self::image_footer(file)?.map(|(offset, kind)| (offset, kind == ImageKind::Repl)))
    }

    pub fn image_footer(file: &mut std::fs::File) -> std::io::Result<Option<(u64, ImageKind)>> {
        use std::io::{Read, Seek, SeekFrom};
        let end = Self::payload_end(file)?;
        if end < 16 {
            return Ok(None);
        }
        file.seek(SeekFrom::Start(end - 16))?;
        let mut footer = [0; 16];
        file.read_exact(&mut footer)?;
        let kind = match &footer[8..] {
            b"EGCLAPP1" => ImageKind::Application,
            b"EGCLREP1" => ImageKind::Repl,
            b"EGCLLNG1" => ImageKind::Language,
            _ => return Ok(None),
        };
        Ok(Some((
            u64::from_le_bytes(footer[..8].try_into().unwrap()),
            kind,
        )))
    }

    /// Where a saved image's footer ends: the end of the file, or on
    /// macOS the end of the string table, which the code signature follows.
    pub fn payload_end(file: &mut std::fs::File) -> std::io::Result<u64> {
        let length = file.metadata()?.len();
        #[cfg(target_os = "macos")]
        {
            use std::io::{Read, Seek, SeekFrom};
            let mut header = vec![0; 32];
            file.seek(SeekFrom::Start(0))?;
            if file.read_exact(&mut header).is_ok()
                && let Some(size) = crate::macho::commands_size(&header)
            {
                header.resize(size, 0);
                file.read_exact(&mut header[32..])?;
                if let Some(end) = crate::macho::payload_end(&header).filter(|&e| e <= length) {
                    return Ok(end);
                }
            }
        }
        Ok(length)
    }

    /// Read-only view of the running executable, including any saved image.
    #[cfg(not(target_family = "wasm"))]
    pub fn executable_bytes() -> Option<crate::heap::storage::Executable> {
        crate::heap::storage::Executable::open()
    }
    /// The host loads the module, which cannot read itself.
    #[cfg(target_family = "wasm")]
    pub fn executable_bytes() -> Option<impl AsRef<[u8]>> {
        None::<&[u8]>
    }

    /// Cache partition only. FASL readers must still validate the ABI.
    pub fn build_fingerprint(compiler_id: u64) -> Option<String> {
        use std::{
            hash::{DefaultHasher, Hasher},
            sync::OnceLock,
        };
        static BINARY: OnceLock<u64> = OnceLock::new();
        if BINARY.get().is_none() {
            let mut hash = DefaultHasher::new();
            use std::io::{Read, Seek};
            let mut file = crate::executable_file().ok()?;
            let len = Self::application_offset(&mut file)
                .ok()?
                .unwrap_or(file.metadata().ok()?.len());
            // A saved macOS executable carries the runtime unsigned and
            // re-signed, so both hash the runtime as it is before signing.
            #[cfg(target_os = "macos")]
            {
                file.rewind().ok()?;
                let mut binary = Vec::new();
                file.take(len).read_to_end(&mut binary).ok()?;
                let _ = crate::macho::unsigned_base(&mut binary);
                hash.write(&binary);
            }
            #[cfg(not(target_os = "macos"))]
            if let Some(binary) = Self::executable_bytes() {
                hash.write(binary.as_ref().get(..usize::try_from(len).ok()?)?);
            } else {
                file.rewind().ok()?;
                let mut binary = Vec::new();
                file.take(len).read_to_end(&mut binary).ok()?;
                hash.write(&binary);
            }
            let _ = BINARY.set(hash.finish());
        }
        Some(format!("{:016x}{compiler_id:016x}", BINARY.get()?))
    }

    /// Opt in to changing the process-wide working directory. Separate
    /// from environment writes so existing embedders retain their policy.
    pub fn enable_directory_changes(&mut self) {
        self.directory_writable = true;
    }

    /// Allow trusted code to create and write files in this window.
    pub fn enable_file_output(&mut self) {
        self.file_output = true;
    }

    /// Permit file deletion and rename independently of opening files.
    pub fn enable_file_management(&mut self) {
        self.file_management = true;
    }

    /// Permit creation of directories independently of removal.
    pub fn enable_directory_creation(&mut self) {
        self.directory_creation = true;
    }

    /// Permit removal of empty directories independently of CHDIR.
    pub fn enable_directory_removal(&mut self) {
        self.directory_removal = true;
    }

    /// Permit synchronous process creation in this window.
    pub fn enable_subprocesses(&mut self) {
        self.subprocesses = true;
    }

    /// Permit opening TCP connections and listeners in this window.
    pub fn enable_network(&mut self) {
        self.network = true;
    }

    /// Permit describing embedded foreign libraries in this window.
    pub fn enable_native_libraries(&mut self) {
        self.native_libraries = true;
    }

    /// Allow Lisp code to mutate the process environment.
    ///
    /// # Safety
    /// No other thread or signal handler may access the environment,
    /// including through libc, during a write. A registered guard must
    /// stop any such threads before granting permission.
    pub unsafe fn enable_environment_writes(&mut self) {
        self.environment_writable = true;
    }

    /// Require the embedding application's worker to stop before libc
    /// may mutate the environment. This never grants write permission.
    pub fn guard_environment_writes(&mut self, guard: impl Fn() -> bool + Send + Sync + 'static) {
        self.before_env_write = Some(Box::new(guard));
    }
}

/// The PROCESS-ENV helper compiled code calls. On x86-64, AArch64, s390x and
/// ppc64le a shim first records the calling body's frame in the
/// execution, so a foreign call made through it can nest callbacks at
/// that body's caller, and a continuation can copy the frames above it.
pub(super) fn entry() -> lisp_entry!(fn(*mut Execution, u32, *const usize, usize) -> usize) {
    #[cfg(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), all(target_os = "linux", target_arch = "powerpc64"), all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64")))]
    {
        #[cfg(windows)]
        unsafe extern "sysv64" {
            fn egcl_access_shim(exec: *mut Execution, mode: u32, ptr: *const usize, len: usize) -> usize;
        }
        #[cfg(unix)]
        unsafe extern "C" {
            fn egcl_access_shim(exec: *mut Execution, mode: u32, ptr: *const usize, len: usize) -> usize;
        }
        egcl_access_shim
    }
    #[cfg(all(target_os = "linux", target_arch = "s390x"))]
    {
        unsafe extern "C" {
            fn egcl_access_shim(exec: *mut Execution, mode: u32, ptr: *const usize, len: usize) -> usize;
        }
        egcl_access_shim
    }
    #[cfg(not(any(all(any(target_os = "linux", windows), target_arch = "x86_64"),
                  all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64")),
                  all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64"))))]
    {
        access
    }
}

// Record the mapped caller before the C prologue can change X29.
#[cfg(all(any(target_os = "linux", target_os = "android"), target_arch = "aarch64"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_access_shim",
    ".type egcl_access_shim, %function",
    ".p2align 4",
    "egcl_access_shim:",
    "hint #34", // BTI c
    "str x29, [x0, #{offset}]",
    "b {access}",
    ".size egcl_access_shim, . - egcl_access_shim",
    offset = const std::mem::offset_of!(Execution, helper_fp),
    access = sym access,
);

// Mach-O spells the symbol with an underscore and has no symbol types.
#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
std::arch::global_asm!(
    ".text",
    ".globl _egcl_access_shim",
    ".p2align 4",
    "_egcl_access_shim:",
    "str x29, [x0, #{offset}]",
    "b {access}",
    offset = const std::mem::offset_of!(Execution, helper_fp),
    access = sym access,
);

// R11 is the calling body's frame and R2 the execution.
#[cfg(all(target_os = "linux", target_arch = "s390x"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_access_shim",
    ".p2align 3",
    "egcl_access_shim:",
    "stg %r11, {offset}(%r2)",
    "jg {access}",
    offset = const std::mem::offset_of!(Execution, helper_fp),
    access = sym access,
);

#[cfg(all(any(target_os = "linux", windows), target_arch = "x86_64"))]
std::arch::global_asm!(
    ".text",
    ".globl egcl_access_shim",
    ".p2align 4",
    "egcl_access_shim:",
    "mov qword ptr [rdi + {offset}], rbp",
    "jmp {access}",
    offset = const std::mem::offset_of!(Execution, helper_fp),
    access = sym access,
);

// As with FORMAT, the caller spills live words and passes a borrowed
// argument slice. No Lisp call or collection can occur inside the helper.
lisp_entry! {
// entry-ppc64le.S's shim continues here.
#[cfg_attr(all(target_os = "linux", target_arch = "powerpc64"), unsafe(export_name = "egcl_process_env_access"))]
pub(super) unsafe fn access(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    // TRY-FLOAT-SQRT leaves complex results and exceptional inputs to
    // Lisp. Test the bits before doing arithmetic, even for signalling NaNs.
    // Both signs of zero survive unchanged. All negative encodings
    // sort above positive infinity in an unsigned comparison.
    if mode == abi::ENV_TRY_FLOAT_SQRT {
        let &[x] = args else {
            return exec.nil;
        };
        // SQRT of a nonnegative fixnum returns a single. Match the
        // Lisp path's double argument and root before narrowing once.
        if x & 1 == 0 && (x as isize) >= 0 {
            let root = ((x >> 1) as f64).sqrt() as f32;
            return ((root.to_bits() as usize) << 32) | crate::abi::SINGLE_TAG as usize;
        }
        if x as u32 == crate::abi::SINGLE_TAG {
            let bits = (x >> 32) as u32;
            if bits << 1 == 0 {
                return x;
            }
            if bits >= f32::INFINITY.to_bits() {
                return exec.nil;
            }
            let root = f32::from_bits(bits).sqrt();
            return ((root.to_bits() as usize) << 32) | crate::abi::SINGLE_TAG as usize;
        }
        // SAFETY: The caller supplies a live, tagged argument.
        let Some(bits) = (unsafe { crate::data::double_bits(x) }) else {
            return exec.nil;
        };
        if bits << 1 == 0 {
            return x;
        }
        if bits >= f64::INFINITY.to_bits() {
            return exec.nil;
        }
        let root = f64::from_bits(bits).sqrt();
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        return allocation_result(exec, heap.objects.double(root.to_bits()), heap.objects.due());
    }
    unsafe { general_access(exec, mode, args) }
}
}

// Keep the large frame for environment and I/O operations off the SQRT path.
#[inline(never)]
unsafe fn general_access(exec: &mut Execution, mode: u32, args: &[usize]) -> usize {
    if mode == abi::ENV_FLOAT_CONTROL {
        return match args {
            [] => (exec.fp_traps as usize) << 1,
            [2] => (exec.fp_fault as usize) << 1,
            // The fault, cleared so a later error cannot reuse it.
            [4] => (std::mem::take(&mut exec.fp_fault) as usize) << 1,
            [0, mask] if mask & !0x3a == 0 => {
                exec.fp_traps = (mask >> 1) as u32;
                *mask
            }
            _ => {
                exec.pending = exec.type_error;
                0
            }
        };
    }
    if mode == abi::ENV_FOREIGN_OPERATION {
        return unsafe { super::ffi::operation(exec, args) };
    }
    // Memory barrier, kind 3 (EGCL-THREAD:BARRIER): [3 order], with ORDER
    // 0 compiler, 1 read, 2 write, 3 memory, 4 data dependency. The call is
    // a runtime operation, so the compiler keeps loads and stores on their
    // own side of it; only READ, WRITE and MEMORY need a hardware fence.
    if mode == abi::ENV_ATOMIC_OPERATION
        && let [atomic_op::FENCE, order] = *args
    {
        use std::sync::atomic::{Ordering, fence};
        match order {
            0 | 8 => {}
            2 => fence(Ordering::Acquire),
            4 => fence(Ordering::Release),
            6 => fence(Ordering::SeqCst),
            _ => exec.pending = exec.type_error,
        }
        return exec.nil;
    }
    // Compare-and-swap: kind 0 car, 1 cdr, 2 vector element. Returns the
    // value observed, which equals EXPECTED exactly when the swap happened.
    if mode == abi::ENV_ATOMIC_OPERATION {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        // A lone thread publishes its inline cursor first. In parallel
        // mode every live cons lies in an earlier grant.
        if unsafe { super::team::parallel(exec) }.is_none() {
            heap.advance(exec.cons_next);
        }
        let observed = match *args {
            [atomic_op::CAR, cell, _, expected, new] => heap.compare_exchange_cons(cell, false, expected, new),
            [atomic_op::CDR, cell, _, expected, new] => heap.compare_exchange_cons(cell, true, expected, new),
            [atomic_op::SLOT, object, index, expected, new] if index & 1 == 0 => {
                heap.compare_exchange_field(object, index >> 1, expected, new)
            }
            _ => None,
        };
        return observed.unwrap_or_else(|| {
            exec.pending = exec.type_error;
            exec.nil
        });
    }
    if mode == abi::ENV_SOCKET_OPERATION {
        return unsafe { super::sockets::operation(exec, args, None) };
    }
    if mode == abi::ENV_REQUEST_GC {
        if let &[full] = args
            && !exec.context.is_null()
        {
            exec.requested_gc = true;
            exec.full_gc = full != exec.nil;
            exec.poll = Some(super::poll);
            exec.poll_requested = true;
        } else {
            exec.pending = exec.type_error;
        }
        return exec.nil;
    }
    if mode == abi::ENV_WEAK_REFERENCE {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        return match *args {
            [token, value] => {
                heap.advance(exec.cons_next);
                if heap.register_weak(token, value) {
                    token
                } else {
                    exec.nil
                }
            }
            [token] => heap.weak_value(token).unwrap_or(exec.nil),
            _ => exec.nil,
        };
    }
    if mode == abi::ENV_CLOSURE_CAPTURE {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        // The captured cell can still lie in a lone thread's inline cons
        // buffer, which the heap cannot read until the cursor is published.
        if unsafe { super::team::parallel(exec) }.is_none() {
            heap.advance(exec.cons_next);
        }
        // Only expose a capture to another closure of the same function.
        if let &[value, exemplar] = args
            && let Some(body) = heap.objects.closure_body(value)
            && heap.objects.closure_body(exemplar) == Some(body)
            && let Some(env) = heap.objects.closure_environment(value)
            && let Some((cell, _)) = heap.fields(env)
            && let Some((capture, _)) = heap.fields(cell)
        {
            return capture;
        }
        return exec.nil;
    }
    // COPY-STRUCTURE of any structure instance, whatever session defined
    // its layout: a fresh instance with the same layout and words.
    if mode == abi::ENV_COPY_INSTANCE {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        if unsafe { super::team::parallel(exec) }.is_none() {
            heap.advance(exec.cons_next);
        }
        if let &[object] = args
            && let Some(copy) = heap.objects.copy_instance(object)
        {
            return copy;
        }
        return exec.nil;
    }
    if mode == abi::ENV_CRYPTO_BLOCK {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        return super::crypto::operation(exec, heap, args);
    }
    if mode == abi::ENV_INFLATE {
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        return super::inflate::decode(exec, heap, args);
    }
    if mode == abi::ENV_CLOCK {
        return unsafe { super::clock::operation(exec, args) };
    }
    if mode == abi::ENV_THREAD {
        return unsafe { super::team::operation(exec, args) };
    }
    if matches!(mode, abi::ENV_STAGE_WORKER | abi::ENV_WORKER_RESULT) {
        return unsafe { super::threads::request(exec, mode, args) };
    }
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    if args.is_empty() {
        let value = match mode {
            // With no key, return a snapshot using the same NUL-separated
            // representation as argv. Neither keys nor values can contain NUL.
            0 => {
                let mut raw = String::new();
                for (key, value) in std::env::vars_os() {
                    raw.push_str(&key.to_string_lossy());
                    raw.push('=');
                    raw.push_str(&value.to_string_lossy());
                    raw.push('\0');
                }
                heap.string(&raw)
            }
            3 => Window::build_fingerprint(exec.compiler_id).and_then(|id| heap.string(&id)),
            4 => heap.string(env!("CARGO_PKG_VERSION")),
            15 => {
                let mut raw = String::new();
                for arg in crate::arguments() {
                    raw.push_str(&arg.to_string_lossy());
                    raw.push('\0');
                }
                heap.string(&raw)
            }
            25 => {
                use std::io::IsTerminal;
                return if std::io::stdin().is_terminal() {
                    2
                } else {
                    exec.nil
                };
            }
            12 => {
                // Share Rust's buffered stdin with the interactive reader.
                // While other threads run, read at the next park so that
                // collections need not wait for input. Return -2; the
                // caller yields and asks again for the line.
                let read = || {
                    let _reading = STDIN_READER.lock().unwrap_or_else(|e| e.into_inner());
                    let mut line = String::new();
                    // An end of file LISTEN consumed from a terminal.
                    if STDIN_EOF.swap(false, std::sync::atomic::Ordering::AcqRel) {
                        return Ok((0, line));
                    }
                    std::io::stdin().read_line(&mut line).map(|n| (n, line))
                };
                let result = match unsafe {
                    super::team::take_native_result::<std::io::Result<(usize, String)>>(exec)
                } {
                    Some(result) => result,
                    None => match unsafe { super::team::defer_native(exec, Box::new(read)) } {
                        None => return (-2isize as usize) << 1,
                        Some(read) => read(),
                    },
                };
                match result {
                    Ok((0, _)) => return (-1isize as usize) << 1,
                    Ok((_, line)) => heap.string(&line),
                    Err(_) => return exec.nil,
                }
            }
            5 => {
                let Some(mut path) = std::env::current_dir()
                    .ok()
                    .and_then(|p| p.into_os_string().into_string().ok())
                else {
                    return exec.nil;
                };
                #[cfg(windows)]
                { path = super::windows::lisp_path(&path); }
                if !path.ends_with('/') {
                    path.push('/');
                }
                heap.string(&path)
            }
            _ => {
                exec.pending = exec.type_error;
                return 0;
            }
        };
        return allocation_result(exec, value, heap.objects.due());
    }
    let text = |v| {
        heap.string_value(v).or_else(|| {
            literals
                .iter()
                .find(|s| s.tagged() == v)
                .map(PackedString::text)
        })
    };
    if mode == 30 && exec.native_libraries {
        let result = match args {
            [data] => heap
                .objects
                .octet_slice(*data)
                .map(super::embedded::describe),
            [data, key] => heap
                .objects
                .octet_slice(*data)
                .zip(text(*key))
                .map(|(bytes, name)| super::embedded::load(&name, bytes).map(|_| String::new())),
            _ => None,
        };
        let reply = match result {
            Some(Ok(data)) => format!("+{data}"),
            Some(Err(message)) => format!("-{message}"),
            None => "-Invalid embedded library request".to_owned(),
        };
        return allocation_result(exec, heap.string(&reply), heap.objects.due());
    }
    if let (29, &[function, query]) = (mode, args) {
        // Query 10 gates the debugger's structured names and source tables.
        if query == 20 {
            #[cfg(target_os = "linux")]
            if super::jit::enabled() { return 0; }
            return exec.nil;
        }
        // Query 6 lets the loader skip making diagnostic labels entirely.
        if query == 12 {
            return if super::perf::enabled() { 0 } else { exec.nil };
        }
        let Some(ctx) = (unsafe { exec.context.cast::<super::PollContext>().as_mut() }) else {
            return exec.nil;
        };
        // Only diagnostic reads follow the environment wrapper. A string
        // query names the exact descriptor supplied during installation.
        let function = if matches!(query, 0 | 2 | 4 | 6 | 8 | 10 | 14 | 16 | 18 | 22) {
            heap.objects.closure_body(function).unwrap_or(function)
        } else {
            function
        };
        // The code a closure runs, which identifies its compilation.
        if query == 16 {
            return function;
        }
        // CL:DISASSEMBLE: the listing of the version calls now enter.
        if query == 14 {
            return match listing(ctx, function) {
                Some(text) => allocation_result(exec, heap.string(&text), heap.objects.due()),
                None => exec.nil,
            };
        }
        let matches = |body: &super::Body| {
            std::ptr::from_ref(&*body.callable).addr() | crate::abi::CALLABLE_TAG as usize
                == function
        };
        let bodies = if let Some(arena) = ctx.helpers.as_deref_mut()
            && let Some(id) = arena.code.bodies.iter().rposition(matches)
        {
            // Keep this body in the tier it has. A caller that relies on
            // the size of its frame, such as the frames below the base
            // of a continuation, asks for this.
            if query == 22 {
                arena.retire_input(id);
                return function;
            }
            if let Some(name) = text(query) {
                arena.code.name_body(id, &name, false);
                #[cfg(target_os = "linux")]
                arena.code.refresh_debug(id, None, None);
                return function;
            }
            #[cfg(target_os = "linux")]
            if super::jit::enabled() && arena.code.debug_query(id, heap, query, text).is_some() {
                return function;
            }
            // A single-string vector labels the mapping without naming
            // the callable for reflection or automatic T2 selection.
            if super::perf::enabled()
                && let Some(mut labels) = heap.objects.vector_elements(query)
                && labels.len() == 1
                && let Some(label) = labels.next().and_then(text)
            {
                super::perf::publish("T1", &label, arena.code.text(id).unwrap());
                arena.code.perf_labels.insert(id, label);
                return function;
            }
            &arena.code.bodies[..]
        } else {
            ctx.bodies
        };
        let Some(owner) = bodies.iter().rev().find(|b| matches(b)) else {
            return exec.nil;
        };
        // Immutable arena identity, even if calls now enter promoted code.
        if query == 18 {
            return ((owner.callable.version >> 32) as usize) << 1;
        }
        let active = owner
            .callable
            .entry
            .load(std::sync::atomic::Ordering::Acquire);
        let current = bodies
            .iter()
            .chain(
                ctx.live
                    .as_ref()
                    .into_iter()
                    .flat_map(|live| live.installed.iter().map(|(body, _)| body)),
            )
            .rev()
            .find(|b| {
                b.specialized
                    && b.callable.entry.load(std::sync::atomic::Ordering::Acquire) == active
            })
            .unwrap_or(owner);
        return match query {
            0 => {
                if current.specialized || current.precompiled_t2 {
                    4
                } else {
                    2
                }
            }
            // Single mutator. The aligned counter is pinned outside GC space.
            2 => owner.counter.map_or(exec.nil, |p| unsafe {
                ((*p.as_ptr()).cumulative_heat() as usize) << 1
            }),
            4 => current.len << 1,
            6 => {
                if owner.version.baseline.is_none()
                    && std::ptr::eq(bodies.as_ptr(), ctx.bodies.as_ptr())
                {
                    0
                } else {
                    2
                }
            }
            // The name the definition published, for printing and
            // FUNCTION-LAMBDA-EXPRESSION; NIL for an anonymous body.
            8 => match owner.name.clone() {
                Some(name) => allocation_result(exec, heap.string(&name), heap.objects.due()),
                None => exec.nil,
            },
            // Required count, plus the maximum argument count (capped at
            // 2^20 - 1, which also stands for &REST or &KEY) times 2^20.
            10 => {
                let arity = &owner.metadata.arity;
                let max = (*arity.end()).min((1 << 20) - 1) as usize;
                ((*arity.start() as usize) | (max << 20)) << 1
            }
            _ => exec.nil,
        };
    }
    if let (28, &[command]) = (mode, args) {
        let Some(command) = text(command) else {
            return exec.nil;
        };
        let result = super::events::control(&command);
        return allocation_result(exec, heap.string(&result), heap.objects.due());
    }
    // Mode 27 was the CLI's text bridge. The Java and Python bridges now
    // use EGCL-FFI; the number stays reserved so later modes keep theirs.
    if mode == 27 {
        return exec.nil;
    }
    if let (26, &[path]) = (mode, args) {
        let Some(name) = text(path) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let entries = match std::fs::read_dir(name) {
            Ok(entries) => entries,
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::NotFound | std::io::ErrorKind::NotADirectory
                ) =>
            {
                return (-1isize as usize) << 1;
            }
            Err(_) => return exec.nil,
        };
        let mut names = String::new();
        for entry in entries {
            let Ok(entry) = entry else { return exec.nil };
            let Ok(name) = entry.file_name().into_string() else {
                return exec.nil;
            };
            names.push_str(&name);
            if std::fs::metadata(entry.path()).is_ok_and(|m| m.is_dir()) {
                names.push('/');
            }
            names.push('\0');
        }
        return allocation_result(exec, heap.string(&names), heap.objects.due());
    }
    if matches!(mode, 23 | 24) {
        if !exec.file_management {
            return exec.nil;
        }
        let result = match (mode, args) {
            (23, &[path]) => text(path).and_then(|p| std::fs::remove_file(p).ok()),
            (24, &[from, to]) => text(from).zip(text(to)).and_then(|(old, new)| {
                if std::fs::symlink_metadata(&old).ok()?.is_dir() {
                    return None;
                }
                std::fs::rename(old, new).ok()
            }),
            _ => None,
        };
        return result.map_or(exec.nil, |_| args[0]);
    }
    if let (19, &[path]) = (mode, args) {
        let Some(name) = text(path).filter(|_| exec.directory_creation) else {
            return exec.nil;
        };
        // A racing creator may win. An existing non-directory is an error.
        return match std::fs::create_dir(&name) {
            Ok(()) => 1 << 1,
            Err(e)
                if e.kind() == std::io::ErrorKind::AlreadyExists
                    && std::fs::metadata(&name).is_ok_and(|m| m.is_dir()) =>
            {
                0
            }
            Err(_) => exec.nil,
        };
    }
    if let (18, &[path]) = (mode, args) {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        let Some(metadata) = text(path).and_then(|name| std::fs::metadata(name).ok()) else {
            return exec.nil;
        };
        // Signed seconds preserve pre-1970 timestamps.
        #[cfg(windows)]
        return match metadata.modified() {
            Ok(time) => match time.duration_since(std::time::UNIX_EPOCH) {
                Ok(d) => (d.as_secs() as usize) << 1,
                Err(e) => (-(e.duration().as_secs_f64().ceil() as isize) as usize) << 1,
            },
            Err(_) => exec.nil,
        };
        #[cfg(any(unix, target_family = "wasm"))]
        return (metadata.mtime() as usize) << 1;
    }
    if let (17, &[path]) = (mode, args) {
        let Some(name) = text(path) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let path = std::path::Path::new(&name);
        let resolved = match std::fs::canonicalize(path) {
            Ok(path) => path,
            // Like SBCL, recognize a dangling final symlink as a file
            // in its own right. Resolve the containing directory only.
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                if !std::fs::symlink_metadata(path).is_ok_and(|m| m.is_symlink()) {
                    return (-1isize as usize) << 1;
                }
                let (Some(parent), Some(file)) = (path.parent(), path.file_name()) else {
                    return exec.nil;
                };
                let Ok(base) = std::fs::canonicalize(parent.join(".")) else {
                    return exec.nil;
                };
                base.join(file)
            }
            Err(_) => return exec.nil,
        };
        let Ok(metadata) = std::fs::symlink_metadata(&resolved) else {
            return exec.nil;
        };
        let Ok(mut name) = resolved.into_os_string().into_string() else {
            return exec.nil;
        };
        #[cfg(windows)]
        { name = super::windows::lisp_path(&name); }
        if metadata.is_dir() && !name.ends_with('/') {
            name.push('/');
        }
        return allocation_result(exec, heap.string(&name), heap.objects.due());
    }
    if let (16, &[argv, ..]) = (mode, args) {
        if !exec.subprocesses {
            return exec.nil;
        }
        // ARGV is a vector of a program and its arguments, or a string
        // for the shell (process.rs, `command`).
        let program = match text(argv) {
            Some(shell) => Some(super::process::Program::Shell(shell)),
            None => {
                let mut words = Vec::new();
                while let Some(word) = heap.element(argv, words.len()) {
                    let Some(arg) = text(word) else {
                        exec.pending = exec.type_error;
                        return 0;
                    };
                    words.push(arg);
                }
                (!words.is_empty()).then_some(super::process::Program::Argv(words))
            }
        };
        let Some(program) = program else {
            exec.pending = exec.type_error;
            return 0;
        };
        let mut command = super::process::command(&program);
        // An optional vector of three flags lets standard input, output
        // and error output be inherited instead of captured. Standard
        // input is otherwise the null device.
        let inherit = |i| {
            args.get(1)
                .and_then(|options| heap.element(*options, i))
                .is_some_and(|flag| flag != exec.nil)
        };
        let (input, output, error) = (inherit(0), inherit(1), inherit(2));
        command.stdin(if input {
            std::process::Stdio::inherit()
        } else {
            std::process::Stdio::null()
        });
        if output {
            command.stdout(std::process::Stdio::inherit());
        }
        if error {
            command.stderr(std::process::Stdio::inherit());
        }
        // As in Evergreen's process library, drain stdout and stderr
        // concurrently. No Lisp allocation or callback while waiting.
        let Ok(output) = command.output() else {
            return exec.nil;
        };
        let result = (|| {
            let code = output.status.code().map_or(-1, i64::from);
            // Windows reports a DWORD as an i32.
            #[cfg(windows)]
            let code = i64::from(code as u32);
            let status = (code as isize as usize) << 1;
            let stdout = heap.string(&String::from_utf8_lossy(&output.stdout))?;
            let stderr = heap.string(&String::from_utf8_lossy(&output.stderr))?;
            heap.objects.vector([status, stdout, stderr].into_iter())
        })();
        return allocation_result(exec, result, heap.objects.due());
    }
    if let (13 | 14, &[value]) = (mode, args) {
        fn send(mut stream: impl std::io::Write, text: String) -> std::io::Result<()> {
            stream.write_all(text.as_bytes())?;
            stream.flush()
        }
        let Some(string) = text(value) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let result = if mode == 13 {
            send(std::io::stdout().lock(), string)
        } else {
            send(std::io::stderr().lock(), string)
        };
        return if result.is_ok() { value } else { exec.nil };
    }
    if let (12, &[_]) = (mode, args) {
        return stdin_without_waiting(exec, heap);
    }
    if let (22, &[id, request @ (4 | 6)]) = (mode, args) {
        // %FILE-CHARACTER requests a UTF-8 chunk (2) or a complete line (3).
        let inputs = unsafe { &mut *exec.inputs.cast::<super::files::Inputs>() };
        return match inputs.chunk(id, request == 6, |text| heap.string(text)) {
            Ok(Some(result)) => allocation_result(exec, result, heap.objects.due()),
            Ok(None) => (-1isize as usize) << 1,
            Err(true) => (-2isize as usize) << 1,
            Err(false) => exec.nil,
        };
    }
    if matches!(mode, 7..=10 | 20..=22) {
        // The adapter lends the window's file table to this call.
        let inputs = unsafe { &mut *exec.inputs.cast::<super::files::Inputs>() };
        let result = match (mode, args) {
            (8, &[id, vector, start, end]) if (start | end) & 1 == 0 => heap
                .objects
                .octet_slice_mut(vector)
                .and_then(|v| v.get_mut(start >> 1..end >> 1))
                .and_then(|bytes| inputs.read_into(id, bytes))
                .map(|n| start + (n << 1)),
            (7, &[path]) => match heap.objects.octet_slice(path) {
                Some(bytes) => inputs.embedded(bytes),
                None => text(path).and_then(|s| inputs.open(s)),
            },
            (20, &[path, policy, direction]) if exec.file_output => {
                text(path).and_then(|s| inputs.output(s, policy, direction))
            }
            (21, &[id, vector, start, end]) if exec.file_output && (start | end) & 1 == 0 => heap
                .objects
                .octet_slice(vector)
                .and_then(|v| v.get(start >> 1..end >> 1))
                .and_then(|bytes| inputs.write(id, bytes)),
            (21, &[id, data]) if exec.file_output => {
                if data & 1 == 0 {
                    u8::try_from(data >> 1)
                        .ok()
                        .and_then(|byte| inputs.write(id, &[byte]))
                } else if let Some(bytes) = heap.objects.octet_slice(data) {
                    inputs.write(id, bytes)
                } else {
                    text(data).and_then(|s| inputs.write(id, s.as_bytes()))
                }
            }
            (22, &[id, peek @ (0 | 2)]) => inputs.character(id, peek != 0),
            _ => inputs.access(mode, args),
        };
        return result.unwrap_or(exec.nil);
    }
    if let (6 | 11, &[path]) = (mode, args) {
        let allowed = if mode == 6 {
            exec.directory_writable
        } else {
            exec.directory_removal
        };
        let Some(directory) = text(path).filter(|_| allowed) else {
            exec.pending = exec.type_error;
            return 0;
        };
        let result = if mode == 6 {
            std::env::set_current_dir(directory)
        } else {
            std::fs::remove_dir(directory)
        };
        return if result.is_ok() { path } else { exec.nil };
    }
    let Some(name) = args
        .first()
        .copied()
        .and_then(text)
        .filter(|s| !s.is_empty() && !s.contains(['\0', '=']))
    else {
        exec.pending = exec.type_error;
        return 0;
    };
    if mode == 0 && args.len() == 1 {
        let Ok(value) = std::env::var(name) else {
            return exec.nil;
        };
        return allocation_result(exec, heap.string(&value), heap.objects.due());
    }
    if !exec.environment_writable
        || super::embedded::STARTED.load(std::sync::atomic::Ordering::Acquire)
        || exec.parallel
        // SAFETY: a non-null context belongs to the active invocation.
        // Guarded windows refuse context-free writes at entry.
        || unsafe { exec.context.cast::<super::PollContext>().as_ref() }
            .and_then(|ctx| ctx.before_env_write)
            .is_some_and(|guard| !guard())
    {
        exec.pending = exec.type_error;
        return 0;
    }
    #[cfg(any(windows, target_family = "wasm"))]
    {
        // Rust's Windows implementation uses the Unicode environment.
        // WebAssembly has only the runtime's own copy.
        match (mode, args) {
            (1, &[_, value]) => {
                if let Some(bytes) = text(value).filter(|v| !v.contains('\0')) {
                    unsafe { std::env::set_var(name, bytes) };
                    return value;
                }
            }
            (2, &[_]) => {
                unsafe { std::env::remove_var(name) };
                return exec.nil;
            }
            _ => {}
        }
        exec.pending = exec.type_error;
        0
    }
    #[cfg(unix)]
    {
        let Ok(name) = CString::new(name) else {
            exec.pending = exec.type_error;
            return 0;
        };
        // SAFETY: The window owner guarantees exclusive environment access.
        // libc copies the strings and retains no pointers into Lisp storage.
        match (mode, args) {
            (1, &[_, value]) => {
                let Some(bytes) = text(value).and_then(|s| CString::new(s).ok()) else {
                    exec.pending = exec.type_error;
                    return 0;
                };
                if unsafe { setenv(name.as_ptr(), bytes.as_ptr(), 1) } == 0 {
                    return value;
                }
            }
            (2, &[_]) => {
                if unsafe { unsetenv(name.as_ptr()) } == 0 {
                    return exec.nil;
                }
            }
            _ => {
                exec.pending = exec.type_error;
                return 0;
            }
        }
        exec.pending = exec.storage_error;
        0
    }
}

/// Held by the thread reading a line of standard input. A blocked reader
/// also holds Rust's stdin lock, so LISTEN must not wait for that lock.
static STDIN_READER: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// An end of file that LISTEN or READ-CHAR-NO-HANG read. A terminal
/// reports Ctrl-D only once, so the next read must still see it.
static STDIN_EOF: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Standard input for LISTEN and READ-CHAR-NO-HANG: the rest of the line
/// Rust has buffered, or whatever whole characters the descriptor has
/// ready. Tagged -1 is end of file and -3 means no input is ready yet.
/// While another thread waits for a line, no input is ready here.
/// The listing of the code that calls to `function` enter now, chosen
/// as queries 0 and 4 choose it, or None if no installed body owns it
/// or this target has no decoder. The bodies stay installed while the
/// poll context borrows them.
fn listing(ctx: &super::PollContext, function: usize) -> Option<String> {
    use std::sync::atomic::Ordering::Acquire;
    let matches = |body: &super::Body| {
        std::ptr::from_ref(&*body.callable).addr() | crate::abi::CALLABLE_TAG as usize == function
    };
    let arena = ctx
        .helpers
        .as_deref()
        .filter(|a| a.code.bodies.iter().any(matches));
    let bodies = arena.map_or(ctx.bodies, |a| &a.code.bodies[..]);
    let owner = bodies.iter().rev().find(|b| matches(b))?;
    let active = owner.callable.entry.load(Acquire);
    let current = bodies
        .iter()
        .chain(
            ctx.live
                .iter()
                .flat_map(|live| live.installed.iter().map(|(b, _)| b)),
        )
        .rev()
        .find(|b| b.specialized && b.callable.entry.load(Acquire) == active)
        .unwrap_or(owner);
    // Where the chosen body's text starts, from the window that owns it.
    let mut live = ctx
        .live
        .iter()
        .flat_map(|live| live.ranges().zip(&live.installed));
    let start = if let Some((range, _)) = live.find(|(_, (b, _))| std::ptr::eq(b, current)) {
        range.start
    } else if let Some(arena) = arena {
        arena.code.base.as_ptr().addr() + current.start
    } else {
        ctx.registry
            .iter()
            .find(|r| std::ptr::eq(r.metadata, &current.metadata))?
            .start
    };
    let tier = if current.specialized || current.precompiled_t2 {
        "T2"
    } else {
        "T1"
    };
    let name = owner.name.as_deref().unwrap_or("anonymous function");
    // The text is RX and retained with its window.
    let bytes = unsafe { std::slice::from_raw_parts(start as *const u8, current.len) };
    listing_text(bytes, &current.metadata, name, tier)
}

#[cfg(all(any(target_os = "linux", windows), target_arch = "x86_64"))]
fn listing_text(
    bytes: &[u8],
    meta: &crate::object::Metadata,
    name: &str,
    tier: &str,
) -> Option<String> {
    Some(super::listing::x86_64(bytes, meta, name, tier))
}

#[cfg(target_arch = "s390x")]
fn listing_text(
    bytes: &[u8],
    meta: &crate::object::Metadata,
    name: &str,
    tier: &str,
) -> Option<String> {
    Some(super::listing::s390x(bytes, meta, name, tier))
}

#[cfg(target_arch = "aarch64")]
fn listing_text(
    bytes: &[u8],
    meta: &crate::object::Metadata,
    name: &str,
    tier: &str,
) -> Option<String> {
    Some(super::listing::aarch64(bytes, meta, name, tier))
}

#[cfg(target_family = "wasm")]
fn listing_text(
    bytes: &[u8],
    meta: &crate::object::Metadata,
    name: &str,
    tier: &str,
) -> Option<String> {
    Some(super::listing::wasm64(bytes, meta, name, tier))
}

#[cfg(not(any(all(any(target_os = "linux", windows), target_arch = "x86_64"), target_arch = "s390x", target_arch = "aarch64", target_family = "wasm")))]
fn listing_text(_: &[u8], _: &crate::object::Metadata, _: &str, _: &str) -> Option<String> {
    None
}

fn stdin_without_waiting(exec: &mut Execution, heap: &mut ConsSpace) -> usize {
    use std::io::BufRead;
    use std::sync::atomic::Ordering;
    let _reading = match STDIN_READER.try_lock() {
        Ok(guard) => guard,
        Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => return (-3isize as usize) << 1,
    };
    if STDIN_EOF.load(Ordering::Acquire) {
        return (-1isize as usize) << 1;
    }
    let mut stdin = std::io::stdin().lock();
    #[cfg(windows)]
    if !super::windows::stdin_ready() { return (-3isize as usize) << 1; }
    #[cfg(unix)]
    let flags = {
        let mut fd = libc::pollfd {
            fd: 0,
            events: libc::POLLIN,
            revents: 0,
        };
        // SAFETY: one valid pollfd and a zero timeout.
        let ready = unsafe { libc::poll(&mut fd, 1, 0) } > 0;
        // Rust's buffer may hold input the descriptor no longer reports.
        // Without readiness, refill only through a nonblocking descriptor.
        // SAFETY: plain descriptor flag queries and updates.
        if ready {
            None
        } else {
            let flags = unsafe { libc::fcntl(0, libc::F_GETFL) };
            if flags < 0 || unsafe { libc::fcntl(0, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
                return exec.nil;
            }
            Some(flags)
        }
    };
    let outcome = match stdin.fill_buf() {
        Ok([]) => Ok(None),
        Ok(bytes) => {
            let end = bytes
                .iter()
                .position(|&b| b == b'\n')
                .map_or(bytes.len(), |i| i + 1);
            match std::str::from_utf8(&bytes[..end]) {
                Ok(text) => Ok(Some((text.to_owned(), end))),
                Err(e) if e.valid_up_to() > 0 => {
                    let valid = e.valid_up_to();
                    Ok(Some((String::from_utf8_lossy(&bytes[..valid]).into_owned(), valid)))
                }
                // An invalid byte reads as a replacement character.
                Err(e) if e.error_len().is_some() => Ok(Some(("\u{fffd}".to_owned(), 1))),
                // A character split across reads is not ready yet.
                Err(_) => Err(true),
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => Err(true),
        Err(_) => Err(false),
    };
    #[cfg(unix)]
    if let Some(flags) = flags {
        // SAFETY: restore the descriptor's original flags.
        unsafe { libc::fcntl(0, libc::F_SETFL, flags) };
    }
    match outcome {
        Ok(None) => {
            STDIN_EOF.store(true, Ordering::Release);
            (-1isize as usize) << 1
        }
        Ok(Some((text, used))) => {
            stdin.consume(used);
            allocation_result(exec, heap.string(&text), heap.objects.due())
        }
        Err(true) => (-3isize as usize) << 1,
        Err(false) => exec.nil,
    }
}
