// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! SPIKE (eg2-kqgu.2): an Android NativeActivity library that starts EGCL.
//! It runs the bundled REPL image that ships beside it as
//! lib/<abi>/libegclimage.so, evaluates one form on a worker thread and
//! sends standard output and error to logcat. The API 4 surface comes later.
#![allow(dead_code, unused_imports, unused_variables, unused_mut)]

#[path = "../bin/egcl/native.rs"]
mod native;

use std::ffi::{CStr, CString, OsString, c_char, c_int, c_void};
use std::io::{BufRead, BufReader};
use std::os::fd::FromRawFd;
use std::path::PathBuf;

#[repr(C)]
struct ANativeActivity {
    callbacks: *mut c_void,
    vm: *mut c_void,
    env: *mut c_void,
    clazz: *mut c_void,
    internal_data_path: *const c_char,
    external_data_path: *const c_char,
    sdk_version: i32,
    instance: *mut c_void,
    asset_manager: *mut c_void,
    obb_path: *const c_char,
}

#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(priority: c_int, tag: *const c_char, text: *const c_char) -> c_int;
}

const INFO: c_int = 4;
const ERROR: c_int = 6;

fn log(priority: c_int, text: &str) {
    let text = CString::new(text.replace('\0', "\\0")).unwrap();
    unsafe { __android_log_write(priority, c"egcl".as_ptr(), text.as_ptr()) };
}

/// Send fds 1 and 2 through a pipe to logcat, one line per entry.
fn redirect_output() {
    let mut fds = [0; 2];
    if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
        return;
    }
    unsafe {
        libc::dup2(fds[1], 1);
        libc::dup2(fds[1], 2);
        libc::close(fds[1]);
    }
    let reader = unsafe { std::fs::File::from_raw_fd(fds[0]) };
    let _ = std::thread::Builder::new().name("egcl-stdout".into()).spawn(move || {
        for line in BufReader::new(reader).lines().map_while(Result::ok) {
            log(INFO, &line);
        }
    });
}

/// The directory that holds this library, where Android extracts lib/<abi>/.
fn library_directory() -> Option<PathBuf> {
    let mut info: libc::Dl_info = unsafe { std::mem::zeroed() };
    let here = ANativeActivity_onCreate as *const c_void;
    if unsafe { libc::dladdr(here, &mut info) } == 0 || info.dli_fname.is_null() {
        return None;
    }
    let path = unsafe { CStr::from_ptr(info.dli_fname) }.to_string_lossy().into_owned();
    PathBuf::from(path).parent().map(PathBuf::from)
}

const FORM: &str = r#"(progn
  (format t "EGCL ~A on ~A ~A~%" (lisp-implementation-version) (software-type) (machine-type))
  (format t "features: ~S~%" (remove-if-not (lambda (f) (member f '(:android :linux :x86-64 :arm64))) *features*))
  (defun egcl-square (x) (* x x))
  (format t "compiled on device: (egcl-square 12) = ~D, tier ~D~%" (egcl-square 12) (egcl-ext:function-tier 'egcl-square))
  (format t "bignum: ~D~%" (expt 2 100))
  (finish-output))"#;

#[unsafe(no_mangle)]
pub extern "C" fn ANativeActivity_onCreate(activity: *mut ANativeActivity, _saved: *mut c_void, _size: usize) {
    redirect_output();
    let data = unsafe { CStr::from_ptr((*activity).internal_data_path) }.to_string_lossy().into_owned();
    let Some(image) = library_directory().map(|d| d.join("libegclimage.so")) else {
        log(ERROR, "cannot find this library's directory");
        return;
    };
    log(INFO, &format!("starting EGCL from {} with home {data}", image.display()));
    let spawned = std::thread::Builder::new().name("egcl-android".into()).stack_size(16 << 20).spawn(move || {
        // SAFETY: no other thread reads the environment yet.
        unsafe {
            std::env::set_var("HOME", &data);
            std::env::set_var("XDG_CACHE_HOME", format!("{data}/cache"));
        }
        let args = ["egcl", "--no-init", "--eval", FORM].map(OsString::from).to_vec();
        if !egcl_runtime::embed(image, args) {
            log(ERROR, "EGCL was already embedded in this process");
            return;
        }
        let started = std::time::Instant::now();
        let result = native::run();
        log(INFO, &format!("EGCL finished with {result:?} after {:?}", started.elapsed()));
    });
    if let Err(e) = spawned {
        log(ERROR, &format!("cannot start the EGCL thread: {e}"));
    }
}
