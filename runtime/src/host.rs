// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! The parts of std that do nothing on wasm64-unknown-unknown: files, the
//! environment and the standard streams. JavaScript supplies them through
//! the imports below (runtime/wasm/host.mjs).
//!
//! A module that needs them says `use crate::host as std`, for WebAssembly
//! only, and otherwise reads as it does for every other target. The names
//! and signatures here are std's, as far as EGCL uses them.
pub use ::std::*;

#[link(wasm_import_module = "egcl")]
unsafe extern "C" {
    // Each returns a negative error code below on failure.
    fn path_open(path: *const u8, len: usize, flags: u32) -> i64;
    fn path_stat(path: *const u8, len: usize, follow: u32, out: *mut [i64; 3]) -> i64;
    /// Operation REMOVE_FILE and so on. TO is empty except for a rename.
    fn path_change(operation: u32, path: *const u8, len: usize, to: *const u8, to_len: usize) -> i64;
    /// Store up to CAPACITY octets of an answer and return its full length.
    fn path_query(query: u32, path: *const u8, len: usize, out: *mut u8, capacity: usize) -> i64;
    fn fd_stat(fd: i64, out: *mut [i64; 3]) -> i64;
    fn fd_read(fd: i64, out: *mut u8, len: usize, position: i64) -> i64;
    fn fd_write(fd: i64, data: *const u8, len: usize, position: i64) -> i64;
    fn fd_truncate(fd: i64, len: i64) -> i64;
    fn fd_close(fd: i64) -> i64;
    /// End the program. Does not return.
    safe fn exit(code: i32);
}
const REMOVE_FILE: u32 = 0;
const REMOVE_DIR: u32 = 1;
const CREATE_DIR: u32 = 2;
const RENAME: u32 = 3;
const CHANGE_DIR: u32 = 4;
const REAL_PATH: u32 = 0;
const ENTRIES: u32 = 1;
const CURRENT_DIR: u32 = 2;
const ARGUMENTS: u32 = 3;
const ENVIRONMENT: u32 = 4;
const EXECUTABLE: u32 = 5;
const TEMPORARY: u32 = 6;

/// Check an answer from the host.
fn answer(n: i64) -> io::Result<usize> {
    use io::ErrorKind::*;
    usize::try_from(n).map_err(|_| {
        match n {
            -1 => NotFound,
            -2 => AlreadyExists,
            -3 => NotADirectory,
            -4 => IsADirectory,
            -5 => PermissionDenied,
            -6 => DirectoryNotEmpty,
            -7 => InvalidInput,
            -8 => Unsupported,
            _ => Other,
        }
        .into()
    })
}

fn name(path: &path::Path) -> io::Result<&str> {
    path.to_str().ok_or_else(|| io::ErrorKind::InvalidInput.into())
}

fn query(kind: u32, path: &str) -> io::Result<String> {
    let mut out = vec![0; 256];
    loop {
        // SAFETY: the host reads the path and writes within OUT.
        let n = answer(unsafe { path_query(kind, path.as_ptr(), path.len(), out.as_mut_ptr(), out.len()) })?;
        let complete = n <= out.len();
        out.resize(n, 0);
        if complete {
            return String::from_utf8(out).map_err(|_| io::ErrorKind::InvalidData.into());
        }
    }
}

/// NUL-terminated items.
fn items(text: &str) -> impl Iterator<Item = &str> {
    text.split_terminator('\0')
}

pub mod io {
    pub use ::std::io::*;
    use ::std::sync::{Mutex, MutexGuard};

