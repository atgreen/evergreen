// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Linux perf map and jitdump v1. Report the relocated RX bytes, not
//! the object file. The executable file mapping advertises the dump to perf.
use std::{
    fs::{File, OpenOptions},
    io::{self, Write},
    os::unix::{fs::OpenOptionsExt, io::AsRawFd},
    sync::{Mutex, OnceLock},
};

unsafe extern "C" {
    fn clock_gettime(clock: i32, time: *mut [i64; 2]) -> i32;
    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    fn gettid() -> i32;
}

#[cfg(target_os = "macos")]
unsafe fn gettid() -> i32 {
    let mut id = 0u64;
    unsafe { libc::pthread_threadid_np(0, &mut id) };
    id as i32
}

// glibc before 2.30 lacks the gettid wrapper. The jitdump field is
// always 32 bits, even when syscall returns a 64-bit long.
#[cfg(target_os = "linux")]
unsafe fn gettid() -> i32 {
    unsafe { libc::syscall(libc::SYS_gettid) as i32 }
}

fn now() -> u64 {
    let mut ts = [0; 2];
    // CLOCK_MONOTONIC matches perf record -k 1.
    unsafe { clock_gettime(1, &mut ts) };
    ts[0] as u64 * 1_000_000_000 + ts[1] as u64
}

struct Output {
    map: Option<File>,
    dump: Option<File>,
    index: u64,
}

fn open(variable: &str, default: impl FnOnce() -> String, dump: bool) -> Option<File> {
    let path = std::env::var(variable).ok()?;
    if path.is_empty() || path == "0" {
        return None;
    }
    let path = if path == "1" { default() } else { path };
    let create = || -> io::Result<File> {
        let mut f = OpenOptions::new()
            .create_new(true)
            .mode(0o600)
            .read(true)
            .write(true)
            .open(&path)?;
        if dump {
            let machine = if cfg!(target_arch = "x86_64") {
                62
            } else if cfg!(target_arch = "aarch64") {
                183
            } else if cfg!(target_arch = "powerpc64") {
                21
            } else {
                22
            };
            for word in [0x4a695444u32, 1, 40, machine, 0, std::process::id()] {
                f.write_all(&word.to_ne_bytes())?;
            }
            f.write_all(&now().to_ne_bytes())?;
            f.write_all(&0u64.to_ne_bytes())?;
            // Keep this one marker mapping alive for the process lifetime.
            let marker = unsafe { super::mmap(std::ptr::null_mut(), 40, 5, 2, f.as_raw_fd(), 0) };
            if marker.addr() == usize::MAX {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(f)
    };
    create()
        .map_err(|e| eprintln!("egcl: {variable} {path}: {e}"))
        .ok()
}

static OUTPUT: OnceLock<Option<Mutex<Output>>> = OnceLock::new();

pub(super) fn enabled() -> bool {
    OUTPUT.get().is_some_and(Option::is_some)
}

pub(super) fn publish(tier: &str, name: &str, bytes: &[u8]) {
    let Some(output) = OUTPUT.get_or_init(|| {
        let map = open("EGCL_PERF_MAP", || format!("/tmp/perf-{}.map", std::process::id()), false);
        let dump = open("EGCL_PERF_JITDUMP", || format!("jit-{}.dump", std::process::id()), true);
        (map.is_some() || dump.is_some()).then(|| {
            Mutex::new(Output {
                map,
                dump,
                index: 0,
            })
        })
    }) else {
        return;
    };
    let Ok(mut out) = output.lock() else { return };
    let address = bytes.as_ptr().addr() as u64;
    let size = bytes.len() as u64;
    let label = format!(
        "{tier}:{}",
        name.replace(|c: char| c.is_control() || c.is_whitespace(), "_")
    );
    if let Some(map) = &mut out.map
        && let Err(e) = writeln!(map, "{address:x} {size:x} {label}")
    {
        eprintln!("egcl: perf map: {e}");
        out.map = None;
    }
    out.index += 1;
    let index = out.index;
    if let Some(dump) = &mut out.dump {
        let Ok(len) = u32::try_from(56 + label.len() + 1 + bytes.len()) else {
            return;
        };
        let mut record = Vec::with_capacity(len as usize);
        record.extend(0u32.to_ne_bytes());
        record.extend(len.to_ne_bytes());
        record.extend(now().to_ne_bytes());
        record.extend(std::process::id().to_ne_bytes());
        record.extend(unsafe { gettid() }.to_ne_bytes());
        for word in [address, address, size, index] {
            record.extend(word.to_ne_bytes())
        }
        record.extend(label.as_bytes());
        record.push(0);
        record.extend(bytes);
        if let Err(e) = dump.write_all(&record) {
            eprintln!("egcl: jitdump: {e}");
            out.dump = None;
        }
    }
}
