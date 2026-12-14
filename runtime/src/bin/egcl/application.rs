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
        eprintln!("T2\t{definition}\t{revision}\tforced-assigned\t{name:?}");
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
    let bytes = emit_linked(w, compiler, definition, revision, name, &[])?;
    publish(w, job, &bytes)?;
    Ok((definition, revision))
}

fn emit_linked(
    w: &mut Window,
    compiler: usize,
    definition: u32,
    revision: u32,
    name: &str,
    samples: &[usize],
) -> Response {
    let mut data = w.conses.nil();
    if !samples.is_empty() {
        data = w
            .conses
            .vector(samples.len(), 0)
            .ok_or("profile allocation failed")?;
        for (i, &word) in samples.iter().enumerate() {
            if !w.conses.store_element(data, i, word << 1) {
                return Err("profile write failed".into());
            }
        }
    }
    let args = [(definition as usize) << 1, (revision as usize) << 1, data];
    // SAFETY: trusted image. The two fixnums and optional local vector
    // become managed arguments before any collecting code runs.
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
    Ok(bytes)
}

fn publish(
    w: &mut Window,
    job: egcl_runtime::code::Compilation,
    bytes: &[u8],
) -> Result<(usize, usize), String> {
    let body = verify(bytes).map_err(load_error)?;
    let exits = body.frame_exits();
    let id = w.install_compilation(&job, body).map_err(load_error)?;
    w.promote(job, id).map_err(load_error)?;
    Ok((id, exits))
}

type Request = (u32, u32, Vec<usize>);
type Response = Result<Vec<u8>, String>;

pub(super) struct Worker {
    requests: std::sync::mpsc::Receiver<Request>,
    results: std::sync::mpsc::Sender<Response>,
}

impl Worker {
    pub(super) fn run(self, w: &mut Window, names: &[String]) -> Completion {
        let compiler = compiler_slot(names)?;
        while let Ok((definition, revision, samples)) = self.requests.recv() {
            let slot = definition as usize - 1;
            let result = emit_linked(w, compiler, definition, revision, &names[slot], &samples);
            if self.results.send(result).is_err() {
                break;
            }
        }
        Ok(None)
    }
}

struct Pending {
    ticket: egcl_runtime::code::Compilation,
    definition: u32,
    revision: u32,
    heat: u32,
    trigger: &'static str,
}

// Keep the ticket and all managed pointers on the application thread.
// A single outstanding request bounds both queues, including on shutdown.
struct Background {
    sender: Option<std::sync::mpsc::Sender<Request>>,
    results: std::sync::mpsc::Receiver<Response>,
    thread: Option<std::thread::JoinHandle<()>>,
    pending: Option<Pending>,
    guarded: Vec<(usize, u32, u32, u64)>,
}

