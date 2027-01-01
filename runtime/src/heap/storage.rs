// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! An owned allocation or an exclusive range of a private file mapping.
//! A clone during evacuation always creates fresh, independent storage.
#[cfg(target_family = "wasm")]
use crate::host as std;
use std::ops::{Deref, DerefMut};
#[cfg(any(
    target_os = "linux",
    target_family = "wasm",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
use std::sync::Arc;

// The EGHEAP07 file layout uses this address for offset zero. A second
// image in the same process must be able to relocate independently.
pub(super) const PREFERRED: usize = if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
    0x3000_0000_0000
} else {
    0
};

pub(crate) const SYMBOL_BASE: usize = 0x2800_0000_0000;

pub(crate) struct Storage<T>(Backing<T>);

enum Backing<T> {
    Owned(Box<[T]>),
    /// Words in a space that owns them, such as eden. Dropping this
    /// frees nothing, and a clone is an owned copy.
    Borrowed {
        base: usize,
        count: usize,
    },
    #[cfg(any(
        target_os = "linux",
        target_family = "wasm",
        target_os = "android",
        all(target_os = "macos", target_arch = "aarch64"),
        all(windows, target_arch = "x86_64")
    ))]
    Mapped {
        owner: Arc<Mapping>,
        offset: usize,
        count: usize,
    },
}

impl<T> From<Box<[T]>> for Storage<T> {
    fn from(value: Box<[T]>) -> Self {
        Self(Backing::Owned(value))
    }
}
impl<T> Storage<T> {
    /// # Safety
    /// T must admit the all-zero bit pattern and require no drop.
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub(crate) unsafe fn symbol_table(n: usize) -> Option<Self> {
        let bytes = n.checked_mul(size_of::<T>())?;
        let mapping = Mapping::map_fd(-1, bytes, libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_PRIVATE | libc::MAP_ANON, SYMBOL_BASE).ok()?;
        unsafe { mapping.range(0, n).ok() }
    }

    /// # Safety
    /// `base` must address `count` initialized values that stay valid,
    /// and are accessed only through this storage, while it is alive.
    pub(super) unsafe fn borrowed(base: usize, count: usize) -> Self {
        Self(Backing::Borrowed { base, count })
    }
}

impl<T: Clone> Clone for Storage<T> {
    fn clone(&self) -> Self {
        Self::from(self.to_vec().into_boxed_slice())
    }
}
impl<T> Deref for Storage<T> {
    type Target = [T];
    fn deref(&self) -> &[T] {
        match &self.0 {
            Backing::Owned(b) => b,
            Backing::Borrowed { base, count } => unsafe {
                std::slice::from_raw_parts(std::ptr::with_exposed_provenance(*base), *count)
            },
            #[cfg(any(
                target_os = "linux",
                target_family = "wasm",
                target_os = "android",
                all(target_os = "macos", target_arch = "aarch64"),
                all(windows, target_arch = "x86_64")
            ))]
            Backing::Mapped {
                owner,
                offset,
                count,
            } => unsafe { std::slice::from_raw_parts((owner.base + offset) as *const T, *count) },
        }
    }
}
impl<T> DerefMut for Storage<T> {
    fn deref_mut(&mut self) -> &mut [T] {
        match &mut self.0 {
            Backing::Owned(b) => b,
            Backing::Borrowed { base, count } => unsafe {
                std::slice::from_raw_parts_mut(std::ptr::with_exposed_provenance_mut(*base), *count)
            },
            #[cfg(any(
                target_os = "linux",
                target_family = "wasm",
                target_os = "android",
                all(target_os = "macos", target_arch = "aarch64"),
                all(windows, target_arch = "x86_64")
            ))]
            Backing::Mapped {
                owner,
                offset,
                count,
            } => unsafe {
                std::slice::from_raw_parts_mut((owner.base + *offset) as *mut T, *count)
            },
        }
    }
}

#[cfg(any(
    target_os = "linux",
    target_family = "wasm",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