    /// Standard stream 0, 1 or 2.
    pub struct Stream(i64);
    impl Stream {
        pub fn lock(self) -> Self {
            self
        }
        pub fn is_terminal(&self) -> bool {
            is_terminal(self.0)
        }
    }
    pub(crate) fn is_terminal(fd: i64) -> bool {
        let mut out = [0; 3];
        // SAFETY: the host writes three words.
        unsafe { super::fd_stat(fd, &mut out) == 0 && out[0] == super::fs::TERMINAL }
    }
    impl Read for Stream {
        fn read(&mut self, out: &mut [u8]) -> Result<usize> {
            // SAFETY: the host writes within OUT. A stream has no position.
            super::answer(unsafe { super::fd_read(self.0, out.as_mut_ptr(), out.len(), -1) })
        }
    }
    impl Write for Stream {
        fn write(&mut self, data: &[u8]) -> Result<usize> {
            // SAFETY: the host only reads DATA.
            super::answer(unsafe { super::fd_write(self.0, data.as_ptr(), data.len(), -1) })
        }
        fn flush(&mut self) -> Result<()> {
            Ok(())
        }
    }
    pub fn stdout() -> Stream {
        Stream(1)
    }
    pub fn stderr() -> Stream {
        Stream(2)
    }

    static INPUT: Mutex<Option<BufReader<Stream>>> = Mutex::new(None);
    pub struct Stdin;
    pub struct StdinLock(MutexGuard<'static, Option<BufReader<Stream>>>);
    pub fn stdin() -> Stdin {
        Stdin
    }
    impl Stdin {
        pub fn lock(&self) -> StdinLock {
            let mut input = INPUT.lock().unwrap_or_else(|e| e.into_inner());
            input.get_or_insert_with(|| BufReader::new(Stream(0)));
            StdinLock(input)
        }
        pub fn read_line(&self, line: &mut String) -> Result<usize> {
            self.lock().read_line(line)
        }
        pub fn is_terminal(&self) -> bool {
            Stream(0).is_terminal()
        }
    }
    impl StdinLock {
        fn reader(&mut self) -> &mut BufReader<Stream> {
            self.0.as_mut().expect("LOCK made the reader")
        }
    }
    impl Read for StdinLock {
        fn read(&mut self, out: &mut [u8]) -> Result<usize> {
            self.reader().read(out)
        }
    }
    impl BufRead for StdinLock {
        fn fill_buf(&mut self) -> Result<&[u8]> {
            self.reader().fill_buf()
        }
        fn consume(&mut self, n: usize) {
            self.reader().consume(n);
        }
    }
}

pub mod fs {
    use super::{answer, name, query};
    use ::std::{
        ffi::OsString,
        io::{Error, ErrorKind, Read, Result, Seek, SeekFrom, Write},
        path::{Path, PathBuf},
    };

    // The first word of a status; the others are octets and milliseconds.
    const FILE: i64 = 0;
    const DIRECTORY: i64 = 1;
    const LINK: i64 = 2;
    pub(super) const TERMINAL: i64 = 3;

    #[derive(Clone, Copy, Debug)]
    pub struct Metadata([i64; 3]);
    impl Metadata {
        pub fn is_dir(&self) -> bool {
            self.0[0] == DIRECTORY
        }
        pub fn is_file(&self) -> bool {
            self.0[0] == FILE
        }
        pub fn is_symlink(&self) -> bool {
            self.0[0] == LINK
        }
        #[allow(clippy::len_without_is_empty)]
        pub fn len(&self) -> u64 {
            self.0[1] as u64
        }
        /// Whole seconds since 1970, rounded down.
        pub fn mtime(&self) -> i64 {
            self.0[2].div_euclid(1000)
        }
    }

