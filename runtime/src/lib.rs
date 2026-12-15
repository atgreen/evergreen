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
    any(target_os = "linux", target_os = "android")
))]
pub mod bignum;
pub mod code;
pub mod data;
pub mod heap;
pub mod object;
pub mod osr;
pub mod verify;
#[cfg(all(
    any(
        target_arch = "x86_64",
        target_arch = "aarch64",
        target_arch = "s390x",
        target_arch = "powerpc64"
    ),
    any(target_os = "linux", target_os = "android")
))]
mod walk;
