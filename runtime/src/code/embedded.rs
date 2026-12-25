// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
/// What `embed` needs from an ELF shared object.
#[cfg(any(not(target_os = "macos"), test))]
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct ElfDynamic {
    pub class: u8,
    pub data: u8,
    pub machine: u16,
    pub soname: Option<String>,
    pub needed: Vec<String>,
}

#[cfg(any(not(target_os = "macos"), test))]
const ET_DYN: u16 = 3;
#[cfg(any(not(target_os = "macos"), test))]
const PT_LOAD: u32 = 1;
#[cfg(any(not(target_os = "macos"), test))]
const PT_DYNAMIC: u32 = 2;
#[cfg(any(not(target_os = "macos"), test))]
const DT_NULL: u64 = 0;
#[cfg(any(not(target_os = "macos"), test))]
const DT_NEEDED: u64 = 1;
#[cfg(any(not(target_os = "macos"), test))]
const DT_STRTAB: u64 = 5;
#[cfg(any(not(target_os = "macos"), test))]
const DT_STRSZ: u64 = 10;
#[cfg(any(not(target_os = "macos"), test))]
const DT_SONAME: u64 = 14;

/// Read the identity and dynamic dependencies of an ELF shared object, of
/// either class and byte order. Everything is bounds-checked: the bytes come
/// from an arbitrary file.
#[cfg(any(not(target_os = "macos"), test))]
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

#[cfg(any(target_os = "macos", test))]
const MH_MAGIC_64: u32 = 0xfeed_facf;
#[cfg(any(target_os = "macos", test))]
const CPU_TYPE_ARM64: u32 = 0x0100_000c;
#[cfg(any(target_os = "macos", test))]
const MH_DYLIB: u32 = 6;
#[cfg(any(target_os = "macos", test))]
const MH_BUNDLE: u32 = 8;
#[cfg(any(target_os = "macos", test))]
const LC_LOAD_DYLIB: u32 = 0xc;
#[cfg(any(target_os = "macos", test))]
const LC_ID_DYLIB: u32 = 0xd;
#[cfg(any(target_os = "macos", test))]
const LC_LOAD_WEAK_DYLIB: u32 = 0x8000_0018;
#[cfg(any(target_os = "macos", test))]
const LC_REEXPORT_DYLIB: u32 = 0x8000_001f;
#[cfg(any(target_os = "macos", test))]
const LC_LOAD_UPWARD_DYLIB: u32 = 0x8000_0023;

/// The install name and dependencies of a thin little-endian 64-bit
/// Mach-O dylib or bundle, and its CPU type.
#[cfg(any(target_os = "macos", test))]
pub(crate) fn parse_macho_dylib(bytes: &[u8]) -> Result<(u32, Option<String>, Vec<String>), String> {
    let at = |offset: usize| -> Result<u32, String> {
        bytes
            .get(offset..offset + 4)
            .map(|b| u32::from_le_bytes(b.try_into().unwrap()))
            .ok_or_else(|| "truncated Mach-O file".to_owned())
    };
    match at(0)? {
        MH_MAGIC_64 => {}
        0xcafe_babe | 0xbeba_feca => {
            return Err("universal Mach-O files are not supported; extract one with lipo -thin".into());
        }
        _ => return Err("not a Mach-O file".into()),
    }
    let (cpu, kind, count) = (at(4)?, at(12)?, at(16)? as usize);
    if kind != MH_DYLIB && kind != MH_BUNDLE {
        return Err("not a dynamic library (Mach-O type is not MH_DYLIB or MH_BUNDLE)".into());
    }
    let (mut id, mut needed, mut command) = (None, Vec::new(), 32usize);
    for _ in 0..count {
        let (kind, size) = (at(command)?, at(command + 4)? as usize);
        let end = command.checked_add(size).filter(|&e| size >= 8 && e <= bytes.len());
        let end = end.ok_or("Mach-O load command outside file")?;
        if matches!(kind, LC_ID_DYLIB | LC_LOAD_DYLIB | LC_LOAD_WEAK_DYLIB | LC_REEXPORT_DYLIB | LC_LOAD_UPWARD_DYLIB) {
            let start = command + at(command + 8)? as usize;
            let field = bytes.get(start..end).ok_or("Mach-O dylib name outside its command")?;
            let length = field.iter().position(|&b| b == 0).unwrap_or(field.len());
            let name = String::from_utf8(field[..length].to_vec()).map_err(|_| "Mach-O name is not UTF-8")?;
            if kind == LC_ID_DYLIB {
                id = Some(name);
            } else {
                needed.push(name);
            }
        }
        command = end;
    }
    Ok((cpu, id, needed))
}

