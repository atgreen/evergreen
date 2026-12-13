//! Synchronous octet input for the bootstrap. Handles belong to one
//! window, contain no Lisp pointers and are never reused while it lives.
use std::{
    collections::HashMap,
    fs::File,
    io::{BufReader, ErrorKind, Read, Seek, SeekFrom},
};

#[derive(Default)]
pub(super) struct Inputs {
    serial: usize,
    open: HashMap<usize, BufReader<File>>,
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

    #[test]
    fn open_files_prevent_core_dump_and_old_handles_stay_closed() {
        let mut w = Window::reserve(1).unwrap();
        let first = w.inputs.open("/dev/null".into()).unwrap();
        let mut sink = File::options().write(true).open("/dev/null").unwrap();
        assert_eq!(
            w.dump_window(&mut sink, &[]).unwrap_err(),
            "cannot dump a window with open files"
        );
        assert_eq!(w.inputs.access(10, &[first]), Some(first));
        let second = w.inputs.open("/dev/null".into()).unwrap();
        assert_ne!(first, second);
        assert_eq!(w.inputs.access(8, &[first]), None);
        assert_eq!(w.inputs.access(10, &[second]), Some(second));
        assert!(w.inputs.empty());
    }
}