pub(crate) struct Mapping {
    base: usize,
    len: usize,
    region: bool,
}
#[cfg(any(
    target_os = "linux",
    target_family = "wasm",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
impl Mapping {
    // Safety: the file must remain unchanged until the last range is dropped.
    pub(super) unsafe fn open(file: &std::fs::File) -> Result<Arc<Self>, String> {
        Self::map(file, 3)
    }

    /// Nothing here can map a file, so copy it.
    #[cfg(target_family = "wasm")]
    fn map(file: &std::fs::File, _prot: i32) -> Result<Arc<Self>, String> {
        let len = file.metadata().map_err(|e| e.to_string())?.len() as usize;
        let mut blocks = vec![0u128; len.div_ceil(size_of::<u128>())].into_boxed_slice();
        // SAFETY: the blocks are initialized and hold LEN octets.
        let bytes = unsafe { std::slice::from_raw_parts_mut(blocks.as_mut_ptr().cast(), len) };
        file.read_exact_at(bytes, 0).map_err(|e| e.to_string())?;
        let len = size_of_val(&*blocks);
        let base = Box::into_raw(blocks).cast::<u128>().expose_provenance();
        Ok(Arc::new(Self { base, len, region: false }))
    }

    #[cfg(unix)]
    fn map(file: &std::fs::File, prot: i32) -> Result<Arc<Self>, String> {
        use std::os::fd::AsRawFd;
        let len = file.metadata().map_err(|e| e.to_string())?.len() as usize;
        let hint = if prot & libc::PROT_WRITE != 0 { PREFERRED } else { 0 };
        Self::map_fd(file.as_raw_fd(), len, prot, 2, hint)
    }

    #[cfg(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))]
    pub(super) fn region(len: usize) -> Option<Arc<Self>> {
        // MAP_PRIVATE | MAP_ANONYMOUS, read/write, never executable.
        Self::map_fd(-1, len, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANON, 0).ok()
    }

    #[cfg(unix)]
    fn map_fd(fd: i32, len: usize, prot: i32, flags: i32, hint: usize) -> Result<Arc<Self>, String> {
        unsafe extern "C" {
            fn mmap(p: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64)
            -> *mut u8;
        }
        if len == 0 || len > isize::MAX as usize {
            return Err("invalid core size".into());
        }
        // An ordinary hint never displaces another mapping.
        let p = unsafe { mmap(hint as *mut u8, len, prot, flags, fd, 0) };
        if p.addr() == usize::MAX || p.is_null() {
            return Err("core mmap failed".into());
        }
        Ok(Arc::new(Self {
            base: p.expose_provenance(),
            len,
            region: fd == -1,
        }))
    }
    #[cfg(windows)]
    fn map(file: &std::fs::File, prot: i32) -> Result<Arc<Self>, String> {
        use std::ffi::c_void;
        use std::os::windows::io::AsRawHandle;
        unsafe extern "system" {
            fn CreateFileMappingW(
                file: *mut c_void,
                security: *const (),
                protect: u32,
                hi: u32,
                lo: u32,
                name: *const u16,
            ) -> *mut c_void;
            fn MapViewOfFile(
                map: *mut c_void,
                access: u32,
                hi: u32,
                lo: u32,
                bytes: usize,
            ) -> *mut u8;
            fn CloseHandle(handle: *mut c_void) -> i32;
        }
        let len = file.metadata().map_err(|e| e.to_string())?.len() as usize;
        if len == 0 || len > isize::MAX as usize {
            return Err("invalid image size".into());
        }
        // Restoring a heap patches pointers in a private copy-on-write view.
        let (protect, access) = if prot == 3 { (8, 1) } else { (2, 4) };
        let handle = unsafe {
            CreateFileMappingW(
                file.as_raw_handle(),
                std::ptr::null(),
                protect,
                0,
                0,
                std::ptr::null(),
            )
        };
        if handle.is_null() {
            return Err(std::io::Error::last_os_error().to_string());
        }
        let base = unsafe { MapViewOfFile(handle, access, 0, 0, len) };
        let err = std::io::Error::last_os_error();
        unsafe { CloseHandle(handle) };
        if base.is_null() {
            return Err(err.to_string());
        }
        Ok(Arc::new(Self {
            base: base.expose_provenance(),
            len,
            region: false,
        }))
    }

