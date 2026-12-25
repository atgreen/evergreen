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
    any(target_os = "linux", target_os = "android", all(windows, target_arch = "x86_64"))
))]
pub mod bignum;
pub mod code;
pub mod data;
pub mod heap;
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
    any(target_os = "linux", target_os = "android", all(windows, target_arch = "x86_64"))
))]
mod walk;

/// A host that embeds the runtime, such as an Android app, is not the
/// egcl executable. It names the file that carries the image and the
/// command line Lisp sees.
struct Embedding {
    executable: std::path::PathBuf,
    arguments: Vec<std::ffi::OsString>,
}
static EMBEDDING: std::sync::OnceLock<Embedding> = std::sync::OnceLock::new();

/// Run as if EXECUTABLE had been started with ARGUMENTS, the first of
/// which names the program. Call once, before any Lisp runs. Returns
/// false if the process already chose its embedding.
pub fn embed(executable: std::path::PathBuf, arguments: Vec<std::ffi::OsString>) -> bool {
    EMBEDDING.set(Embedding { executable, arguments }).is_ok()
}

/// The command line, including the program name.
pub fn arguments() -> Vec<std::ffi::OsString> {
    match EMBEDDING.get() {
        Some(e) => e.arguments.clone(),
        None => std::env::args_os().collect(),
    }
}

/// Open the running image, even if its original path has been replaced
/// by a newer build on Linux.
pub fn executable_file() -> std::io::Result<std::fs::File> {
    if let Some(e) = EMBEDDING.get() {
        return std::fs::File::open(&e.executable);
    }
    #[cfg(windows)]
    let path = std::env::current_exe()?;
    #[cfg(not(windows))]
    let path = "/proc/self/exe";
    std::fs::File::open(path)
}