use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::{CStr, CString, c_char, c_void},
    fs::File,
    io::{Read, Seek, Write},
    sync::atomic::{AtomicBool, Ordering},
};

unsafe extern "C" {
    #[cfg(not(target_os = "macos"))]
    fn memfd_create(name: *const c_char, flags: u32) -> i32;
    #[cfg(not(target_os = "macos"))]
    fn fcntl(fd: i32, command: i32, ...) -> i32;
    fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
    fn dlclose(handle: *mut c_void) -> i32;
}
const RTLD_NOW: i32 = libc::RTLD_NOW;
const RTLD_NOLOAD: i32 = libc::RTLD_NOLOAD;
pub(super) static STARTED: AtomicBool = AtomicBool::new(false);
struct Library {
    file: File,
    handle: *mut c_void,
}
thread_local! {static LIBRARIES:RefCell<HashMap<String,Library>>=RefCell::default();}

/// A library's own name and the names it needs.
struct Linkage {
    soname: Option<String>,
    needed: Vec<String>,
}

#[cfg(target_os = "macos")]
fn checked(bytes: &[u8]) -> Result<Linkage, String> {
    let (cpu, soname, needed) = parse_macho_dylib(bytes)?;
    if cpu != CPU_TYPE_ARM64 {
        return Err("Mach-O architecture does not match this runtime".into());
    }
    Ok(Linkage { soname, needed })
}

#[cfg(not(target_os = "macos"))]
fn checked(bytes: &[u8]) -> Result<Linkage, String> {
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
    Ok(Linkage {
        soname: elf.soname,
        needed: elf.needed,
    })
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

/// A file holding BYTES that dlopen can open by the returned path, and
/// a path to remove once it has. Keep the file open for the lifetime of
/// the library: glibc caches by /proc path, and a reload compares it.
#[cfg(not(target_os = "macos"))]
fn materialize(label: &CStr, bytes: &[u8]) -> Result<(File, CString, Option<std::path::PathBuf>), String> {
    use std::os::fd::{AsRawFd, FromRawFd};
    // MFD_CLOEXEC | MFD_ALLOW_SEALING.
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
    Ok((file, CString::new(format!("/proc/self/fd/{fd}")).unwrap(), None))
}

/// Darwin has no memfd. Write the library to a private directory, named
/// by the last part of its name, and remove it once dyld has mapped it:
/// a later library that needs it finds the loaded image by install name.
#[cfg(target_os = "macos")]
fn materialize(label: &CStr, bytes: &[u8]) -> Result<(File, CString, Option<std::path::PathBuf>), String> {
    use std::os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::OpenOptionsExt,
    };
    let base = std::env::var_os("TMPDIR").unwrap_or_else(|| "/tmp".into());
    let mut template = std::path::Path::new(&base).join("egcl-library.XXXXXXXX").into_os_string().into_vec();
    template.push(0);
    if unsafe { libc::mkdtemp(template.as_mut_ptr().cast()) }.is_null() {
        return Err(std::io::Error::last_os_error().to_string());
    }
    template.pop();
    let directory = std::path::PathBuf::from(std::ffi::OsString::from_vec(template));
    let leaf = label.to_bytes().rsplit(|&b| b == b'/').next().filter(|l| !l.is_empty() && *l != b"..");
    let path = directory.join(std::ffi::OsStr::from_bytes(leaf.unwrap_or(b"library")));
    let written = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o700)
        .open(&path)
        .and_then(|mut f| f.write_all(bytes));
    let file = written.and_then(|_| File::open(&path));
    let c_path = CString::new(path.as_os_str().as_bytes()).unwrap();
    match file {
        Ok(file) => Ok((file, c_path, Some(directory))),
        Err(e) => {
            let _ = std::fs::remove_dir_all(&directory);
            Err(e.to_string())
        }
    }
}