    #[derive(Clone, Copy, Default)]
    pub struct OpenOptions(u32);
    const APPEND: u32 = 4;
    impl OpenOptions {
        pub fn new() -> Self {
            Self(0)
        }
        fn flag(&mut self, bit: u32, on: bool) -> &mut Self {
            self.0 = if on { self.0 | bit } else { self.0 & !bit };
            self
        }
        pub fn read(&mut self, on: bool) -> &mut Self {
            self.flag(1, on)
        }
        pub fn write(&mut self, on: bool) -> &mut Self {
            self.flag(2, on)
        }
        pub fn append(&mut self, on: bool) -> &mut Self {
            self.flag(APPEND, on)
        }
        pub fn create(&mut self, on: bool) -> &mut Self {
            self.flag(8, on)
        }
        pub fn create_new(&mut self, on: bool) -> &mut Self {
            self.flag(16, on)
        }
        pub fn truncate(&mut self, on: bool) -> &mut Self {
            self.flag(32, on)
        }
        pub fn open(&self, path: impl AsRef<Path>) -> Result<File> {
            let path = name(path.as_ref())?;
            // SAFETY: the host only reads the path.
            let fd = answer(unsafe { super::path_open(path.as_ptr(), path.len(), self.0) })? as i64;
            Ok(File { fd, position: 0, append: self.0 & APPEND != 0 })
        }
    }

    /// The position lives here, so the host needs no seek.
    #[derive(Debug)]
    pub struct File {
        fd: i64,
        position: u64,
        append: bool,
    }
    impl File {
        pub fn options() -> OpenOptions {
            OpenOptions::new()
        }
        pub fn open(path: impl AsRef<Path>) -> Result<Self> {
            Self::options().read(true).open(path)
        }
        pub fn create(path: impl AsRef<Path>) -> Result<Self> {
            Self::options().write(true).create(true).truncate(true).open(path)
        }
        pub fn create_new(path: impl AsRef<Path>) -> Result<Self> {
            Self::options().read(true).write(true).create_new(true).open(path)
        }
        pub fn metadata(&self) -> Result<Metadata> {
            let mut out = [0; 3];
            // SAFETY: the host writes three words.
            answer(unsafe { super::fd_stat(self.fd, &mut out) })?;
            Ok(Metadata(out))
        }
        pub fn set_len(&self, len: u64) -> Result<()> {
            answer(unsafe { super::fd_truncate(self.fd, len as i64) }).map(drop)
        }
        /// Fill OUT from POSITION, which leaves the file's own position.
        pub fn read_exact_at(&self, mut out: &mut [u8], mut position: u64) -> Result<()> {
            while !out.is_empty() {
                // SAFETY: the host writes within OUT.
                let n = answer(unsafe { super::fd_read(self.fd, out.as_mut_ptr(), out.len(), position as i64) })?;
                if n == 0 {
                    return Err(ErrorKind::UnexpectedEof.into());
                }
                out = &mut out[n..];
                position += n as u64;
            }
            Ok(())
        }
        pub fn sync_all(&self) -> Result<()> {
            Ok(())
        }
    }
    impl Drop for File {
        fn drop(&mut self) {
            unsafe { super::fd_close(self.fd) };
        }
    }
    impl Read for File {
        fn read(&mut self, out: &mut [u8]) -> Result<usize> {
            // SAFETY: the host writes within OUT.
            let n = answer(unsafe { super::fd_read(self.fd, out.as_mut_ptr(), out.len(), self.position as i64) })?;
            self.position += n as u64;
            Ok(n)
        }
    }
    impl Write for File {
        fn write(&mut self, data: &[u8]) -> Result<usize> {
            if self.append {
                self.position = self.metadata()?.len();
            }
            // SAFETY: the host only reads DATA.
            let n = answer(unsafe { super::fd_write(self.fd, data.as_ptr(), data.len(), self.position as i64) })?;
            self.position += n as u64;
            Ok(n)
        }
        fn flush(&mut self) -> Result<()> {
            Ok(())
        }
    }
    impl Seek for File {
        fn seek(&mut self, to: SeekFrom) -> Result<u64> {
            let position = match to {
                SeekFrom::Start(n) => Some(n),
                SeekFrom::Current(n) => self.position.checked_add_signed(n),
                SeekFrom::End(n) => self.metadata()?.len().checked_add_signed(n),
            };
            self.position = position.ok_or(Error::from(ErrorKind::InvalidInput))?;
            Ok(self.position)
        }
    }

