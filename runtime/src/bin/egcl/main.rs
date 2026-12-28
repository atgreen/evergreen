// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Stage-zero native compiler preview. SBCL, or the bootstrap Lisp named by
//! EGCL_HOST_LISP, hosts the embedded cross-compiler.
#[cfg(any(target_family = "wasm", all(
    any(
        target_arch = "x86_64",
        target_arch = "aarch64",
        target_arch = "s390x",
        target_arch = "powerpc64"
    ),
    any(
        target_os = "linux",
        target_os = "android",
        all(target_os = "macos", target_arch = "aarch64"),
        all(windows, target_arch = "x86_64")
    )
)))]
mod native;
#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;

fn main() -> std::process::ExitCode {
    // The library's own hook has no standard error to write to.
    #[cfg(target_family = "wasm")]
    ::std::panic::set_hook(Box::new(|info| eprintln!("egcl: {info}")));
    #[cfg(any(target_family = "wasm", all(
        any(
            target_arch = "x86_64",
            target_arch = "aarch64",
            target_arch = "s390x",
            target_arch = "powerpc64"
        ),
        any(
            target_os = "linux",
            target_os = "android",
            all(target_os = "macos", target_arch = "aarch64"),
            all(windows, target_arch = "x86_64")
        )
    )))]
    let result = native::run();
    #[cfg(not(any(target_family = "wasm", all(
        any(
            target_arch = "x86_64",
            target_arch = "aarch64",
            target_arch = "s390x",
            target_arch = "powerpc64"
        ),
        any(
            target_os = "linux",
            target_os = "android",
            all(target_os = "macos", target_arch = "aarch64"),
            all(windows, target_arch = "x86_64")
        )
    ))))]
    let result: Result<Option<u8>, String> =
        Err("the preview requires Linux x86-64, AArch64, s390x or ppc64le".into());
    match result {
        Ok(None) => std::process::ExitCode::SUCCESS,
        Ok(Some(status)) => std::process::ExitCode::from(status),
        Err(message) => {
            if !message.is_empty() {
                eprintln!("egcl: {message}");
            }
            std::process::ExitCode::FAILURE
        }
    }
}
