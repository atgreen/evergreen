// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! An owned allocation or an exclusive range of a private file mapping.
//! A clone during evacuation always creates fresh, independent storage.
use std::ops::{Deref, DerefMut};
#[cfg(any(target_os = "linux", target_os = "android"))]
use std::sync::Arc;

pub(crate) struct Storage<T>(Backing<T>);

enum Backing<T> {
    Owned(Box<[T]>),
    #[cfg(any(target_os = "linux", target_os = "android"))]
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
            #[cfg(any(target_os = "linux", target_os = "android"))]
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
            #[cfg(any(target_os = "linux", target_os = "android"))]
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

#[cfg(any(target_os = "linux", target_os = "android"))]
pub(crate) struct Mapping {
    base: usize,
    len: usize,
}
#[cfg(any(target_os = "linux", target_os = "android"))]
impl Mapping {
    // Safety: the file must remain unchanged until the last range is dropped.
    pub(super) unsafe fn open(file: &std::fs::File) -> Result<Arc<Self>, String> {
        Self::map(file, 3)
    }

    fn map(file: &std::fs::File, prot: i32) -> Result<Arc<Self>, String> {
        use std::os::fd::AsRawFd;
        unsafe extern "C" {
            fn mmap(p: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64)
            -> *mut u8;
        }
        let len = file.metadata().map_err(|e| e.to_string())?.len() as usize;
        if len == 0 || len > isize::MAX as usize {
            return Err("invalid core size".into());
        }
        let p = unsafe { mmap(std::ptr::null_mut(), len, prot, 2, file.as_raw_fd(), 0) };
        if p.addr() == usize::MAX || p.is_null() {
            return Err("core mmap failed".into());
        }
        Ok(Arc::new(Self {
            base: p.expose_provenance(),
            len,
        }))
    }
    // Safety: every bit pattern is valid for T, ranges are disjoint, and
    // no references into the requested range survive construction.
    pub(super) unsafe fn range<T>(
        self: &Arc<Self>,
        offset: usize,
        count: usize,
    ) -> Result<Storage<T>, String> {
        if size_of::<T>() == 0
            || !(self.base.wrapping_add(offset)).is_multiple_of(align_of::<T>())
            || offset > self.len
            || count > (self.len - offset) / size_of::<T>()
        {
            return Err("core range outside file".into());
        }
        Ok(Storage(Backing::Mapped {
            owner: self.clone(),
            offset,
            count,
        }))
    }
}

#[cfg(any(target_os = "linux", target_os = "android"))]
pub(crate) struct Executable(Arc<Mapping>);

#[cfg(any(target_os = "linux", target_os = "android"))]
impl Executable {
    pub(crate) fn open() -> Option<Self> {
        let file = std::fs::File::open("/proc/self/exe").ok()?;
        Mapping::map(&file, 1).ok().map(Self)
    }
}

#[cfg(any(target_os = "linux", target_os = "android"))]
impl AsRef<[u8]> for Executable {
    fn as_ref(&self) -> &[u8] {
        // SAFETY: Linux excludes writers to the running executable. This
        // private read-only mapping stays live for the borrow of self.
        unsafe { std::slice::from_raw_parts(self.0.base as *const u8, self.0.len) }
    }
}
#[cfg(any(target_os = "linux", target_os = "android"))]
impl Drop for Mapping {
    fn drop(&mut self) {
        unsafe extern "C" {
            fn munmap(p: *mut u8, len: usize) -> i32;
        }
        unsafe {
            munmap(self.base as *mut u8, self.len);
        }
    }
}