    // Safety: these bytes must still be initialized and unclaimed. Read
    // the header before handing the object's range to its sole owner.
    pub(super) unsafe fn word(&self, offset: usize) -> Result<usize, String> {
        if offset > self.len || self.len - offset < size_of::<usize>() {
            return Err("core range outside file".into());
        }
        Ok(unsafe { ((self.base + offset) as *const usize).read_unaligned() })
    }

    fn check_range<T>(&self, offset: usize, count: usize) -> Result<(), String> {
        if size_of::<T>() == 0
            || !(self.base.wrapping_add(offset)).is_multiple_of(align_of::<T>())
            || offset > self.len
            || count > (self.len - offset) / size_of::<T>()
        {
            return Err("core range outside file".into());
        }
        Ok(())
    }

    // Safety: as for range, and the owner table must hold this mapping
    // for the entire lifetime of every borrowed descriptor.
    pub(super) unsafe fn object<T>(&self, offset: usize, count: usize) -> Result<Storage<T>, String> {
        self.check_range::<T>(offset, count)?;
        Ok(unsafe { Storage::borrowed(self.base + offset, count) })
    }

    // Safety: every bit pattern is valid for T, ranges are disjoint, and
    // no references into the requested range survive construction.
    pub(super) unsafe fn range<T>(
        self: &Arc<Self>,
        offset: usize,
        count: usize,
    ) -> Result<Storage<T>, String> {
        self.check_range::<T>(offset, count)?;
        Ok(Storage(Backing::Mapped {
            owner: self.clone(),
            offset,
            count,
        }))
    }
}

#[cfg(any(
    target_os = "linux",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
#[derive(Clone)]
pub struct Executable(Arc<Mapping>);

#[cfg(any(
    target_os = "linux",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
impl Executable {
    pub(crate) fn open() -> Option<Self> {
        let file = crate::executable_file().ok()?;
        Mapping::map(&file, 1).ok().map(Self)
    }
}

#[cfg(any(
    target_os = "linux",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
impl AsRef<[u8]> for Executable {
    fn as_ref(&self) -> &[u8] {
        // SAFETY: Linux excludes writers to the running executable. This
        // private read-only mapping stays live for the borrow of self.
        unsafe { std::slice::from_raw_parts(self.0.base as *const u8, self.0.len) }
    }
}
#[cfg(any(
    target_os = "linux",
    target_family = "wasm",
    target_os = "android",
    all(target_os = "macos", target_arch = "aarch64"),
    all(windows, target_arch = "x86_64")
))]
impl Drop for Mapping {
    fn drop(&mut self) {
        #[cfg(windows)]
        unsafe {
            unsafe extern "system" {
                fn UnmapViewOfFile(base: *const u8) -> i32;
            }
            UnmapViewOfFile(self.base as *const u8);
        }
        #[cfg(unix)]
        unsafe extern "C" {
            fn munmap(p: *mut u8, len: usize) -> i32;
        }
        #[cfg(unix)]
        unsafe {
            munmap(self.base as *mut u8, self.len);
        }
        // SAFETY: MAP leaked exactly this allocation.
        #[cfg(target_family = "wasm")]
        unsafe {
            let blocks = std::ptr::with_exposed_provenance_mut::<u128>(self.base);
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(blocks, self.len / size_of::<u128>())));
        }
    }
}

impl<T> Storage<T> {
    pub(super) fn region_base(&self) -> Option<usize> {
        match &self.0 {
            #[cfg(any(
                target_os = "linux",
                target_family = "wasm",
                target_os = "android",
                all(target_os = "macos", target_arch = "aarch64"),
                all(windows, target_arch = "x86_64")
            ))]
            Backing::Mapped { owner, .. } if owner.region => Some(owner.base),
            _ => None,
        }
    }
}