impl Background {
    fn start() -> Result<Self, String> {
        let mut file = File::open("/proc/self/exe").map_err(|e| e.to_string())?;
        let (offset, true) = Window::application_footer(&mut file)
            .map_err(|e| e.to_string())?
            .ok_or("background T2 requires an embedded REPL")?
        else {
            return Err("background T2 requires an embedded REPL".into());
        };
        let (sender, requests) = std::sync::mpsc::channel();
        let (results, receiver) = std::sync::mpsc::channel();
        let worker = Worker { requests, results };
        let thread = std::thread::Builder::new()
            .name("egcl-t2".into())
            .stack_size(16 * 1024 * 1024)
            .spawn(move || {
                if let Err(e) = load(file, offset, false, Some(worker)) {
                    eprintln!("T2 worker failed: {e}");
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(Self {
            sender: Some(sender),
            results: receiver,
            thread: Some(thread),
            pending: None,
            guarded: Vec::new(),
        })
    }

    fn submit(
        &mut self,
        w: &Window,
        slot: usize,
        trigger: &'static str,
        heat: u32,
    ) -> Result<(), String> {
        let ticket = w
            .begin_compilation(slot as u32, slot, &[])
            .map_err(load_error)?;
        let meta = w.metadata(slot).ok_or("missing T1 metadata")?;
        let (definition, revision) = (meta.definition, meta.revision);
        self.sender
            .as_ref()
            .unwrap()
            .send((
                definition,
                revision,
                w.arithmetic_samples(definition, revision),
            ))
            .map_err(|_| "compiler stopped")?;
        self.pending = Some(Pending {
            ticket,
            definition,
            revision,
            trigger,
            heat,
        });
        Ok(())
    }

    fn busy(&mut self, w: &mut Window, names: &[String]) -> bool {
        use std::sync::mpsc::TryRecvError;
        // Arithmetic exits resume before the sampled T1 operation.
        // Check which baseline counters advanced so a miss in one body
        // leaves independent guarded bodies active. Snapshot at publication,
        // since the application kept running while the worker compiled.
        if w.last_deopts > 0 {
            self.guarded
                .retain(|&(candidate, definition, revision, heat)| {
                    if w.arithmetic_heat(definition, revision) == heat {
                        return true;
                    }
                    if w.demote(candidate).is_ok() {
                        let name = &names[definition as usize - 1];
                        eprintln!("T2-backoff\t{definition}\t{revision}\t{name:?}");
                    }
                    false
                });
        }
        if self.pending.is_none() {
            return false;
        }
        let result = match self.results.try_recv() {
            Ok(result) => result,
            Err(TryRecvError::Empty) => return true,
            Err(TryRecvError::Disconnected) => Err("compiler stopped".into()),
        };
        let Pending {
            ticket,
            definition,
            revision,
            heat,
            trigger,
        } = self.pending.take().unwrap();
        let name = &names[definition as usize - 1];
        match result.and_then(|bytes| publish(w, ticket, &bytes)) {
            Ok((candidate, exits)) => {
                if exits > 0 {
                    self.guarded.push((
                        candidate,
                        definition,
                        revision,
                        w.arithmetic_heat(definition, revision),
                    ));
                    eprintln!("T2-guards\t{definition}\t{revision}\t{exits}\t{name:?}");
                }
                eprintln!("T2\t{definition}\t{revision}\tbackground-{trigger}\t{heat}\t{name:?}")
            }
            Err(reason) => eprintln!("T2-declined\t{name:?}\t{reason}"),
        }
        false
    }
}

impl Drop for Background {
    fn drop(&mut self) {
        drop(self.sender.take());
        if self.thread.take().unwrap().join().is_err() {
            eprintln!("T2 worker panicked");
        }
    }
}

fn compiler_slot(names: &[String]) -> Result<usize, String> {
    names
        .iter()
        .position(|n| n == "EGCL.XC::COMPILE-LINKED-T2")
        .ok_or_else(|| "missing resident T2 compiler".into())
}

/// Only one owner invokes managed code. Publish at most one new body
/// per input boundary, after the REPL has released all stack roots.
pub(super) struct ResidentTiering {
    compiler: usize,
    background: Option<Background>,
    attempted: std::collections::BTreeSet<u32>,
}

impl ResidentTiering {
    pub(super) fn new(w: &Window, names: &[String], background: bool) -> Result<Self, String> {
        if !w.has_profiles() {
            return Err("EGCL_AUTO_T2 requires a --profile bundle".into());
        }
        Ok(Self {
            compiler: compiler_slot(names)?,
            background: background.then(Background::start).transpose()?,
            attempted: Default::default(),
        })
    }

    pub(super) fn promote(&mut self, w: &mut Window, names: &[String]) {
        if self.background.as_mut().is_some_and(|bg| bg.busy(w, names)) {
            return;
        }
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
                || self.attempted.contains(&site.definition)
                || (self.background.is_some() && w.awaiting_arithmetic_samples(site, heat, 256))
            {
                continue;
            }
            self.attempted.insert(site.definition);
            let trigger = if site.kind == egcl_runtime::abi::PROFILE_ENTRY {
                "entry"
            } else {
                "backedge"
            };
            if let Some(bg) = &mut self.background {
                if let Err(reason) = bg.submit(w, slot, trigger, heat) {
                    eprintln!("T2-declined\t{name:?}\t{reason}");
                }
                break;
            }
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
    pub(super) worker: Option<Worker>,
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

pub(super) fn start(file: File, offset: u64, repl: bool) -> Completion {
    load(file, offset, repl, None)
}

fn load(mut file: File, offset: u64, repl: bool, worker: Option<Worker>) -> Completion {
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
                worker,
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
