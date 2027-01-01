// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Synchronous file access for the bootstrap. Handles belong to one
//! window, contain no Lisp pointers and are never reused while it lives.
#[cfg(target_family = "wasm")]
use crate::host as std;
use std::{
    collections::HashMap,
    fs::File,
    io::{BufRead, BufReader, ErrorKind, Read, Seek, SeekFrom, Write},
};

enum Source {
    Disk(File),
    Embedded(std::io::Cursor<Vec<u8>>),
}
impl Read for Source {
    fn read(&mut self, dst: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Self::Disk(f) => f.read(dst),
            Self::Embedded(c) => c.read(dst),
        }
    }
}
impl Seek for Source {
    fn seek(&mut self, to: SeekFrom) -> std::io::Result<u64> {
        match self {
            Self::Disk(f) => f.seek(to),
            Self::Embedded(c) => c.seek(to),
        }
    }
}

#[derive(Default)]
pub(super) struct Inputs {
    serial: usize,
    open: HashMap<usize, BufReader<Source>>,
}

impl Inputs {
    pub(super) fn empty(&self) -> bool {
        self.open.is_empty()
    }

    // NIL denotes an I/O error. Tagged -1 distinguishes absence and EOF.
    pub(super) fn open(&mut self, path: String) -> Option<usize> {
        let file = match File::open(path) {
            Ok(f) => f,
            Err(e) if e.kind() == ErrorKind::NotFound => return Some((-1isize as usize) << 1),
            Err(_) => return None,
        };
        if file.metadata().ok()?.is_dir() {
            return None;
        }
        self.register(Source::Disk(file))
    }

    pub(super) fn output(
        &mut self,
        path: String,
        policy: usize,
        direction: usize,
    ) -> Option<usize> {
        let mut options = File::options();
        if !matches!(direction, 0 | 2) {
            return None;
        }
        // Tagged policies 4 and 5 require an existing file. Do not
        // recreate it if it disappears after Lisp's probe.
        options.write(true).read(direction == 2).create(policy < 8);
        match policy {
            0 => options.create_new(true),
            2 | 8 => options.append(true),
            4 => options.truncate(true),
            6 | 10 => &mut options,
            _ => return None,
        };
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        match options.open(path) {
            Ok(file) => self.register(Source::Disk(file)),
            Err(e) if policy == 0 && e.kind() == ErrorKind::AlreadyExists => {
                Some((-1isize as usize) << 1)
            }
            Err(e) if matches!(policy, 8 | 10) && e.kind() == ErrorKind::NotFound => {
                Some((-1isize as usize) << 1)
            }
            Err(_) => None,
        }
    }

    pub(super) fn write(&mut self, id: usize, bytes: &[u8]) -> Option<usize> {
        let stream = self.open.get_mut(&id)?;
        // Discard read-ahead and restore the shared cursor on an IO stream.
        if !stream.buffer().is_empty() {
            let position = stream.stream_position().ok()?;
            stream.seek(SeekFrom::Start(position)).ok()?;
        }
        let Source::Disk(file) = stream.get_mut() else {
            return None;
        };
        file.write_all(bytes).ok()?;
        Some(id)
    }

    pub(super) fn read_into(&mut self, id: usize, bytes: &mut [u8]) -> Option<usize> {
        Self::fill(self.open.get_mut(&id)?, bytes)
    }

    fn fill(input: &mut BufReader<Source>, bytes: &mut [u8]) -> Option<usize> {
        let mut n = 0;
        while n < bytes.len() {
            match input.read(&mut bytes[n..]) {
                Ok(0) => break,
                Ok(k) => n += k,
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(_) => return None,
            }
        }
        Some(n)
    }

    pub(super) fn character(&mut self, id: usize, peek: bool) -> Option<usize> {
        let stream = self.open.get_mut(&id)?;
        let mut bytes = [0; 4];
        if Self::fill(stream, &mut bytes[..1])? == 0 {
            return Some((-1isize as usize) << 1);
        }
        let width = match bytes[0] {
            0..=127 => 1,
            0xc2..=0xdf => 2,
            0xe0..=0xef => 3,
            0xf0..=0xf4 => 4,
            _ => 1,
        };
        let consumed = 1 + Self::fill(stream, &mut bytes[1..width])?;
        let Ok(text) = std::str::from_utf8(&bytes[..consumed]) else {
            // -1 is EOF. On malformed UTF-8 report -1 minus the byte count
            // so %FILE-CHAR can locate the bad sequence without seeking on
            // each successful read. I/O errors still return NIL.
            return Some(((-1 - consumed as isize) as usize) << 1);
        };
        if peek {
            stream.seek_relative(-(width as i64)).ok()?;
        }
        Some((text.chars().next()? as usize) << 1)
    }

    /// Decode directly from one buffer. Err(true) leaves the bytes for the
    /// caller when a line or character is incomplete or invalid. Ok(None)
    /// means EOF and Err(false) means an I/O error.
    pub(super) fn chunk<T>(
        &mut self,
        id: usize,
        line: bool,
        copy: impl FnOnce(&str) -> T,
    ) -> Result<Option<T>, bool> {
        let stream = self.open.get_mut(&id).ok_or(false)?;
        let bytes = loop {
            match stream.fill_buf() {
                Ok(bytes) => break bytes,
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(_) => return Err(false),
            }
        };
        if bytes.is_empty() {
            return Ok(None);
        }
        let (text, consumed) = if line {
            let end = bytes.iter().position(|&b| b == b'\n').ok_or(true)?;
            (std::str::from_utf8(&bytes[..end]).map_err(|_| true)?, end + 1)
        } else {
            let text = match std::str::from_utf8(bytes) {
                Ok(text) => text,
                Err(e) if e.valid_up_to() == 0 => return Err(true),
                Err(e) => std::str::from_utf8(&bytes[..e.valid_up_to()]).map_err(|_| false)?,
            };
            (text, text.len())
        };
        let result = copy(text);
        stream.consume(consumed);
        Ok(Some(result))
    }

