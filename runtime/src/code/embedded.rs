// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
/// What `embed` needs from an ELF shared object.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct ElfDynamic {
    pub class: u8,
    pub data: u8,
    pub machine: u16,
    pub soname: Option<String>,
    pub needed: Vec<String>,
}

const ET_DYN: u16 = 3;
const PT_LOAD: u32 = 1;
const PT_DYNAMIC: u32 = 2;
const DT_NULL: u64 = 0;
const DT_NEEDED: u64 = 1;
const DT_STRTAB: u64 = 5;
const DT_STRSZ: u64 = 10;
const DT_SONAME: u64 = 14;

/// Read the identity and dynamic dependencies of an ELF shared object, of
/// either class and byte order. Everything is bounds-checked: the bytes come
/// from an arbitrary file.
pub(crate) fn parse_elf_dynamic(bytes: &[u8]) -> Result<ElfDynamic, String> {
    if bytes.len() < 52 || &bytes[..4] != b"\x7fELF" {
        return Err("not an ELF file".into());
    }
    let (class, data) = (bytes[4], bytes[5]);
    let wide = match class {
        1 => false,
        2 => true,
        _ => return Err(format!("unknown ELF class {class}")),
    };
    let big = match data {
        1 => false,
        2 => true,
        _ => return Err(format!("unknown ELF byte order {data}")),
    };
    let at = |offset: u64, width: usize| -> Result<u64, String> {
        let start = usize::try_from(offset).map_err(|_| "ELF offset overflow".to_owned())?;
        let field = start
            .checked_add(width)
            .and_then(|end| bytes.get(start..end))
            .ok_or_else(|| "truncated ELF file".to_owned())?;
        let mut value = 0u64;
        for i in 0..width {
            let byte = if big { field[i] } else { field[width - 1 - i] };
            value = value << 8 | byte as u64;
        }
        Ok(value)
    };
    let word = if wide { 8 } else { 4 };
    let e_type = at(16, 2)? as u16;
    let machine = at(18, 2)? as u16;
    if e_type != ET_DYN {
        return Err("not a shared object (ELF type is not ET_DYN)".into());
    }
    let (phoff, phentsize, phnum) = if wide {
        (at(32, 8)?, at(54, 2)?, at(56, 2)?)
    } else {
        (at(28, 4)?, at(42, 2)?, at(44, 2)?)
    };
    if phentsize < if wide { 56 } else { 32 } {
        return Err("bad ELF program header size".into());
    }

    // Program headers: the PT_LOAD segments translate the string table's
    // virtual address to a file offset; PT_DYNAMIC locates the entries.
    if phoff
        .checked_add(phnum * phentsize)
        .is_none_or(|n| n > bytes.len() as u64)
    {
        return Err("ELF program headers outside file".into());
    }
    let mut loads = Vec::new();
    let mut dynamic = None;
    for i in 0..phnum {
        let ph = phoff + i * phentsize;
        let p_type = at(ph, 4)? as u32;
        let (offset, vaddr, filesz) = if wide {
            (at(ph + 8, 8)?, at(ph + 16, 8)?, at(ph + 32, 8)?)
        } else {
            (at(ph + 4, 4)?, at(ph + 8, 4)?, at(ph + 16, 4)?)
        };
        match p_type {
            PT_LOAD => loads.push((vaddr, offset, filesz)),
            PT_DYNAMIC => dynamic = Some((offset, filesz)),
            _ => {}
        }
    }
    let Some((dyn_offset, dyn_size)) = dynamic else {
        // A static shared object with no dependencies and no SONAME.
        return Ok(ElfDynamic {
            class,
            data,
            machine,
            soname: None,
            needed: Vec::new(),
        });
    };

    let (mut strtab, mut strsz, mut soname, mut needed) = (None, None, None, Vec::new());
    if dyn_offset
        .checked_add(dyn_size)
        .is_none_or(|n| n > bytes.len() as u64)
    {
        return Err("Invalid PT_DYNAMIC size".into());
    }
    let entry_size = 2 * word as u64;
    for i in 0..dyn_size / entry_size {
        let entry = dyn_offset + i * entry_size;
        let (tag, value) = (at(entry, word)?, at(entry + word as u64, word)?);
        match tag {
            DT_NULL => break,
            DT_NEEDED => needed.push(value),
            DT_STRTAB => strtab = Some(value),
            DT_STRSZ => strsz = Some(value),
            DT_SONAME => soname = Some(value),
            _ => {}
        }
    }
    if soname.is_none() && needed.is_empty() {
        return Ok(ElfDynamic {
            class,
            data,
            machine,
            soname: None,
            needed: Vec::new(),
        });
    }
    let strtab = strtab.ok_or("ELF dynamic section has no DT_STRTAB")?;
    let strsz = strsz.ok_or("ELF dynamic section has no DT_STRSZ")?;
    let strtab_offset = loads
        .iter()
        .find(|(vaddr, _, filesz)| strtab >= *vaddr && strtab - vaddr < *filesz)
        .and_then(|(vaddr, offset, _)| offset.checked_add(strtab - vaddr))
        .ok_or("DT_STRTAB is outside every loaded segment")?;
    if strtab_offset
        .checked_add(strsz)
        .is_none_or(|n| n > bytes.len() as u64)
    {
        return Err("Invalid DT_STRSZ".into());
    }
    let string = |index: u64| -> Result<String, String> {
        if index >= strsz {
            return Err("ELF string index outside DT_STRSZ".into());
        }
        let start = usize::try_from(strtab_offset + index).map_err(|_| "ELF offset overflow")?;
        let limit = usize::try_from(strtab_offset + strsz).map_err(|_| "ELF offset overflow")?;
        let table = bytes
            .get(start..limit.min(bytes.len()))
            .ok_or("truncated ELF string table")?;
        let end = table
            .iter()
            .position(|&b| b == 0)
            .ok_or("unterminated ELF string")?;
        String::from_utf8(table[..end].to_vec()).map_err(|_| "ELF string is not UTF-8".into())
    };
    Ok(ElfDynamic {
        class,
        data,
        machine,
        soname: soname.map(string).transpose()?,
        needed: needed.into_iter().map(string).collect::<Result<_, _>>()?,
    })
}