pub(super) fn load(name: &str, bytes: &[u8]) -> Result<(), String> {
    let linkage = checked(bytes)?;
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
        if let Some(soname) = linkage.soname {
            if name != soname {
                return Err("Mismatched library SONAME".into());
            }
            let existing = unsafe { dlopen(label.as_ptr(), RTLD_NOW | RTLD_NOLOAD) };
            if !existing.is_null() {
                unsafe { dlclose(existing) };
                return Err(format!(
                    "Library {name} is already loaded from another source"
                ));
            }
        }
        let (file, path, scratch) = materialize(&label, bytes)?;
        STARTED.store(true, Ordering::Release);
        let handle = unsafe { dlopen(path.as_ptr(), RTLD_NOW) };
        let failure = handle.is_null().then(error);
        if let Some(directory) = scratch {
            let _ = std::fs::remove_dir_all(directory);
        }
        if let Some(message) = failure {
            return Err(message);
        }
        libs.insert(name.to_string(), Library { file, handle });
        Ok(())
    })
}

/// The address of SYMBOL in the embedded library loaded as NAME, for
/// EGCL-FFI:FOREIGN-SYMBOL-POINTER.
pub(super) fn address(name: &str, symbol: &str) -> Option<usize> {
    let key = CString::new(symbol).ok()?;
    LIBRARIES.with_borrow(|libs| {
        let library = libs.get(name)?;
        Some(unsafe { dlsym(library.handle, key.as_ptr()) } as usize).filter(|&p| p != 0)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dylib_command(kind: u32, name: &str) -> Vec<u8> {
        let mut text = name.as_bytes().to_vec();
        text.push(0);
        let size = (24 + text.len()).next_multiple_of(8);
        let mut command = Vec::new();
        for word in [kind, size as u32, 24, 0, 0, 0] {
            command.extend(word.to_le_bytes());
        }
        command.extend(text);
        command.resize(size, 0);
        command
    }

    fn dylib(cpu: u32, kind: u32, commands: &[Vec<u8>]) -> Vec<u8> {
        let size: usize = commands.iter().map(Vec::len).sum();
        let mut bytes = Vec::new();
        for word in [MH_MAGIC_64, cpu, 0, kind, commands.len() as u32, size as u32, 0, 0] {
            bytes.extend(word.to_le_bytes());
        }
        commands.iter().for_each(|c| bytes.extend(c));
        bytes
    }

    #[test]
    fn macho_install_name_and_dependencies() {
        let bytes = dylib(
            CPU_TYPE_ARM64,
            MH_DYLIB,
            &[
                dylib_command(LC_ID_DYLIB, "@rpath/libmain.1.dylib"),
                dylib_command(LC_LOAD_DYLIB, "libdep.1.dylib"),
                dylib_command(LC_LOAD_WEAK_DYLIB, "/usr/lib/libSystem.B.dylib"),
            ],
        );
        assert_eq!(
            parse_macho_dylib(&bytes).unwrap(),
            (
                CPU_TYPE_ARM64,
                Some("@rpath/libmain.1.dylib".into()),
                vec!["libdep.1.dylib".into(), "/usr/lib/libSystem.B.dylib".into()]
            )
        );
    }

    #[test]
    fn macho_rejects_other_files() {
        let executable = dylib(CPU_TYPE_ARM64, 2, &[]);
        assert!(parse_macho_dylib(&executable).unwrap_err().contains("not a dynamic library"));
        assert!(parse_macho_dylib(b"\x7fELF\x02\x01\x01\0").unwrap_err().contains("not a Mach-O"));
        assert!(parse_macho_dylib(&0xcafe_babeu32.to_le_bytes()).unwrap_err().contains("universal"));
        let mut truncated = dylib(CPU_TYPE_ARM64, MH_BUNDLE, &[dylib_command(LC_LOAD_DYLIB, "x")]);
        truncated.truncate(40);
        assert!(parse_macho_dylib(&truncated).is_err());
    }
}
