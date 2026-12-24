// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Native x64 Windows services used by the code window.
use super::{LoadError, NONE, PAGE, RO, RW, RX, WINDOW};
use std::ffi::{CStr, c_char, c_void};
use std::ptr::{NonNull, null_mut};

type Handle = *mut c_void;
const MEM_RESERVE: u32 = 0x2000;
const MEM_COMMIT: u32 = 0x1000;
const MEM_RELEASE: u32 = 0x8000;
const PAGE_NOACCESS: u32 = 1;
const PAGE_READWRITE: u32 = 4;
const PAGE_EXECUTE_READ: u32 = 0x20;

#[link(name = "kernel32")]
unsafe extern "system" {
    fn VirtualAlloc(addr: *mut u8, size: usize, flags: u32, prot: u32) -> *mut u8;
    fn VirtualFree(addr: *mut u8, size: usize, flags: u32) -> i32;
    fn VirtualProtect(addr: *mut u8, size: usize, prot: u32, old: *mut u32) -> i32;
    fn FlushInstructionCache(process: Handle, addr: *mut u8, size: usize) -> i32;
    fn GetCurrentProcess() -> Handle;
    fn GetProcessTimes(
        process: Handle,
        created: *mut u64,
        exited: *mut u64,
        kernel: *mut u64,
        user: *mut u64,
    ) -> i32;
    fn GetStdHandle(id: u32) -> Handle;
    fn GetFileType(h: Handle) -> u32;
    fn PeekNamedPipe(
        h: Handle,
        buffer: *mut u8,
        size: u32,
        read: *mut u32,
        available: *mut u32,
        remaining: *mut u32,
    ) -> i32;
    fn LoadLibraryW(name: *const u16) -> Handle;
    fn FreeLibrary(module: Handle) -> i32;
    fn GetModuleHandleW(name: *const u16) -> Handle;
    fn GetProcAddress(module: Handle, name: *const c_char) -> Handle;
}

// Reserve the whole address range, committing only pages the JIT touches.
pub(super) unsafe fn mmap(
    _: *mut u8,
    len: usize,
    prot: i32,
    _flags: i32,
    fd: i32,
    _offset: i64,
) -> *mut u8 {
    debug_assert!(matches!(prot, NONE | RW) && fd == -1);
    let (flags, access) = if prot == RW {
        (MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE)
    } else {
        (MEM_RESERVE, PAGE_NOACCESS)
    };
    // Keep a shared, read-only UNWIND_INFO within RVA reach of every
    // body. Callback pages use a leaf jump and need no extra space.
    let window = len == WINDOW && prot == NONE;
    let size = if window { len + PAGE } else { len };
    let p = unsafe { VirtualAlloc(null_mut(), size, flags, access) };
    if p.is_null() {
        return usize::MAX as *mut u8;
    }
    if window {
        unsafe {
            let info = p.add(WINDOW);
            if mprotect(info, PAGE, RW) != 0 {
                munmap(p, size);
                return usize::MAX as *mut u8;
            }
            info.copy_from_nonoverlapping(UNWIND.as_ptr(), UNWIND.len());
            if mprotect(info, PAGE, RO) != 0 {
                munmap(p, size);
                return usize::MAX as *mut u8;
            }
        }
    }
    p
}
pub(super) unsafe fn mprotect(p: *mut u8, len: usize, prot: i32) -> i32 {
    if len == 0 {
        return 0;
    }
    let protection = match prot {
        NONE => PAGE_NOACCESS,
        RO => 2,
        RW => PAGE_READWRITE,
        RX => PAGE_EXECUTE_READ,
        _ => return -1,
    };
    unsafe {
        if prot == RW && VirtualAlloc(p, len, MEM_COMMIT, PAGE_READWRITE).is_null() {
            return -1;
        }
        if VirtualProtect(p, len, protection, &mut 0) == 0 {
            return -1;
        }
        if prot == RX && FlushInstructionCache(GetCurrentProcess(), p, len) == 0 {
            return -1;
        }
    }
    0
}
pub(super) unsafe fn munmap(p: *mut u8, _len: usize) {
    unsafe {
        VirtualFree(p, 0, MEM_RELEASE);
    }
}

pub fn process_cpu_ns() -> u64 {
    let (mut kernel, mut user) = (0, 0);
    let ok =
        unsafe { GetProcessTimes(GetCurrentProcess(), &mut 0, &mut 0, &mut kernel, &mut user) };
    if ok == 0 { 0 } else { (kernel + user) * 100 }
}
pub(super) fn stdin_ready() -> bool {
    unsafe {
        let h = GetStdHandle(-10i32 as u32);
        match GetFileType(h) {
            1 => true,
            3 => {
                let mut available = 0;
                PeekNamedPipe(h, null_mut(), 0, null_mut(), &mut available, null_mut()) == 0
                    || available > 0
            }
            _ => false,
        }
    }
}