    fn status(path: &Path, follow: u32) -> Result<Metadata> {
        let path = name(path)?;
        let mut out = [0; 3];
        // SAFETY: the host reads the path and writes three words.
        answer(unsafe { super::path_stat(path.as_ptr(), path.len(), follow, &mut out) })?;
        Ok(Metadata(out))
    }
    pub fn metadata(path: impl AsRef<Path>) -> Result<Metadata> {
        status(path.as_ref(), 1)
    }
    pub fn symlink_metadata(path: impl AsRef<Path>) -> Result<Metadata> {
        status(path.as_ref(), 0)
    }
    pub(super) fn change(operation: u32, path: &Path, to: &Path) -> Result<()> {
        let (path, to) = (name(path)?, name(to)?);
        // SAFETY: the host only reads both paths.
        answer(unsafe { super::path_change(operation, path.as_ptr(), path.len(), to.as_ptr(), to.len()) }).map(drop)
    }
    pub fn remove_file(path: impl AsRef<Path>) -> Result<()> {
        change(super::REMOVE_FILE, path.as_ref(), "".as_ref())
    }
    pub fn remove_dir(path: impl AsRef<Path>) -> Result<()> {
        change(super::REMOVE_DIR, path.as_ref(), "".as_ref())
    }
    pub fn create_dir(path: impl AsRef<Path>) -> Result<()> {
        change(super::CREATE_DIR, path.as_ref(), "".as_ref())
    }
    pub fn rename(from: impl AsRef<Path>, to: impl AsRef<Path>) -> Result<()> {
        change(super::RENAME, from.as_ref(), to.as_ref())
    }
    pub fn hard_link(_: impl AsRef<Path>, _: impl AsRef<Path>) -> Result<()> {
        Err(ErrorKind::Unsupported.into())
    }
    pub fn canonicalize(path: impl AsRef<Path>) -> Result<PathBuf> {
        query(super::REAL_PATH, name(path.as_ref())?).map(PathBuf::from)
    }
    pub fn read(path: impl AsRef<Path>) -> Result<Vec<u8>> {
        let mut out = Vec::new();
        let mut file = File::open(path)?;
        out.reserve_exact(file.metadata()?.len() as usize + 1);
        file.read_to_end(&mut out)?;
        Ok(out)
    }
    pub fn read_to_string(path: impl AsRef<Path>) -> Result<String> {
        String::from_utf8(read(path)?).map_err(|_| ErrorKind::InvalidData.into())
    }
    pub fn write(path: impl AsRef<Path>, data: impl AsRef<[u8]>) -> Result<()> {
        File::create(path)?.write_all(data.as_ref())
    }

    pub struct DirEntry(PathBuf);
    impl DirEntry {
        pub fn path(&self) -> PathBuf {
            self.0.clone()
        }
        pub fn file_name(&self) -> OsString {
            self.0.file_name().unwrap_or_default().to_owned()
        }
    }
    pub fn read_dir(path: impl AsRef<Path>) -> Result<impl Iterator<Item = Result<DirEntry>>> {
        let path = path.as_ref();
        let names = query(super::ENTRIES, name(path)?)?;
        let entries: Vec<_> = super::items(&names).map(|n| Ok(DirEntry(path.join(n)))).collect();
        Ok(entries.into_iter())
    }
}

pub mod env {
    pub use ::std::env::{VarError, consts};
    use ::std::{
        collections::BTreeMap,
        ffi::{OsStr, OsString},
        io::Result,
        path::{Path, PathBuf},
        sync::{LazyLock, Mutex},
    };

    pub fn args_os() -> impl Iterator<Item = OsString> {
        let text = super::query(super::ARGUMENTS, "").unwrap_or_default();
        super::items(&text).map(OsString::from).collect::<Vec<_>>().into_iter()
    }

