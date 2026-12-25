// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Stage-zero native compiler preview. SBCL, or the bootstrap Lisp named by
//! EGCL_HOST_LISP, hosts the embedded cross-compiler.
#[cfg(all(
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
))]
mod native;

fn main() -> std::process::ExitCode {
    #[cfg(all(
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
    ))]
    let result = native::run();
    #[cfg(not(all(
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
