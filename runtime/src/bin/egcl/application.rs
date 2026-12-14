// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A trusted native file unit followed by its relocatable heap.
use super::*;
use std::{
    fs::{self, File, OpenOptions},
    hash::{DefaultHasher, Hasher},
    io::{self, Seek, SeekFrom},
    os::unix::fs::OpenOptionsExt,
    path::Path,
};

const MAGIC: &[u8; 8] = b"EGUNIT02";

// Diagnostic only. Compile from the restored unit while the window owner
// is outside application code. Names select slots, never dependencies.
pub(super) fn force_t2(w: &mut Window, names: &[String], request: &str) -> Result<(), String> {
    let resolve = |name: &str| {
        let mut matches = names.iter().enumerate().filter(|(_, n)| *n == name);
        let (id, _) = matches
            .next()
            .ok_or_else(|| format!("unknown linked definition {name:?}"))?;
        if matches.next().is_some() {
            return Err(format!("ambiguous linked definition {name:?}"));
        }
        Ok(id)
    };
    let compiler = resolve("EGCL.XC::COMPILE-LINKED-T2")?;
    for name in request.split(',') {
        let slot = resolve(name)?;
        let (definition, revision) = compile_linked(w, compiler, slot, name)?;
        eprintln!("T2\t{definition}\t{revision}\tforced-stack\t{name:?}");
    }
    // Compiler activity belongs to a separate epoch from the application.
    w.drain_profiles();
    Ok(())
}

fn compile_linked(
    w: &mut Window,
    compiler: usize,
    slot: usize,
    name: &str,
) -> Result<(u32, u32), String> {
    let job = w
        .begin_compilation(slot as u32, slot, &[])
        .map_err(load_error)?;
    let meta = w.metadata(slot).ok_or("missing T1 metadata")?;
    let (definition, revision) = (meta.definition, meta.revision);
    let args = [(definition as usize) << 1, (revision as usize) << 1];
    // SAFETY: trusted image, fixnum arguments, no external heap roots.
    // Copy the returned object before entering managed code again.
    let result = unsafe { w.invoke_allocating(compiler, &args) }
        .map_err(|code| format!("T2 compilation failed for {name:?} (transfer {code})"))?;
    let [object] = result.as_slice() else {
        return Err("invalid T2 compiler result".into());
    };
    if *object == w.conses.nil() {
        return Err(format!("no retained Core for {name:?}"));
    }
    let bytes = (0..)
        .map_while(|i| w.conses.element(*object, i))
        .map(|v| {
            if v & 1 == 0 && v <= 510 {
                Ok((v >> 1) as u8)
            } else {
                Err("invalid T2 octet")
            }
        })
        .collect::<Result<Vec<_>, _>>()?;
    let body = verify(&bytes).map_err(load_error)?;
    let id = w.install_compilation(&job, body).map_err(load_error)?;
    w.promote(job, id).map_err(load_error)?;
    Ok((definition, revision))
}

/// Only one owner invokes managed code. Publish at most one new body
/// per input boundary, after the REPL has released all stack roots.
pub(super) struct ResidentTiering {
    compiler: usize,
    attempted: std::collections::BTreeSet<u32>,
}

impl ResidentTiering {
    pub(super) fn new(w: &Window, names: &[String]) -> Result<Self, String> {
        if !w.has_profiles() {
            return Err("EGCL_AUTO_T2 requires a --profile bundle".into());
        }
        let compiler = names
            .iter()
            .position(|n| n == "EGCL.XC::COMPILE-LINKED-T2")
            .ok_or("missing resident T2 compiler")?;
        Ok(Self {
            compiler,
            attempted: Default::default(),
        })
    }

    pub(super) fn promote(&mut self, w: &mut Window, names: &[String]) {
        let mut sites = w.hot_sites();
        sites.sort_by_key(|(_, heat)| std::cmp::Reverse(*heat));
        for (site, heat) in sites {
            let Some(slot) = (site.definition as usize).checked_sub(1) else {
                continue;
            };
            let Some(name) = names.get(slot) else {
                continue;
            };
            // Restrict this pilot to package-qualified application code.
            // The resident compiler and runtime also run during compilation.
            if !name.contains("::")
                || name.starts_with("EGCL-")
                || name.starts_with("EGCL.")
                || !self.attempted.insert(site.definition)
            {
                continue;
            }
            let trigger = if site.kind == egcl_runtime::abi::PROFILE_ENTRY {
                "entry"
            } else {
                "backedge"
            };
            match compile_linked(w, self.compiler, slot, name) {
                Ok((definition, revision)) => {
                    eprintln!("T2\t{definition}\t{revision}\tauto-{trigger}\t{heat}\t{name:?}")
                }
                Err(reason) => eprintln!("T2-declined\t{name:?}\t{reason}"),
            }
            break;
        }
    }
}