    /// The host's variables, copied at the first use. Changes stay here.
    static VARIABLES: LazyLock<Mutex<BTreeMap<String, String>>> = LazyLock::new(|| {
        let text = super::query(super::ENVIRONMENT, "").unwrap_or_default();
        Mutex::new(super::items(&text).filter_map(|s| s.split_once('=')).map(|(k, v)| (k.into(), v.into())).collect())
    });
    pub fn vars_os() -> impl Iterator<Item = (OsString, OsString)> {
        VARIABLES.lock().unwrap().clone().into_iter().map(|(k, v)| (k.into(), v.into()))
    }
    pub fn var(key: impl AsRef<OsStr>) -> ::std::result::Result<String, VarError> {
        let key = key.as_ref().to_str().ok_or(VarError::NotPresent)?;
        VARIABLES.lock().unwrap().get(key).cloned().ok_or(VarError::NotPresent)
    }
    pub fn var_os(key: impl AsRef<OsStr>) -> Option<OsString> {
        var(key).ok().map(OsString::from)
    }
    /// # Safety
    /// None is needed here. std's version is unsafe.
    pub unsafe fn set_var(key: impl AsRef<OsStr>, value: impl AsRef<OsStr>) {
        let text = |s: &OsStr| s.to_string_lossy().into_owned();
        VARIABLES.lock().unwrap().insert(text(key.as_ref()), text(value.as_ref()));
    }
    /// # Safety
    /// None is needed here. std's version is unsafe.
    pub unsafe fn remove_var(key: impl AsRef<OsStr>) {
        VARIABLES.lock().unwrap().remove(&*key.as_ref().to_string_lossy());
    }
    pub fn current_dir() -> Result<PathBuf> {
        super::query(super::CURRENT_DIR, "").map(PathBuf::from)
    }
    pub fn set_current_dir(path: impl AsRef<Path>) -> Result<()> {
        super::fs::change(super::CHANGE_DIR, path.as_ref(), "".as_ref())
    }
    pub fn temp_dir() -> PathBuf {
        super::query(super::TEMPORARY, "").unwrap_or_else(|_| "/tmp".into()).into()
    }
    /// The runtime's module, with any saved image appended.
    pub fn current_exe() -> Result<PathBuf> {
        super::query(super::EXECUTABLE, "").map(PathBuf::from)
    }
}

pub mod path {
    pub use ::std::path::*;
    pub fn absolute(path: impl AsRef<Path>) -> ::std::io::Result<PathBuf> {
        Ok(super::env::current_dir()?.join(path))
    }
}

pub mod time {
    pub use crate::time::{Instant, SystemTime, UNIX_EPOCH};
    pub use ::std::time::*;
}

pub mod process {
    pub use ::std::process::*;
    pub fn id() -> u32 {
        0
    }
    pub fn exit(code: i32) -> ! {
        super::exit(code);
        ::std::process::abort()
    }
}

// std's own macros write to its streams, which discard everything.
#[macro_export]
macro_rules! host_print {
    ($stream:ident, $($arg:tt)*) => {{
        use ::std::io::Write;
        let text = ::std::format!($($arg)*);
        let _ = $crate::host::io::$stream().write_all(text.as_bytes());
    }};
}
#[macro_export]
macro_rules! host_println {
    () => { $crate::host_print!(stdout, "\n") };
    ($($arg:tt)*) => { $crate::host_print!(stdout, "{}\n", ::std::format!($($arg)*)) };
}
#[macro_export]
macro_rules! host_eprintln {
    () => { $crate::host_print!(stderr, "\n") };
    ($($arg:tt)*) => { $crate::host_print!(stderr, "{}\n", ::std::format!($($arg)*)) };
}
#[macro_export]
macro_rules! host_print_out {
    ($($arg:tt)*) => { $crate::host_print!(stdout, $($arg)*) };
}
#[macro_export]
macro_rules! host_eprint {
    ($($arg:tt)*) => { $crate::host_print!(stderr, $($arg)*) };
}
pub use crate::{host_eprint as eprint, host_eprintln as eprintln, host_print_out as print, host_println as println};