    pub(super) fn embedded(&mut self, data: &[u8]) -> Option<usize> {
        // A cursor owns its bytes even if a collection moves the backing vector.
        self.register(Source::Embedded(std::io::Cursor::new(data.to_vec())))
    }

    fn register(&mut self, file: Source) -> Option<usize> {
        self.serial = self
            .serial
            .checked_add(2)
            .filter(|n| *n <= isize::MAX as usize)?;
        self.open.insert(self.serial, BufReader::new(file));
        Some(self.serial)
    }

    pub(super) fn access(&mut self, mode: u32, args: &[usize]) -> Option<usize> {
        let id = *args.first()?;
        let input = self.open.get_mut(&id)?;
        let position = match (mode, args) {
            (8, [_]) => {
                let mut byte = [0u8];
                return match input.read_exact(&mut byte) {
                    Ok(()) => Some(usize::from(byte[0]) << 1),
                    Err(e) if e.kind() == ErrorKind::UnexpectedEof => Some((-1isize as usize) << 1),
                    Err(_) => None,
                };
            }
            (9, [_]) => input.stream_position().ok()?,
            (9, [_, offset]) if *offset == (-1isize as usize) << 1 => {
                input.seek(SeekFrom::End(0)).ok()?
            }
            (9, [_, offset]) if *offset <= isize::MAX as usize && offset & 1 == 0 => {
                input.seek(SeekFrom::Start((offset >> 1) as u64)).ok()?
            }
            (10, [_]) => {
                self.open.remove(&id);
                return Some(id);
            }
            _ => return None,
        };
        (position < 1 << 62).then_some((position as usize) << 1)
    }
}

#[cfg(test)]
mod tests {
    use super::super::Window;
    use std::fs::File;
    #[cfg(target_family = "wasm")]
    use crate::host as std;

    #[test]
    fn malformed_characters_report_the_number_of_bytes_consumed() {
        let mut inputs = super::Inputs::default();
        for bytes in [&b"\xff"[..], b"\xc2x", b"\xe9\n", b"\xf0\x80\x80\x80"] {
            let id = inputs.embedded(bytes).unwrap();
            let code = inputs.character(id, true).unwrap() as isize >> 1;
            assert_eq!(code, -1 - bytes.len() as isize);
            assert_eq!(inputs.character(id, false), Some((-1isize as usize) << 1));
        }
    }

    #[test]
    fn buffered_lines_consume_only_complete_utf8_through_newline() {
        let mut inputs = super::Inputs::default();
        let id = inputs.embedded(b"\n\xc3\xa9\r\nlast").unwrap();
        assert_eq!(inputs.chunk(id, true, str::len), Ok(Some(0)));
        assert_eq!(inputs.chunk(id, true, str::to_owned), Ok(Some("é\r".into())));
        assert_eq!(inputs.chunk(id, true, str::len), Err(true));
        assert_eq!(inputs.chunk(id, false, str::to_owned), Ok(Some("last".into())));
        assert_eq!(inputs.chunk(id, true, str::len), Ok(None));
        let id = inputs.embedded(b"ok\nnext\xff\n").unwrap();
        assert_eq!(inputs.chunk(id, true, str::to_owned), Ok(Some("ok".into())));
        assert_eq!(inputs.chunk(id, true, str::len), Err(true));
        assert_eq!(inputs.chunk(id, false, str::to_owned), Ok(Some("next".into())));
        assert_eq!(inputs.chunk(id, false, str::len), Err(true));
    }

    #[test]
    fn append_and_overwrite_can_require_an_existing_file() {
        let mut inputs = super::Inputs::default();
        let path = std::env::temp_dir().join(format!("egcl-open-{}", std::process::id()));
        assert!(!path.exists());
        for policy in [8, 10] {
            assert_eq!(
                inputs.output(path.to_str().unwrap().into(), policy, 0),
                Some((-1isize as usize) << 1)
            );
            assert!(!path.exists());
        }
        assert!(inputs.empty());
    }

    #[test]
    fn open_files_prevent_core_dump_and_old_handles_stay_closed() {
        let mut w = Window::reserve(1).unwrap();
        // The input must support file metadata, which Windows device
        // handles need not provide. Use a regular file on both platforms.
        let path = std::env::temp_dir().join(format!("egcl-dump-{}", std::process::id()));
        let mut sink = File::create_new(&path).unwrap();
        let first = w.inputs.open(path.to_str().unwrap().into()).unwrap();
        assert_eq!(
            w.dump_window(&mut sink, &[]).unwrap_err(),
            "cannot dump a window with open files"
        );
        assert_eq!(w.inputs.access(10, &[first]), Some(first));
        let second = w.inputs.open(path.to_str().unwrap().into()).unwrap();
        assert_ne!(first, second);
        assert_eq!(w.inputs.access(8, &[first]), None);
        assert_eq!(w.inputs.access(10, &[second]), Some(second));
        assert!(w.inputs.empty());
        drop(sink);
        std::fs::remove_file(path).unwrap();
    }
}