fn checksum(compiler: u64, entry: u64, code: &[u8]) -> u64 {
    let mut hash = DefaultHasher::new();
    hash.write_u64(compiler);
    hash.write_u64(entry);
    hash.write(code);
    hash.finish()
}

pub(super) fn save(
    w: &Window,
    name: &str,
    executable: bool,
    code: &[u8],
    compiler: u64,
    entry: usize,
) -> Result<(), String> {
    let destination = Path::new(name);
    let temp = destination.with_file_name(format!(".egcl-{}.tmp", std::process::id()));
    if destination.file_name().is_none() || destination == temp {
        return Err("invalid destination".into());
    }
    let mut out = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(if executable { 0o700 } else { 0o600 })
        .open(&temp)
        .map_err(|e| e.to_string())?;
    let result = (|| -> io::Result<()> {
        let offset = if executable {
            let mut runtime = File::open("/proc/self/exe")?;
            let len =
                Window::application_offset(&mut runtime)?.unwrap_or(runtime.metadata()?.len());
            runtime.rewind()?;
            io::copy(&mut runtime.take(len), &mut out)?
        } else {
            0
        };
        out.write_all(MAGIC)?;
        for word in [
            compiler,
            entry as u64,
            code.len() as u64,
            checksum(compiler, entry as u64, code),
        ] {
            out.write_all(&word.to_le_bytes())?;
        }
        out.write_all(code)?;
        let aligned = out.stream_position()?.next_multiple_of(16);
        out.seek(SeekFrom::Start(aligned))?;
        w.dump_window(&mut out, &[]).map_err(io::Error::other)?;
        if executable {
            out.write_all(&offset.to_le_bytes())?;
            out.write_all(b"EGCLAPP1")?;
        }
        out.sync_all()?;
        drop(out);
        // Never truncate a mapped image, even on a failed save.
        fs::hard_link(&temp, destination)
    })();
    let _ = fs::remove_file(temp);
    result.map_err(|e| format!("{name}: {e}"))
}

pub(super) struct Restore {
    pub(super) repl: bool,
    file: File,
    pub(super) compiler: u64,
    entry: usize,
    end: u64,
}

impl Restore {
    pub(super) fn restore(&mut self, w: &mut Window, count: usize) -> Result<usize, String> {
        if self.entry >= count {
            return Err("invalid saved entry".into());
        }
        // SAFETY: The CLI accepts trusted build-local images only. The
        // original unit has just been linked in a fresh window.
        let extra = unsafe { w.restore_window(&mut self.file) }?;
        if !extra.is_empty() || self.file.stream_position().map_err(|e| e.to_string())? != self.end
        {
            return Err("trailing application data".into());
        }
        Ok(self.entry)
    }
}

pub(super) fn start(mut file: File, offset: u64, repl: bool) -> Completion {
    // Only the embedded unit belongs to the running ELF. External --image
    // files still use a private copy for verification and linking.
    let executable = (offset != 0).then(Window::executable_bytes).flatten();
    let read = (|| -> io::Result<_> {
        let end = file
            .metadata()?
            .len()
            .saturating_sub(if offset == 0 { 0 } else { 16 });
        file.seek(SeekFrom::Start(offset))?;
        let mut header = [0; 40];
        file.read_exact(&mut header)?;
        let word = |i: usize| u64::from_le_bytes(header[i..i + 8].try_into().unwrap());
        let (compiler, entry, len) = (word(8), word(16), word(24));
        let start = file.stream_position()?;
        let limit = start
            .checked_add(len)
            .filter(|&limit| &header[..8] == MAGIC && limit <= end)
            .ok_or_else(|| io::Error::other("invalid application header"))?;
        let code = if let Some(bytes) = &executable {
            std::borrow::Cow::Borrowed(
                bytes
                    .as_ref()
                    .get(start as usize..limit as usize)
                    .ok_or_else(|| io::Error::other("invalid application range"))?,
            )
        } else {
            let mut code = vec![0; len as usize];
            file.read_exact(&mut code)?;
            std::borrow::Cow::Owned(code)
        };
        if checksum(compiler, entry, &code) != word(32) {
            return Err(io::Error::other("damaged application code"));
        }
        let aligned = limit.next_multiple_of(16);
        file.seek(SeekFrom::Start(aligned))?;
        Ok((
            code,
            Restore {
                repl,
                file,
                compiler,
                entry: entry as usize,
                end,
            },
        ))
    })();
    let (code, app) = read.map_err(|e| e.to_string())?;
    execute(
        &code,
        "T1",
        &[],
        false,
        None,
        false,
        Some(Image::Application(app)),
    )
}
