//! Linux process environment for the single-threaded bootstrap CLI.
use super::{ConsSpace, Execution, PackedString, Window, allocation_result};
use std::ffi::{CString, c_char};

unsafe extern "C" {
    fn setenv(name: *const c_char, value: *const c_char, overwrite: i32) -> i32;
    fn unsetenv(name: *const c_char) -> i32;
}

impl Window {
    /// Keep compiler identity per window so an embedder may run different images.
    pub fn set_compiler_id(&mut self, id: u64) {
        self.compiler_id = id;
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
            hash.write(&std::fs::read("/proc/self/exe").ok()?);
            let _ = BINARY.set(hash.finish());
        }
        Some(format!("{:016x}{compiler_id:016x}", BINARY.get()?))
    }

    /// Allow Lisp code to mutate the process environment.
    ///
    /// # Safety
    /// No other thread or signal handler may access the environment,
    /// including through libc, during any invocation of this window.
    pub unsafe fn enable_environment_writes(&mut self) {
        self.environment_writable = true;
    }
}

// As with FORMAT, the caller spills live words and passes a borrowed
// argument slice. No Lisp call or collection can occur inside the helper.
pub(super) unsafe extern "C" fn access(
    exec: *mut Execution,
    mode: u32,
    ptr: *const usize,
    len: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let args = unsafe { std::slice::from_raw_parts(ptr, len) };
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    if args.is_empty() {
        let value = match mode {
            3 => Window::build_fingerprint(exec.compiler_id).and_then(|id| heap.string(&id)),
            4 => heap.string(env!("CARGO_PKG_VERSION")),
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
    let Some(name) = args
        .first()
        .copied()
        .and_then(text)
        .filter(|s| !s.is_empty() && !s.contains(['\0', '=']))
    else {
        exec.pending = exec.type_error;
        return 0;
    };
    if mode == 0 && len == 1 {
        let Ok(value) = std::env::var(name) else {
            return exec.nil;
        };
        return allocation_result(exec, heap.string(&value), heap.objects.due());
    }
    if !exec.environment_writable {
        exec.pending = exec.type_error;
        return 0;
    }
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