pub(super) unsafe fn dlopen(name: *const c_char, _flags: i32) -> Handle {
    let path = unsafe { CStr::from_ptr(name) }.to_string_lossy();
    let wide: Vec<_> = path.encode_utf16().chain([0]).collect();
    unsafe { LoadLibraryW(wide.as_ptr()) }
}
pub(super) unsafe fn dlclose(module: Handle) -> i32 {
    if unsafe { FreeLibrary(module) } == 0 {
        -1
    } else {
        0
    }
}
pub(super) unsafe fn dlsym(module: Handle, name: *const c_char) -> Handle {
    unsafe {
        if !module.is_null() {
            return GetProcAddress(module, name);
        }
        for lib in ["kernel32.dll", "ucrtbase.dll", "msvcrt.dll"] {
            let wide: Vec<_> = lib.encode_utf16().chain([0]).collect();
            let h = GetModuleHandleW(wide.as_ptr());
            if !h.is_null() {
                let p = GetProcAddress(h, name);
                if !p.is_null() {
                    return p;
                }
            }
        }
        null_mut()
    }
}
pub(crate) mod embedded {
    pub(crate) static STARTED: std::sync::atomic::AtomicBool =
        std::sync::atomic::AtomicBool::new(false);
    pub(crate) fn describe(_: &[u8]) -> Result<String, String> {
        Err("Embedded ELF libraries are unavailable on Windows".into())
    }
    pub(crate) fn load(_: &str, _: &[u8]) -> Result<(), String> {
        Err("Embedded ELF libraries are unavailable on Windows".into())
    }
    pub(crate) fn address(_: &str, _: &str) -> Option<usize> {
        None
    }
}
pub(crate) mod perf {
    pub(crate) fn enabled() -> bool {
        false
    }
    pub(crate) fn publish(_: &str, _: &str, _: &[u8]) {}
}

