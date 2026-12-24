// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Optional in-process extensions for the single-threaded CLI. DSO handles
//! live until process exit. No Lisp address or callback crosses this boundary.
use super::Window;
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::OnceLock;

type Entry = unsafe extern "C" fn(usize, *const *const c_char) -> *mut c_char;
struct Bridge {
    path: CString,
    entry: OnceLock<Result<Entry, String>>,
}
static BACKENDS: OnceLock<[Option<Bridge>; 2]> = OnceLock::new();

impl Window {
    /// # Safety
    /// The CLI must trust the application, embedded libraries and their
    /// declared native signatures, trust configured absolute paths, invoke on one
    /// thread, and prevent environment writes once guest threads can run.
    pub unsafe fn configure_bridges(&mut self) -> bool {
        let backends = BACKENDS.get_or_init(|| {
            ["EGCL_JVM_BRIDGE", "EGCL_PYTHON_BRIDGE"].map(|name| {
                let path = std::env::var_os(name)?;
                Some(Bridge {
                    path: CString::new(path.as_encoded_bytes()).ok()?,
                    entry: OnceLock::new(),
                })
            })
        });
        self.native_libraries = true;
        self.bridges = backends.iter().any(Option::is_some);
        self.bridges
    }
}

#[cfg(windows)]
use super::windows::{dlopen, dlsym};
#[cfg(unix)]
unsafe extern "C" {
    fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
}
unsafe extern "C" {
    fn free(p: *mut c_void);
}

fn load(path: &CStr) -> Result<Entry, String> {
    if !std::path::Path::new(path.to_string_lossy().as_ref()).is_absolute() {
        return Err("EExpected absolute bridge library path".into());
    }
    // SAFETY: only the trusted path captured before running Lisp is used.
    unsafe {
        let library = dlopen(path.as_ptr(), 2); // RTLD_NOW | RTLD_LOCAL
        if !library.is_null() {
            let entry = dlsym(library, c"egcl_bridge_v1".as_ptr());
            if !entry.is_null() {
                return Ok(std::mem::transmute::<*mut c_void, Entry>(entry));
            }
        }
        #[cfg(windows)]
        return Err(format!("E{}", std::io::Error::last_os_error()));
        #[cfg(unix)]
        {
            let error = dlerror();
            Err(if error.is_null() {
                "EUnable to load bridge".into()
            } else {
                format!("E{}", CStr::from_ptr(error).to_string_lossy())
            })
        }
    }
}

pub(super) fn call(name: &str, request: &str) -> Option<String> {
    let index = match name {
        "jvm" => 0,
        "python" => 1,
        _ => return None,
    };
    let bridge = BACKENDS.get()?[index].as_ref()?;
    let entry = match bridge.entry.get_or_init(|| load(&bridge.path)) {
        Ok(f) => f,
        Err(message) => return Some(message.clone()),
    };
    let mut bytes = request.as_bytes().to_vec();
    bytes.push(0);
    let fields: Vec<_> = bytes
        .split_inclusive(|b| *b == 0)
        .map(|s| s.as_ptr().cast::<c_char>())
        .collect();
    // SAFETY: arguments remain alive for this synchronous call. The v1
    // entry returns a malloc-owned C string or NULL on allocation failure.
    unsafe {
        let started = super::events::begin();
        let result = entry(fields.len(), fields.as_ptr());
        super::events::finish(
            if index == 0 { "jvm" } else { "python" },
            fields.len(),
            started,
        );
        if result.is_null() {
            return None;
        }
        let answer = CStr::from_ptr(result).to_string_lossy().into_owned();
        free(result.cast());
        Some(answer)
    }
}
