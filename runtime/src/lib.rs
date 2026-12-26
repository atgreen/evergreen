// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

pub mod abi {
    include!(concat!(env!("OUT_DIR"), "/abi.rs"));
}
#[cfg(all(
    any(
        target_arch = "x86_64",
        target_arch = "aarch64",
        target_arch = "s390x",
        target_arch = "powerpc64"
    ),
    any(target_os = "linux", target_os = "android", all(target_os = "macos", target_arch = "aarch64"), all(windows, target_arch = "x86_64"))
))]
pub mod bignum;
pub mod code;
pub mod data;
#[cfg(any(target_os = "linux", target_os = "macos"))]
pub mod diagnostic_protocol;
pub mod heap;
#[cfg(any(target_os = "macos", test))]
pub mod macho;
pub mod object;
pub mod osr;
pub mod verify;

// An Android app loads the runtime as a shared library. The binary's
// startup modules refer to this crate by name.
#[cfg(all(target_os = "android", feature = "android-app"))]
extern crate self as egcl_runtime;
#[cfg(all(target_os = "android", feature = "android-app"))]
mod android;
#[cfg(all(
    any(
        target_arch = "x86_64",
        target_arch = "aarch64",
        target_arch = "s390x",
        target_arch = "powerpc64"
    ),
    any(target_os = "linux", target_os = "android", all(target_os = "macos", target_arch = "aarch64"), all(windows, target_arch = "x86_64"))
))]
mod walk;

/// A host that embeds the runtime, such as an Android app, is not the
/// egcl executable. It names the file that carries the image and the
/// command line Lisp sees.
struct Embedding {
    executable: std::path::PathBuf,
    arguments: Vec<std::ffi::OsString>,
}
static EMBEDDING: std::sync::RwLock<Option<Embedding>> = std::sync::RwLock::new(None);

/// Run as if EXECUTABLE had been started with ARGUMENTS, the first of
/// which names the program. Call before Lisp runs. A host may start Lisp
/// again later in the process, as Android does for a new Activity.
pub fn embed(executable: std::path::PathBuf, arguments: Vec<std::ffi::OsString>) {
    *EMBEDDING.write().unwrap_or_else(|e| e.into_inner()) = Some(Embedding { executable, arguments });
}

fn embedding<T>(f: impl FnOnce(&Embedding) -> T) -> Option<T> {
    EMBEDDING.read().unwrap_or_else(|e| e.into_inner()).as_ref().map(f)
}

/// The command line, including the program name.
pub fn arguments() -> Vec<std::ffi::OsString> {
    embedding(|e| e.arguments.clone()).unwrap_or_else(|| std::env::args_os().collect())
}

/// Open the running image, even if its original path has been replaced
/// by a newer build on Linux.
pub fn executable_file() -> std::io::Result<std::fs::File> {
    if let Some(path) = embedding(|e| e.executable.clone()) {
        return std::fs::File::open(path);
    }
    #[cfg(any(windows, target_os = "macos"))]
    let path = std::env::current_exe()?;
    #[cfg(not(any(windows, target_os = "macos")))]
    let path = "/proc/self/exe";
    std::fs::File::open(path)
}