use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::{CStr, CString, c_char, c_void},
    fs::File,
    io::{Read, Seek, Write},
    os::fd::{AsRawFd, FromRawFd},
    sync::atomic::{AtomicBool, Ordering},
};

unsafe extern "C" {
    fn memfd_create(name: *const c_char, flags: u32) -> i32;
    fn fcntl(fd: i32, command: i32, ...) -> i32;
    fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
    fn dlclose(handle: *mut c_void) -> i32;
}
pub(super) static STARTED: AtomicBool = AtomicBool::new(false);
struct Library {
    file: File,
    handle: *mut c_void,
}
thread_local! {static LIBRARIES:RefCell<HashMap<String,Library>>=RefCell::default();}

fn checked(bytes: &[u8]) -> Result<ElfDynamic, String> {
    let elf = parse_elf_dynamic(bytes)?;
    let machine = if cfg!(target_arch = "x86_64") {
        62
    } else if cfg!(target_arch = "aarch64") {
        183
    } else if cfg!(target_arch = "powerpc64") {
        21
    } else {
        22
    };
    if elf.class != 2
        || elf.machine != machine
        || elf.data != if cfg!(target_endian = "little") { 1 } else { 2 }
    {
        return Err("ELF architecture does not match this runtime".into());
    }
    Ok(elf)
}

pub(super) fn describe(bytes: &[u8]) -> Result<String, String> {
    let elf = checked(bytes)?;
    Ok(std::iter::once(elf.soname.unwrap_or_default())
        .chain(elf.needed)
        .collect::<Vec<_>>()
        .join("\0"))
}

fn error() -> String {
    let p = unsafe { dlerror() };
    if p.is_null() {
        "dynamic loader failure".into()
    } else {
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

pub(super) fn load(name: &str, bytes: &[u8]) -> Result<(), String> {
    let elf = checked(bytes)?;
    let label = CString::new(name).map_err(|_| "NUL in library name")?;
    LIBRARIES.with_borrow_mut(|libs| {
        if let Some(lib) = libs.get_mut(name) {
            let mut previous = Vec::new();
            lib.file
                .rewind()
                .and_then(|_| lib.file.read_to_end(&mut previous))
                .map_err(|e| e.to_string())?;
            return if previous == bytes {
                Ok(())
            } else {
                Err(format!("Different library already loaded as {name}"))
            };
        }
        if let Some(soname) = elf.soname {
            if name != soname {
                return Err("Mismatched library SONAME".into());
            }
            let existing = unsafe { dlopen(label.as_ptr(), 2 | 4) }; // RTLD_NOW | RTLD_NOLOAD
            if !existing.is_null() {
                unsafe { dlclose(existing) };
                return Err(format!(
                    "Library {name} is already loaded from another source"
                ));
            }
        }
        // MFD_CLOEXEC | MFD_ALLOW_SEALING. Keep the file open for the
        // lifetime of the library, as glibc also caches by /proc path.
        let fd = unsafe { memfd_create(label.as_ptr(), 3) };
        if fd < 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
        let mut file = unsafe { File::from_raw_fd(fd) };
        file.write_all(bytes).map_err(|e| e.to_string())?;
        // F_ADD_SEALS: seal, shrink, grow, write.
        if unsafe { fcntl(file.as_raw_fd(), 1033, 15i32) } < 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
        let path = CString::new(format!("/proc/self/fd/{fd}")).unwrap();
        STARTED.store(true, Ordering::Release);
        let handle = unsafe { dlopen(path.as_ptr(), 2) };
        if handle.is_null() {
            return Err(error());
        }
        libs.insert(name.to_string(), Library { file, handle });
        Ok(())
    })
}

// The CLI trusts the application and the declared C signature. Retain
// library and symbol names on the Lisp side, never raw pointers in images.
pub(super) fn symbol(name: &str, symbol: &str, invoke: bool) -> Result<i32, String> {
    let key = CString::new(symbol).map_err(|_| "NUL in symbol name")?;
    LIBRARIES.with_borrow(|libs| {
        let library = libs.get(name).ok_or("Library is not loaded")?;
        let ptr = unsafe { dlsym(library.handle, key.as_ptr()) };
        if ptr.is_null() {
            return Err(error());
        }
        if !invoke {
            return Ok(0);
        }
        let function =
            unsafe { std::mem::transmute::<*mut c_void, unsafe extern "C" fn() -> i32>(ptr) };
        Ok(unsafe { function() })
    })
}