pub(super) fn lisp_path(name: &str) -> String {
    name.strip_prefix(r"\\?\")
        .unwrap_or(name)
        .replace('\\', "/")
}

// SYSTEMTIME in SDK order, starting with the year.
type SystemTime = [u16; 8];

#[repr(C)]
#[derive(Default)]
struct Zone {
    bias: i32,
    standard_name: [u16; 32],
    standard_date: SystemTime,
    standard_bias: i32,
    daylight_name: [u16; 32],
    daylight_date: SystemTime,
    daylight_bias: i32,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn FileTimeToSystemTime(ticks: *const i64, time: *mut SystemTime) -> i32;
    fn SystemTimeToFileTime(time: *const SystemTime, ticks: *mut i64) -> i32;
    fn GetTimeZoneInformationForYear(year: u16, current: *const (), zone: *mut Zone) -> i32;
    fn SystemTimeToTzSpecificLocalTime(
        zone: *const Zone,
        utc: *const SystemTime,
        local: *mut SystemTime,
    ) -> i32;
}

// Windows FILETIME starts in 1601, so this also covers Lisp's 1900 epoch.
// Applying the rules for the requested year avoids using today's DST bias
// to decode a date on the other side of a transition.
pub(super) fn local_offset(unix: i64) -> Option<(i64, bool)> {
    offset_in(unix, None)
}

fn offset_in(unix: i64, zone: Option<Zone>) -> Option<(i64, bool)> {
    const SECOND: i64 = 10_000_000;
    let ticks = unix.checked_add(11_644_473_600)?.checked_mul(SECOND)?;
    let mut utc = [0; 8];
    let mut local = [0; 8];
    let mut wall = 0;
    unsafe {
        if ticks < 0 || FileTimeToSystemTime(&ticks, &mut utc) == 0 {
            return None;
        }
        let zone = match zone {
            Some(zone) => zone,
            None => {
                let mut z = Zone::default();
                if GetTimeZoneInformationForYear(utc[0], std::ptr::null(), &mut z) == 0 {
                    return None;
                }
                z
            }
        };
        if SystemTimeToTzSpecificLocalTime(&zone, &utc, &mut local) == 0
            || SystemTimeToFileTime(&local, &mut wall) == 0
        {
            return None;
        }
        let offset = (wall - ticks) / SECOND;
        let dst = zone.daylight_date[1] != 0
            && offset != -60 * (i64::from(zone.bias) + i64::from(zone.standard_bias));
        Some((offset, dst))
    }
}

#[test]
fn windows_time_zone_transitions() {
    // Second Sunday in March, first Sunday in November.
    let eastern = || Zone {
        bias: 300,
        daylight_bias: -60,
        daylight_date: [0, 3, 0, 2, 2, 0, 0, 0],
        standard_date: [0, 11, 0, 1, 2, 0, 0, 0],
        ..Zone::default()
    };
    assert_eq!(offset_in(0, Some(Zone::default())), Some((0, false)));
    assert_eq!(
        offset_in(1_782_864_000, Some(eastern())),
        Some((-4 * 3600, true))
    );
    assert_eq!(
        offset_in(1_767_225_600, Some(eastern())),
        Some((-5 * 3600, false))
    );
    assert!(local_offset(0).is_some());
    assert!(local_offset(-2_208_988_800).is_some());
}

// Every verified x64 frame begins with PUSH RBP, MOV RBP,RSP. Unwind
// through RBP independently of local storage, spills and outgoing arguments.
// Version 1, four-byte prologue, two codes, frame register RBP with no bias.
// Offset 4: UWOP_SET_FPREG. Offset 1: UWOP_PUSH_NONVOL RBP.
const UNWIND: [u8; 8] = [1, 4, 2, 5, 4, 3, 1, 0x50];

#[repr(C)]
struct Function {
    begin: u32,
    end: u32,
    info: u32,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn RtlAddFunctionTable(table: *mut Function, count: u32, base: usize) -> u8;
    fn RtlDeleteFunctionTable(table: *mut Function) -> u8;
}

// Windows retains the address of the table, even when the Body vector moves.
pub(super) struct FunctionTable(Box<Function>);

impl FunctionTable {
    pub(super) fn register(
        base: NonNull<u8>,
        start: usize,
        text: &[u8],
    ) -> Result<Self, LoadError> {
        let (body, prefix) = crate::object::x64_prefix(text)?;
        // The optional counter and frameless path unwind as ordinary leaves.
        let mut table = Box::new(Function {
            begin: (start + text.len() - body.len() + prefix) as u32,
            end: (start + text.len()) as u32,
            info: WINDOW as u32,
        });
        if unsafe { RtlAddFunctionTable(&raw mut *table, 1, base.addr().get()) } == 0 {
            return Err(LoadError::Memory);
        }
        Ok(Self(table))
    }
}

impl Drop for FunctionTable {
    fn drop(&mut self) {
        // No code can be active when the owner releases the registration.
        if unsafe { RtlDeleteFunctionTable(&raw mut *self.0) } == 0 {
            // Returning would leave the OS with a dangling table pointer.
            std::process::abort();
        }
    }
}

#[test]
fn unwind_each_frame_boundary() {
    // Windows AMD64 CONTEXT. Only the integer/control words are needed.
    #[repr(C, align(16))]
    struct Context([u64; 154]);
    const RSP: usize = 152 / 8;
    const RBP: usize = 160 / 8;
    const RIP: usize = 248 / 8;
    unsafe extern "system" {
        fn RtlLookupFunctionEntry(pc: usize, base: *mut usize, history: Handle) -> *mut Function;
        fn RtlVirtualUnwind(
            kind: u32,
            base: usize,
            pc: usize,
            table: *mut Function,
            ctx: *mut Context,
            handler: *mut Handle,
            frame: *mut usize,
            pointers: Handle,
        ) -> Handle;
    }
    unsafe {
        let p = mmap(null_mut(), WINDOW, NONE, super::PRIVATE_ANONYMOUS, -1, 0);
        assert_ne!(p.addr(), usize::MAX);
        for carry in [0xf8, 0xf9] {
            let text = [
                0x55, 0x48, 0x89, 0xe5, 0x48, 0x83, 0xec, 0x20, carry, 0x48, 0x8d, 0x65, 0x00,
                0x5d, 0xc3,
            ];
            assert_eq!(mprotect(p, PAGE, RW), 0);
            p.copy_from_nonoverlapping(text.as_ptr(), text.len());
            assert_eq!(mprotect(p, PAGE, RX), 0);
            let table = FunctionTable::register(NonNull::new(p).unwrap(), 0, &text).unwrap();
            let stack = [0u64, 0, 0, 0, 0x1234, 0x5678];
            let fp = stack.as_ptr().add(4).addr() as u64;
            for offset in [0, 1, 4, 8, 9, 13, 14] {
                let pc = p.addr() + offset;
                let mut base = 0;
                let func = RtlLookupFunctionEntry(pc, &mut base, null_mut());
                assert!(!func.is_null());
                assert_eq!(base, p.addr());
                let mut ctx = Context([0; 154]);
                ctx.0[RIP] = pc as u64;
                ctx.0[RBP] = if (4..14).contains(&offset) {
                    fp
                } else {
                    0x1234
                };
                ctx.0[RSP] = match offset {
                    0 | 14 => fp + 8,
                    8 | 9 => fp - 32,
                    _ => fp,
                };
                RtlVirtualUnwind(
                    0,
                    base,
                    pc,
                    func,
                    &mut ctx,
                    &mut null_mut(),
                    &mut 0,
                    null_mut(),
                );
                assert_eq!(
                    (ctx.0[RSP], ctx.0[RBP], ctx.0[RIP]),
                    (fp + 16, 0x1234, 0x5678),
                    "pc +{offset}"
                );
            }
            drop(table);
            assert!(RtlLookupFunctionEntry(p.addr(), &mut 0, null_mut()).is_null());
        }
        munmap(p, WINDOW);
    }
}
