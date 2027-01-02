// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A trusted native file unit followed by its relocatable heap.
#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use super::*;
use egcl_runtime::code::LiveCallee;
use std::{
    fs::{self, File},
    hash::{DefaultHasher, Hasher},
    io::{self, Seek, SeekFrom},

    path::Path,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

#[path = "entry_cost.rs"]
mod entry_cost;
#[path = "policy.rs"]
mod policy;
use policy::{Origin, Policy};
use std::time::{Duration, Instant};

const LOOP_DELAY: Duration = Duration::from_millis(20);
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
const PACKED: &[u8; 8] = b"EGUNIT05";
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

fn profile_vector(w: &mut Window, samples: &[usize]) -> Result<usize, String> {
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
    Ok(data)
}

fn emit_linked(
    w: &mut Window,
    compiler: usize,
    definition: u32,
    revision: u32,
    name: &str,
    samples: &[usize],
) -> Response {
    let data = profile_vector(w, samples)?;
    let args = [(definition as usize) << 1, (revision as usize) << 1, data];
    // SAFETY: trusted image. The two fixnums and optional local vector
    // become managed arguments before any collecting code runs.
    // Copy the returned object before entering managed code again.
    let result = unsafe { w.invoke_allocating(compiler, &args) }
        .map_err(|code| format!("T2 compilation failed for {name:?} (transfer {code})"))?;
    copy_object(w, &result, name)
}

fn copy_object(w: &Window, result: &[usize], name: &str) -> Response {
    let [object] = result else {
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
    #[cfg(target_arch = "x86_64")]
    let job = {
        let mut ticket = job;
        w.capture_linked_guards(&mut ticket, &body)
            .map_err(load_error)?;
        ticket
    };
    let id = w.install_compilation(&job, body).map_err(load_error)?;
    w.promote(job, id).map_err(load_error)?;
    Ok((id, exits))
}

use egcl_runtime::code::{HelperRetry, LiveRequest, LiveWorker};

enum Request {
    Osr(LiveRequest),
    HelperOsr(Vec<u8>, u32, Vec<usize>),
    Linked(u32, u32, Vec<usize>),
    Helper(Vec<u8>, Vec<usize>, Vec<usize>, Vec<LiveCallee>),
}

fn core_vector(w: &mut Window, bytes: Vec<u8>) -> Result<usize, String> {
    let data = w
        .conses
        .vector(bytes.len(), 0)
        .ok_or("Core allocation failed")?;
    for (i, b) in bytes.into_iter().enumerate() {
        if !w.conses.store_element(data, i, usize::from(b) << 1) {
            return Err("Core write failed".into());
        }
    }
    Ok(data)
}

// The path has at most two edges. Element zero holds caller Core,
// element one holds either callee Core or another call profile.
fn live_core_vector(
    w: &mut Window,
    bytes: Vec<u8>,
    path: &mut std::vec::IntoIter<LiveCallee>,
) -> Result<usize, String> {
    let data = core_vector(w, bytes)?;
    let Some(target) = path.next() else {
        return Ok(data);
    };
    let child = live_core_vector(w, target.core, path)?;
    let envelope = profile_vector(
        w,
        &[
            0,
            0,
            target.site,
            target.definition,
            target.hits,
            target.total,
        ],
    )?;
    if !w.conses.store_element(envelope, 0, data) || !w.conses.store_element(envelope, 1, child) {
        return Err("call profile write failed".into());
    }
    Ok(envelope)
}

fn emit_helper(
    w: &mut Window,
    compiler: usize,
    bytes: Vec<u8>,
    samples: &[usize],
    imports: &[usize],
    path: Vec<LiveCallee>,
) -> Response {
    let data = live_core_vector(w, bytes, &mut path.into_iter())?;
    let observations = profile_vector(w, samples)?;
    let imports = profile_vector(w, imports)?;
    // SAFETY: all vectors belong to the worker. No collection runs
    // during construction. The compiler roots its arguments on entry.
    let result = unsafe { w.invoke_allocating(compiler, &[data, observations, imports]) }
        .map_err(|code| format!("helper compilation failed (transfer {code})"))?;
    copy_object(w, &result, "helper")
}
type Response = Result<Vec<u8>, String>;

// Linux schedstat counts time actually running, excluding the startup
// wait and time descheduled. Read only for explicit cost tracing.
fn thread_cpu_us() -> Option<u64> {
    let stats = fs::read_to_string("/proc/thread-self/schedstat").ok()?;
    Some(stats.split_whitespace().next()?.parse::<u64>().ok()? / 1000)
}

pub(super) struct Worker {
    started: Instant,
    start_cpu: Option<u64>,
    trace: bool,
    service: Arc<std::sync::atomic::AtomicU64>,
    restored: Arc<AtomicBool>,
    requests: std::sync::mpsc::Receiver<Request>,
    results: std::sync::mpsc::Sender<Response>,
}

impl Worker {
    pub(super) fn run(self, w: &mut Window, names: &[String]) -> Completion {
        let compiler = compiler_slot(names)?;
        let osr = names
            .iter()
            .position(|n| n == "EGCL.XC::COMPILE-LINKED-OSR");
        let helper_osr = names.iter().position(|n| n == "EGCL.XC::COMPILE-HELPER-OSR");
        let helper = names.iter().position(|n| n == "EGCL.XC::COMPILE-HELPER-T2");
        if self.trace {
            eprintln!(
                "T2-cost\trestore-us\t{}",
                self.started.elapsed().as_micros()
            );
            if let (Some(start), Some(end)) = (self.start_cpu, thread_cpu_us()) {
                eprintln!("T2-cost\trestore-cpu-us\t{}", end.saturating_sub(start));
            }
        }
        self.restored.store(true, Ordering::Release);
        while let Ok(request) = self.requests.recv() {
            let entry = match &request {
                Request::Linked(id, _, samples) if samples.is_empty() => {
                    Some((*id, Instant::now()))
                }
                _ => None,
            };
            let result = match request {
                Request::HelperOsr(bytes, definition, samples) => helper_osr
                    .ok_or_else(|| "missing helper OSR compiler".to_owned())
                    .and_then(|slot| {
                        let data = core_vector(w, bytes)?;
                        let mut args = vec![data, (definition as usize) << 1];
                        if !samples.is_empty() {
                            args.push(profile_vector(w, &samples)?);
                        }
                        // SAFETY: the worker owns the copied vectors and the
                        // trusted compiler roots its arguments on entry.
                        let result = unsafe { w.invoke_allocating(slot, &args) }
                            .map_err(|code| format!("helper OSR failed (transfer {code})"))?;
                        copy_object(w, &result, "helper OSR")
                    }),
                Request::Osr(site) => osr
                    .ok_or_else(|| "missing OSR compiler".to_owned())
                    .and_then(|slot| {
                        let args = [
                            (site.definition as usize) << 1,
                            (site.revision as usize) << 1,
                        ];
                        // SAFETY: the trusted resident compiler receives two fixnums.
                        let result = unsafe { w.invoke_allocating(slot, &args) }
                            .map_err(|code| format!("OSR compilation failed (transfer {code})"))?;
                        copy_object(w, &result, "OSR")
                    }),
                Request::Linked(definition, revision, samples) => emit_linked(
                    w,
                    compiler,
                    definition,
                    revision,
                    &names[definition as usize - 1],
                    &samples,
                ),
                Request::Helper(bytes, samples, imports, callee) => helper
                    .ok_or_else(|| "missing helper compiler".to_owned())
                    .and_then(|slot| emit_helper(w, slot, bytes, &samples, &imports, callee)),
            };
            if let Some((id, start)) = entry {
                let us = start.elapsed().as_micros() as u64;
                self.service.store(us, Ordering::Relaxed);
                if self.trace {
                    eprintln!("T2-cost\tcompile-us\t{us}\t{id}");
                }
            }
            if self.results.send(result).is_err() {
                break;
            }
        }
        Ok(None)
    }
}

struct Pending {
    reply: Option<Response>,
    helper: Option<(usize, String)>,
    ticket: egcl_runtime::code::Compilation,
    definition: u32,
    revision: u32,
    heat: u32,
    trigger: &'static str,
}

// Keep the ticket and all managed pointers on the application thread.
// A single outstanding request bounds both queues, including on shutdown.
struct Background {
    wake: Option<std::sync::mpsc::SyncSender<Instant>>,
    service: Arc<std::sync::atomic::AtomicU64>,
    restored: Arc<AtomicBool>,
    sender: Option<std::sync::mpsc::Sender<Request>>,
    results: std::sync::mpsc::Receiver<Response>,
    thread: Option<std::thread::JoinHandle<()>>,
    pending: Option<Pending>,
    live: Option<LiveRequest>,
    completed: Vec<(LiveRequest, Response)>,
    guarded: Vec<(usize, u32, u32, u64)>,
}

impl Background {
    // The wake signal lets the worker start restoring its own image.
    fn ensure_started(&mut self) {
        if let Some(wake) = self.wake.take() {
            let _ = wake.send(Instant::now());
        }
    }

    fn start() -> Result<Self, String> {
        let mut file = egcl_runtime::executable_file().map_err(|e| e.to_string())?;
        let (offset, kind @ (ImageKind::Repl | ImageKind::Language)) = Window::image_footer(&mut file)
            .map_err(|e| e.to_string())?
            .ok_or("background T2 requires an embedded compiler")?
        else {
            return Err("background T2 requires an embedded compiler".into());
        };
        // A language executable runs a program that starts in T1 and
        // relies on the worker for every optimised body, so its worker
        // restores at once. The Lisp REPL waits for the first hot body.
        let lazy = match std::env::var("EGCL_WORKER_START").as_deref() {
            Ok("eager") => false,
            Ok("lazy") => true,
            Err(std::env::VarError::NotPresent) => kind != ImageKind::Language,
            _ => return Err("EGCL_WORKER_START must be eager or lazy".into()),
        };
        let (sender, requests) = std::sync::mpsc::channel();
        let (results, receiver) = std::sync::mpsc::channel();
        let restored = Arc::new(AtomicBool::new(false));
        let service = Arc::new(std::sync::atomic::AtomicU64::new(0));
        let (wake, start) = std::sync::mpsc::sync_channel(1);
        let trace = std::env::var_os("EGCL_TRACE_ENTRY_COST").is_some();
        let worker_service = service.clone();
        let worker_restored = restored.clone();
        let spawned = Instant::now();
        let thread = std::thread::Builder::new()
            .name("egcl-t2".into())
            .stack_size(16 * 1024 * 1024)
            .spawn(move || {
                let started = if lazy {
                    // EOF before a compilation opportunity cancels the restore.
                    let Ok(time) = start.recv() else { return };
                    time
                } else {
                    spawned
                };
                let worker = Worker {
                    started,
                    start_cpu: if trace { thread_cpu_us() } else { None },
                    trace,
                    service: worker_service,
                    restored: worker_restored,
                    requests,
                    results,
                };
                if let Err(e) = load(file, offset, false, Some(worker)) {
                    eprintln!("T2 worker failed: {e}");
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(Self {
            wake: lazy.then_some(wake),
            restored,
            service,
            sender: Some(sender),
            results: receiver,
            thread: Some(thread),
            pending: None,
            live: None,
            completed: Vec::new(),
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
        self.ensure_started();
        self.sender
            .as_ref()
            .unwrap()
            .send(Request::Linked(
                definition,
                revision,
                w.arithmetic_samples(definition, revision),
            ))
            .map_err(|_| "compiler stopped")?;
        self.pending = Some(Pending {
            reply: None,
            helper: None,
            ticket,
            definition,
            revision,
            trigger,
            heat,
        });
        Ok(())
    }

    fn submit_helper(
        &mut self,
        w: &mut Window,
        input: usize,
        site: egcl_runtime::code::profile::Site,
        heat: u32,
        trigger: &'static str,
        name: String,
    ) -> Result<(), String> {
        let mut ticket = w.begin_helper(site.definition).map_err(load_error)?;
        // SAFETY: input is the resident exporter. Only copied bytes
        // cross to the worker, never tagged words or addresses.
        let data = unsafe { w.helper_input(input, &mut ticket, true) }.map_err(load_error)?;
        let bytes = copy_object(w, &[data], &name)?;
        // SAFETY: obtain the owner's pools only after copying Core. No
        // pool pointer survives another invocation or reaches the worker.
        let imports = if cfg!(any(target_arch = "x86_64", target_arch = "aarch64")) {
            let pools = unsafe { w.helper_input(input, &mut ticket, false) }.map_err(load_error)?;
            w.helper_imports(pools)
        } else {
            Vec::new()
        };
        let samples = w.helper_operand_samples(site);
        let trigger = match w.helper_retry(site.definition) {
            HelperRetry::Initial => trigger,
            HelperRetry::Selective => "site-retry",
            HelperRetry::Generic => "generic-retry",
        };
        self.ensure_started();
        self.sender
            .as_ref()
            .unwrap()
            .send(Request::Helper(bytes, samples, imports, Vec::new()))
            .map_err(|_| "compiler stopped")?;
        self.pending = Some(Pending {
            reply: None,
            helper: Some((input, name)),
            ticket,
            definition: site.definition,
            revision: site.revision,
            heat,
            trigger,
        });
        Ok(())
    }

    // Only the input boundary can validate the ticket and publish.
    // Retain its reply there while freeing the worker for a live entry.
    fn awaiting_boundary_reply(&mut self) -> bool {
        use std::sync::mpsc::TryRecvError;
        let Some(pending) = self.pending.as_mut() else {
            return false;
        };
        if pending.reply.is_none() {
            debug_assert!(self.live.is_none());
            pending.reply = Some(match self.results.try_recv() {
                Ok(result) => result,
                Err(TryRecvError::Empty) => return true,
                Err(TryRecvError::Disconnected) => Err("compiler stopped".into()),
            });
        }
        false
    }

    fn take_completed(&mut self, request: LiveRequest) -> Option<Response> {
        let index = self.completed.iter().position(|(key, _)| *key == request)?;
        Some(self.completed.remove(index).1)
    }

    // A response can only be installed at the matching checkpoint.
    // Stash replies for other entries so they cannot block this one.
    fn poll_live(&mut self, request: LiveRequest) -> Option<Response> {
        if let Some(old) = self.live {
            let result = match self.results.try_recv() {
                Err(std::sync::mpsc::TryRecvError::Empty) => return None,
                Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                    self.live = None;
                    return None;
                }
                Ok(result) => result,
            };
            self.live = None;
            if old == request {
                return Some(result);
            }
            // Bound unlinked objects even if no sampled site ever returns.
            // Eviction leaves T1 intact and allows a later retry.
            if self.completed.len() == 8 {
                drop(self.completed.remove(0));
            }
            self.completed.push((old, result));
        }
        None
    }

    fn busy(&mut self, w: &mut Window, names: &[String], report: bool) -> bool {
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
                    if w.demote(candidate).is_ok() && report {
                        let name = &names[definition as usize - 1];
                        eprintln!("T2-backoff\t{definition}\t{revision}\t{name:?}");
                    }
                    false
                });
        }
        self.completed.clear();
        if self.live.is_some() {
            // The invocation ended before a later visit could take the
            // result. Drain it before sending an ordinary promotion.
            if matches!(self.results.try_recv(), Err(TryRecvError::Empty)) {
                return true;
            }
            self.live = None;
        }
        if self.awaiting_boundary_reply() {
            return true;
        }
        let Some(Pending {
            reply: Some(result),
            helper,
            ticket,
            definition,
            revision,
            heat,
            trigger,
        }) = self.pending.take()
        else {
            return false;
        };
        if let Some((input, name)) = helper {
            match result.and_then(|bytes| {
                let body = verify(&bytes).map_err(load_error)?;
                // SAFETY: one outstanding request ties the verified bytes to
                // the owner ticket and the original trusted exporter.
                unsafe { w.publish_helper(input, ticket, body) }.map_err(load_error)
            }) {
                _ if !report => (),
                Ok(()) => {
                    eprintln!("T2\t{definition}\t{revision}\thelper-{trigger}\t{heat}\t{name:?}")
                }
                Err(reason) => eprintln!("T2-declined\t{name:?}\t{reason}"),
            }
            return false;
        }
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
                    if report {
                        eprintln!("T2-guards\t{definition}\t{revision}\t{exits}\t{name:?}");
                    }
                }
                if report {
                    eprintln!(
                        "T2\t{definition}\t{revision}\tbackground-{trigger}\t{heat}\t{name:?}"
                    )
                }
            }
            Err(reason) if report => eprintln!("T2-declined\t{name:?}\t{reason}"),
            Err(_) => (),
        }
        false
    }
}

impl Drop for Background {
    fn drop(&mut self) {
        drop(self.wake.take());
        drop(self.sender.take());
        if self.thread.take().unwrap().join().is_err() {
            eprintln!("T2 worker panicked");
        }
    }
}

// A loop can be hot across many calls without ever taking two
// checkpoints in the same call. Count sampled backedges within one input,
// dropping a burst after a gap so sporadic calls cannot start a compiler.
struct LoopWindow {
    start: Instant,
    last: Instant,
    calls: u32,
    samples: u32,
}

impl LoopWindow {
    fn new(now: Instant) -> Self {
        Self { start: now, last: now, calls: 0, samples: 0 }
    }

    fn observe(&mut self, calls: u32, now: Instant) -> bool {
        let same_call = self.samples != 0 && self.calls == calls;
        if !same_call && now.duration_since(self.last) > LOOP_DELAY {
            *self = Self::new(now);
        }
        self.last = now;
        self.calls = calls;
        self.samples = self.samples.saturating_add(1);
        // x86-64 samples once every 16384 backedges. Let entry
        // specialization handle short bursts and infrequent repeats.
        same_call || (self.samples >= 16 && now.duration_since(self.start) >= LOOP_DELAY)
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
#[test]
fn sustained_loop_samples_survive_call_boundaries() {
    let start = Instant::now();
    let mut window = LoopWindow::new(start);
    assert!(!window.observe(1, start));
    assert!(window.observe(1, start));
    let mut window = LoopWindow::new(start);
    for call in 1..=20 {
        assert!(!window.observe(call, start + Duration::from_millis((call - 1) as u64)));
    }
    assert!(window.observe(21, start + LOOP_DELAY));
    assert!(!window.observe(22, start + 3 * LOOP_DELAY));
    assert!(!window.observe(23, start + 4 * LOOP_DELAY));
}

/// Ordinary bundles count named REPL and FASL definitions and a
/// subset of saved library helpers. Both use the same lazy worker.
pub(super) struct AutomaticHelpers {
    policy: Policy,
    input: Option<usize>,
    script: std::collections::BTreeMap<u32, Arc<[u8]>>,
    trace: bool,
    worker: Arc<std::sync::Mutex<Option<Background>>>,
    attempted: std::collections::BTreeSet<(u32, Origin)>,
    attempted_loops: std::collections::BTreeSet<u32>,
    loop_starts: std::collections::BTreeMap<u32, LoopWindow>,
    pending: Option<((u32, Origin), u32)>,
}

impl LiveWorker for AutomaticHelpers {
    // Saved library code in the ordinary image has no OSR sources.
    fn check(&mut self, _: LiveRequest, _: &str) -> Option<Vec<u8>> {
        None
    }

    fn check_entry(&mut self, request: LiveRequest, name: &str, heat: u32) -> Option<Vec<u8>> {
        let key = (request.definition, Origin::Saved);
        if self.input.is_none() || request.operation.is_some() || !eligible_library(name, heat) {
            return None;
        }
        self.exchange(request, key, || {
            Request::Linked(request.definition, request.revision, Vec::new())
        })
    }

    fn check_helper_loop(
        &mut self,
        request: LiveRequest,
        core: &[u8],
        calls: u32,
        samples: &dyn Fn() -> Vec<usize>,
    ) -> Option<Vec<u8>> {
        self.loop_job(request, calls, || {
            // Only the s390x OSR compiler uses operand samples. An x86-64
            // body reached by OSR carries no speculative guards.
            let samples = if cfg!(target_arch = "s390x") { samples() } else { Vec::new() };
            Request::HelperOsr(core.to_vec(), 1, samples)
        })
    }

    fn check_loop(&mut self, request: LiveRequest, _: &str, calls: u32) -> Option<Vec<u8>> {
        let core = self.script.get(&request.definition)?.clone();
        self.loop_job(request, calls, || Request::HelperOsr(core.to_vec(), request.definition, Vec::new()))
    }

    fn check_helper(
        &mut self,
        retry: HelperRetry,
        request: LiveRequest,
        core: &[u8],
        samples: &dyn Fn() -> (Vec<usize>, Vec<usize>, Vec<LiveCallee>),
    ) -> Option<Vec<u8>> {
        self.exchange(request, (request.definition, helper_origin(retry)), || {
            let (operands, imports, path) = samples();
            Request::Helper(core.to_vec(), operands, imports, path)
        })
    }

    fn declined_entry(&mut self, name: &str, error: egcl_runtime::object::LoadError) {
        #[cfg(not(target_family = "wasm"))]
        if trace_live() {
            eprintln!("T2-refused\t{name:?}\t{error:?}");
        }
        #[cfg(target_family = "wasm")]
        let _ = (name, error);
    }
    fn admitted(&mut self, request: LiveRequest, name: &str) {
        #[cfg(not(target_family = "wasm"))]
        if trace_live() {
            eprintln!("T2-admitted\t{}\t{name:?}", request.definition);
        }
        if self.trace && let Some(site) = request.operation {
            eprintln!("osr-site={site} osr-entries=1 osr-body={name}");
        }
    }
    fn published(&mut self, _: usize, _: u32, _: u32, _: u64) {}
}

impl AutomaticHelpers {
    fn loop_job(&mut self, request: LiveRequest, calls: u32, job: impl FnOnce() -> Request) -> Option<Vec<u8>> {
        if calls == u32::MAX || self.attempted_loops.contains(&request.definition) {
            return None;
        }
        let now = Instant::now();
        let first = self.loop_starts.entry(request.definition)
            .or_insert_with(|| LoopWindow::new(now));
        if !first.observe(calls, now) {
            return None;
        }
        // OSR must preserve the active frame and cannot specialize its
        // calls. Give a recurring helper the normal entry compilation
        // window even with a warm worker. Long calls can still use OSR.
        if self.input.is_some() && first.start.elapsed() < LOOP_DELAY
            && let Some(id) = request.definition.checked_sub(egcl_runtime::abi::HELPER_DEFINITION_BIT)
            && self.policy.recurring_loop(id, request.revision, Instant::now())
        {
            return None;
        }
        self.exchange(request, (request.definition, Origin::Helper), job)
    }

    fn exchange(
        &mut self,
        request: LiveRequest,
        key: (u32, Origin),
        job: impl FnOnce() -> Request,
    ) -> Option<Vec<u8>> {
        // A declined loop import must not block ordinary entry promotion.
        let is_loop = request.operation.is_some();
        if !is_loop && self.attempted.contains(&key) {
            return None;
        }
        // Never pass managed data to the worker or wait for compilation.
        let mut slot = self.worker.try_lock().ok()?;
        if slot.is_none() {
            // Restoring the compiler costs more than many complete runs.
            // Require sustained backedges in this input before starting it.
            if is_loop && self.loop_starts.get(&request.definition)?.start.elapsed()
                < LOOP_DELAY
            {
                return None;
            }
            // An environment write can cancel a boundary ticket in
            // this same input. Retire it before replacing the worker.
            if let Some((key, revision)) = self.pending.take() {
                self.attempted.remove(&key);
                self.policy.retry_cancelled(key, revision, Instant::now());
            }
            let Ok(worker) = Background::start() else {
                if is_loop {
                    self.attempted_loops.insert(request.definition);
                } else {
                    self.attempted.insert(key);
                }
                return None;
            };
            *slot = Some(worker);
        }
        let bg = slot.as_mut()?;
        if bg.awaiting_boundary_reply() {
            return None;
        }
        bg.ensure_started();
        let reply = bg.take_completed(request).or_else(|| bg.poll_live(request));
        if let Some(result) = reply {
            if is_loop {
                self.attempted_loops.insert(request.definition);
            } else {
                self.attempted.insert(key);
            }
            // EGCL_TRACE_LIVE=1 says why the compiler declined a body.
            #[cfg(not(target_family = "wasm"))]
            if let Err(reason) = &result
                && trace_live()
            {
                eprintln!("T2-declined\t{}\t{reason}", request.definition);
            }
            return result.ok();
        }
        if bg.live.is_none() {
            bg.sender.as_ref()?.send(job()).ok()?;
            bg.live = Some(request);
        }
        None
    }

    pub(super) fn new(w: &mut Window, names: &[String]) -> Option<Self> {
        let input = names.iter().position(|n| n == "EGCL.XC::HELPER-T2-INPUT")?;
        Some(Self::session(w, Some(input)))
    }

    pub(super) fn script(w: &mut Window, cores: std::collections::BTreeMap<u32, Arc<[u8]>>, trace: bool) -> Self {
        let mut owner = Self::session(w, None);
        owner.script = cores;
        owner.trace = trace;
        owner
    }

    fn session(w: &mut Window, input: Option<usize>) -> Self {
        // A worker spawned at launch has been restoring its image while
        // this thread restored its own.
        let early = PRESTARTED.lock().ok().and_then(|mut slot| slot.take());
        let worker = Arc::new(std::sync::Mutex::new(early));
        let handle = Arc::downgrade(&worker);
        w.guard_environment_writes(move || {
            let Some(handle) = handle.upgrade() else {
                return true;
            };
            let Ok(mut slot) = handle.try_lock() else {
                return false;
            };
            // Drop joins the worker, including any outstanding compilation.
            // Its unpublished result is discarded. T1 remains callable.
            drop(slot.take());
            true
        });
        Self {
            input,
            script: Default::default(),
            trace: false,
            policy: Policy::new(Instant::now()),
            worker,
            attempted: Default::default(),
            attempted_loops: Default::default(),
            loop_starts: Default::default(),
            pending: None,
        }
    }

    pub(super) fn promote(&mut self, w: &mut Window, names: &[String]) {
        let Some(input) = self.input else { return };
        self.loop_starts.clear();
        let Ok(mut slot) = self.worker.lock() else {
            return;
        };
        if slot.is_none()
            && let Some((key, revision)) = self.pending.take()
        {
            // An environment change cancelled this compilation.
            self.attempted.remove(&key);
            self.policy.retry_cancelled(key, revision, Instant::now());
        }
        let busy = slot.as_mut().is_some_and(|bg| bg.busy(w, names, false));
        if !busy {
            self.pending = None;
        }
        let saved = w.tiering_counts().filter_map(|(site, heat)| {
            let name = names
                .get(site.definition.checked_sub(1)? as usize)?
                .as_str();
            (!self.attempted.contains(&(site.definition, Origin::Saved))
                && eligible_library(name, heat))
            .then_some((Origin::Saved, site, heat, name))
        });
        let rows = w.named_helper_counts().filter_map(|(site, heat, name)| {
            let key = helper_attempt(w, site.definition);
            (!self.attempted.contains(&key)).then_some((key.1, site, heat, name))
        });
        let Some(choice) = self
            .policy
            .choose(Instant::now(), busy, saved.chain(rows), |_| true)
        else {
            return;
        };
        let key = (choice.site.definition, choice.origin);
        let revision = choice.site.revision;
        self.attempted.insert(key);
        if slot.is_none() {
            *slot = Background::start().ok();
        }
        let Some(bg) = slot.as_mut() else {
            return;
        };
        let result = match choice.origin {
            Origin::Saved => bg.submit(
                w,
                choice.site.definition as usize - 1,
                choice.trigger,
                choice.heat,
            ),
            _ => bg.submit_helper(
                w,
                input,
                choice.site,
                choice.heat,
                choice.trigger,
                choice.name.to_owned(),
            ),
        };
        if result.is_ok() {
            self.pending = Some((key, revision));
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
    adaptive: Option<Policy>,
    entries: Option<entry_cost::Entries>,
    internal: entry_cost::Internal,
    background: Option<Background>,
    attempted: std::collections::BTreeSet<u32>,
    helper_input: Option<usize>,
    attempted_helpers: std::collections::BTreeSet<(u32, Origin)>,
}

#[cfg(not(target_family = "wasm"))]
fn trace_live() -> bool {
    static TRACE: ::std::sync::OnceLock<bool> = ::std::sync::OnceLock::new();
    *TRACE.get_or_init(|| ::std::env::var_os("EGCL_TRACE_LIVE").is_some())
}

fn eligible(name: &str) -> bool {
    name.contains("::") && !name.starts_with("EGCL-") && !name.starts_with("EGCL.")
}

// The MOP also runs while loading code. Require sustained use before
// spending a worker slot on a saved helper. Keep compiler code and
// synchronous promotion on the existing application-only policy.
fn eligible_saved(name: &str, heat: u32, background: bool) -> bool {
    eligible(name) || (background && heat >= 65_536 && name.starts_with("EGCL-CLOS::"))
}

// FASL loading and symbol resolution use hash probes. Short output
// bursts can also finish before the worker has restored its image.
fn eligible_library(name: &str, heat: u32) -> bool {
    (heat >= 65_536 && (name.starts_with("EGCL-CLOS::") || matches!(name, "+" | "-")))
        || (heat >= 131_072 && name.starts_with("EGCL-INPUT::"))
        || (heat >= 1_048_576
            && (name.starts_with("EGCL-HASH::")
                || name.starts_with("EGCL-NUMBERS::")
                || name.starts_with("EGCL-SEQUENCE::")
                || name.starts_with("EGCL-STREAMS::")
                || name.starts_with("EGCL-PACKAGES::")))
}

#[test]
fn saved_nary_arithmetic_needs_sustained_heat() {
    for name in ["+", "-"] {
        assert!(!eligible_library(name, 65_535));
        assert!(eligible_library(name, 65_536));
    }
    assert!(!eligible_library("*", u32::MAX));
}

#[test]
fn saved_numeric_helpers_need_sustained_heat() {
    let shift = "EGCL-NUMBERS::%ASH";
    assert!(!eligible_library(shift, 1_048_575));
    assert!(eligible_library(shift, 1_048_576));
    assert!(!eligible_library("EGCL-NUMBERS-TEST::F", u32::MAX));
    assert!(!eligible_saved(shift, u32::MAX, true));
}

#[test]
fn saved_list_scans_need_sustained_heat() {
    let scan = "EGCL-SEQUENCE::%RASSOC-EQ";
    assert!(!eligible_library(scan, 1_048_575));
    assert!(eligible_library(scan, 1_048_576));
    assert!(!eligible_library("EGCL-SEQUENCE-TEST::F", u32::MAX));
    assert!(!eligible_saved(scan, u32::MAX, true));
}

#[test]
fn saved_package_reads_need_sustained_heat() {
    let read = "EGCL-PACKAGES::%CURRENT-VALUE";
    assert!(!eligible_library(read, 1_048_575));
    assert!(eligible_library(read, 1_048_576));
    assert!(!eligible_library("EGCL-PACKAGES-TEST::F", u32::MAX));
    assert!(!eligible_saved(read, u32::MAX, true));
}

#[test]
fn saved_stream_reads_need_sustained_heat() {
    let stream = "EGCL-INPUT::%READ-CHAR";
    assert!(!eligible_library(stream, 131_071));
    assert!(eligible_library(stream, 131_072));
    assert!(!eligible_library("EGCL-INPUT-TEST::F", u32::MAX));
    assert!(!eligible_saved(stream, u32::MAX, true));
}

#[test]
fn saved_stream_writes_need_sustained_heat() {
    let stream = "EGCL-STREAMS::%WRITE-CHAR";
    assert!(!eligible_library(stream, 1_048_575));
    assert!(eligible_library(stream, 1_048_576));
    assert!(!eligible_library("EGCL-STREAMS-TEST::F", u32::MAX));
    assert!(!eligible_saved(stream, u32::MAX, true));
}

#[test]
fn saved_table_probes_need_sustained_heat() {
    let hash = "EGCL-HASH::%EQUAL-HASH";
    assert!(!eligible_library(hash, 1_048_575));
    assert!(eligible_library(hash, 1_048_576));
    assert!(!eligible_library("EGCL-HASH-TEST::F", u32::MAX));
    assert!(!eligible_library("EGCL.XC::F", u32::MAX));
    assert!(!eligible_saved(hash, u32::MAX, true));
}

#[test]
fn saved_mop_requires_sustained_background_heat() {
    let mop = "EGCL-CLOS::%DISPATCH-ONE";
    assert!(!eligible_saved(mop, 65_535, true));
    assert!(eligible_saved(mop, 65_536, true));
    assert!(!eligible_saved(mop, u32::MAX, false));
    assert!(!eligible(mop));
    for excluded in ["EGCL-CLOS-TEST::F", "EGCL-MOP::F", "EGCL.XC::F", "EGCL-ARRAY::F", "F"] {
        assert!(!eligible_saved(excluded, u32::MAX, true));
    }
    assert!(eligible_saved("APP::F", 1024, false));
}

#[test]
fn live_entry_waits_for_restore_and_releases_the_slot_across_phases() {
    let (sender, requests) = std::sync::mpsc::channel();
    let (wake, start) = std::sync::mpsc::sync_channel(1);
    let restored = Arc::new(AtomicBool::new(false));
    let (finish, wait) = std::sync::mpsc::channel::<()>();
    let mut owner = ResidentTiering {
        compiler: 0,
        entries: None,
        internal: Default::default(),
        adaptive: Some(Policy::new(std::time::Instant::now())),
        background: Some(Background {
            wake: Some(wake),
            service: Default::default(),
            restored: restored.clone(),
            sender: Some(sender),
            results: std::sync::mpsc::channel().1,
            thread: Some(std::thread::spawn(move || {
                let _ = wait.recv();
            })),
            pending: None,
            live: None,
            completed: Vec::new(),
            guarded: Vec::new(),
        }),
        attempted: Default::default(),
        helper_input: None,
        attempted_helpers: Default::default(),
    };
    // Drop the sender before joining the mock worker, even on panic.
    let restore_complete = finish;
    assert!(!owner.restoring());
    let request = LiveRequest {
        definition: 40,
        revision: 1,
        operation: None,
        epoch: 1,
    };
    let name = "EGCL-HASH::%EQL";
    assert!(owner.prepare_session());
    assert!(
        owner
            .check_sized_entry(request, name, 32768, 4096)
            .is_none()
    );
    assert!(start.try_recv().is_ok());
    assert!(owner.restoring());
    assert!(!owner.prepare_session());
    assert!(matches!(
        start.try_recv(),
        Err(std::sync::mpsc::TryRecvError::Disconnected)
    ));
    assert!(matches!(
        requests.try_recv(),
        Err(std::sync::mpsc::TryRecvError::Empty)
    ));
    restored.store(true, Ordering::Release);
    assert!(!owner.restoring());
    drop(restore_complete);
    // The next caller frees the slot, but the larger job observed
    // during restore wins. Only its own checkpoint may take the reply.
    let tiny = LiveRequest {
        definition: 43,
        ..request
    };
    assert!(
        owner
            .check_sized_entry(tiny, "EGCL-HASH::%TINY", 65536, 128)
            .is_none()
    );
    assert!(matches!(requests.try_recv(), Ok(Request::Linked(40, 1, _))));
    let (replies, receiver) = std::sync::mpsc::channel();
    owner.background.as_mut().unwrap().results = receiver;
    let next = LiveRequest {
        definition: 41,
        operation: Some(2),
        ..request
    };
    let loop_name = "CL-USER::LOOP";
    // No second job until the first one finishes.
    assert!(owner.check(next, loop_name).is_none());
    assert!(matches!(
        requests.try_recv(),
        Err(std::sync::mpsc::TryRecvError::Empty)
    ));
    replies.send(Ok(vec![40])).unwrap();
    assert!(owner.check(next, loop_name).is_none());
    assert!(matches!(requests.try_recv(), Ok(Request::Osr(r)) if r == next));

    // Returning to the first function can claim its result even while
    // the worker is compiling an unrelated loop.
    assert_eq!(
        owner.check_sized_entry(request, name, 49152, 4096),
        Some(vec![40])
    );
    replies.send(Ok(vec![41])).unwrap();
    let later = LiveRequest {
        definition: 42,
        ..request
    };
    assert!(owner.check_sized_entry(later, name, 65536, 2048).is_none());
    assert!(matches!(requests.try_recv(), Ok(Request::Linked(42, 1, _))));
    let rebound = LiveRequest {
        epoch: next.epoch + 1,
        ..next
    };
    assert!(owner.check(rebound, loop_name).is_none());
    replies.send(Ok(vec![42])).unwrap();
    assert!(owner.check(rebound, loop_name).is_none());
    assert!(matches!(requests.try_recv(), Ok(Request::Osr(r)) if r == rebound));
    replies.send(Ok(vec![43])).unwrap();
    assert_eq!(owner.check(rebound, loop_name), Some(vec![43]));

    // While restoring, remember both contenders without occupying the
    // slot. A third, untrained entry may dispatch the most expensive one.
    owner.entries = Some(
        entry_cost::Entries::read(
            "EGCL-ENTRY-2\n50\t1\t500000\t5\t100\tP::A\n51\t1\t150000\t70\t75\tP::B",
        )
        .unwrap(),
    );
    let a = LiveRequest {
        definition: 50,
        ..request
    };
    let b = LiveRequest {
        definition: 51,
        ..request
    };
    let c = LiveRequest {
        definition: 52,
        ..request
    };
    restored.store(false, Ordering::Release);
    assert_eq!(owner.check_sized_entry(a, "P::A", 32768, 512), None);
    assert_eq!(owner.check_sized_entry(b, "P::B", 32768, 512), None);
    assert!(requests.try_recv().is_err());
    restored.store(true, Ordering::Release);
    assert_eq!(owner.check_sized_entry(c, "P::C", 32768, 512), None);
    assert!(matches!(requests.try_recv(), Ok(Request::Linked(51, 1, _))));
    replies.send(Ok(vec![51])).unwrap();
    let osr = LiveRequest {
        definition: 53,
        ..next
    };
    assert_eq!(owner.check(osr, loop_name), None);
    assert!(matches!(requests.try_recv(), Ok(Request::Osr(r)) if r == osr));
    let changed = LiveRequest { epoch: 2, ..b };
    assert_eq!(owner.check_sized_entry(changed, "P::B", 49152, 512), None);
    assert_eq!(
        owner.check_sized_entry(b, "P::B", 49152, 512),
        Some(vec![51])
    );
}

fn helper_attempt(w: &Window, definition: u32) -> (u32, Origin) {
    (definition, helper_origin(w.helper_retry(definition)))
}

fn helper_origin(retry: HelperRetry) -> Origin {
    match retry {
        HelperRetry::Initial => Origin::Helper,
        HelperRetry::Selective => Origin::SelectiveHelper,
        HelperRetry::Generic => Origin::GenericHelper,
    }
}

impl ResidentTiering {
    fn checkpoint(
        &mut self,
        request: LiveRequest,
        name: &str,
        heat: u32,
        bytes: usize,
    ) -> Option<Vec<u8>> {
        let bg = self.background.as_mut()?;
        // Startup lookups can outlive the first input's entire heat
        // window. Keep the single queue slot free for a boundary job
        // while the worker is restoring its image.
        if bg.pending.is_some()
            || !(eligible(name) || (request.operation.is_none() && name.starts_with("EGCL-")))
            || self.attempted.contains(&request.definition)
        {
            return None;
        }
        // Entry jobs must observe readiness before submission, so the
        // restore signal must precede the readiness check. OSR can queue now.
        bg.ensure_started();
        // Only the matching callback may link a reply. A different hot
        // site can still free the compiler slot when a burst ends.
        if let Some(result) = bg.take_completed(request) {
            return self.take_live(request, name, result);
        }
        if request.operation.is_none() {
            if let Some(entries) = &mut self.entries
                && bg.live != Some(request)
            {
                entries.observe(request, name, heat, Instant::now());
            }
            if self.entries.is_none() && name.starts_with("EGCL-") && bg.live != Some(request) {
                self.internal.observe(request, heat, bytes, Instant::now());
            }
            if !bg.restored.load(Ordering::Acquire) {
                return None;
            }
        }
        if let Some(result) = bg.poll_live(request) {
            return self.take_live(request, name, result);
        }
        if bg.live.is_some() {
            return None;
        }
        // Drain the previous reply before admission. An unprofitable
        // checkpoint can still dispatch a hotter site. OSR always goes first.
        let request = match (&mut self.entries, request.operation) {
            (Some(entries), None) => entries.choose(
                Instant::now(),
                Duration::from_micros(bg.service.load(Ordering::Relaxed)),
            )?,
            (None, None) if name.starts_with("EGCL-") => self.internal.choose(Instant::now())?,
            _ => request,
        };
        let job = if request.operation.is_some() {
            Request::Osr(request)
        } else {
            Request::Linked(request.definition, request.revision, Vec::new())
        };
        bg.sender.as_ref()?.send(job).ok()?;
        bg.live = Some(request);
        None
    }
}

impl LiveWorker for ResidentTiering {
    fn restoring(&self) -> bool {
        self.background.as_ref().is_some_and(|bg| {
            bg.wake.is_none()
                && !bg.restored.load(Ordering::Acquire)
                && bg.thread.as_ref().is_some_and(|thread| !thread.is_finished())
        })
    }

    fn check(&mut self, request: LiveRequest, name: &str) -> Option<Vec<u8>> {
        self.checkpoint(request, name, 0, 0)
    }

    fn check_sized_entry(
        &mut self,
        request: LiveRequest,
        name: &str,
        heat: u32,
        bytes: usize,
    ) -> Option<Vec<u8>> {
        self.checkpoint(request, name, heat, bytes)
    }

    fn published(&mut self, candidate: usize, definition: u32, revision: u32, heat: u64) {
        if let Some(bg) = self.background.as_mut() {
            bg.guarded.push((candidate, definition, revision, heat));
        }
    }

    fn admitted(&mut self, request: LiveRequest, name: &str) {
        if let Some(op) = request.operation {
            eprintln!(
                "OSR\t{}\t{}\t{op}\t{name:?}",
                request.definition, request.revision
            );
        } else {
            eprintln!(
                "T2\t{}\t{}\tlive-entry\t{name:?}",
                request.definition, request.revision
            );
        }
    }
}

impl ResidentTiering {
    fn take_live(&mut self, request: LiveRequest, name: &str, result: Response) -> Option<Vec<u8>> {
        self.attempted.insert(request.definition);
        match result {
            Ok(bytes) => Some(bytes),
            Err(reason) => {
                let kind = if request.operation.is_some() {
                    "OSR"
                } else {
                    "T2"
                };
                eprintln!("{kind}-declined\t{name:?}\t{reason}");
                None
            }
        }
    }

    pub(super) fn prepare_session(&self) -> bool {
        self.live() && self.background.as_ref().is_some_and(|bg| bg.wake.is_some())
    }

    pub(super) fn live(&self) -> bool {
        self.adaptive.is_some()
    }

    pub(super) fn new(names: &[String], background: bool, adaptive: bool) -> Result<Self, String> {
        Ok(Self {
            compiler: compiler_slot(names)?,
            internal: Default::default(),
            entries: if adaptive && let Some(path) = std::env::var_os("EGCL_ENTRY_PROFILE") {
                let text =
                    fs::read_to_string(path).map_err(|e| format!("EGCL_ENTRY_PROFILE: {e}"))?;
                Some(entry_cost::Entries::read(&text)?)
            } else {
                None
            },
            adaptive: adaptive.then(|| Policy::new(std::time::Instant::now())),
            // The worker spawned at launch is this one. Starting another
            // would restore the image a second time.
            background: match background {
                true => match PRESTARTED.lock().ok().and_then(|mut slot| slot.take()) {
                    Some(early) => Some(early),
                    None => Some(Background::start()?),
                },
                false => None,
            },
            attempted: Default::default(),
            helper_input: names.iter().position(|n| n == "EGCL.XC::HELPER-T2-INPUT"),
            attempted_helpers: Default::default(),
        })
    }

    pub(super) fn promote(&mut self, w: &mut Window, names: &[String]) {
        self.internal.clear();
        if let Some(entries) = &mut self.entries {
            entries.clear();
        }
        let busy = self
            .background
            .as_mut()
            .is_some_and(|bg| bg.busy(w, names, true));
        if let (Some(policy), Some(bg)) = (&mut self.adaptive, &mut self.background) {
            let saved = w.tiering_counts().filter_map(|(site, heat)| {
                let slot = (site.definition as usize).checked_sub(1)?;
                let name = names.get(slot)?.as_str();
                (!self.attempted.contains(&site.definition) && eligible_saved(name, heat, true))
                    .then_some((Origin::Saved, site, heat, name))
            });
            let helpers = w.named_helper_counts().filter_map(|(site, heat, name)| {
                let key = helper_attempt(w, site.definition);
                (self.helper_input.is_some() && !self.attempted_helpers.contains(&key))
                    .then_some((key.1, site, heat, name))
            });
            if let Some(choice) =
                policy.choose(std::time::Instant::now(), busy, saved.chain(helpers), |c| {
                    c.origin != Origin::Saved || !w.awaiting_arithmetic_samples(c.site, c.heat, 256)
                })
            {
                let site = choice.site;
                let name = choice.name.to_owned();
                let result = match choice.origin {
                    Origin::Helper | Origin::SelectiveHelper | Origin::GenericHelper => {
                        self.attempted_helpers
                            .insert(helper_attempt(w, site.definition));
                        bg.submit_helper(
                            w,
                            self.helper_input.unwrap(),
                            site,
                            choice.heat,
                            choice.trigger,
                            name.clone(),
                        )
                    }
                    Origin::Saved => {
                        self.attempted.insert(site.definition);
                        bg.submit(w, site.definition as usize - 1, choice.trigger, choice.heat)
                    }
                };
                if let Err(reason) = result {
                    eprintln!("T2-declined\t{name:?}\t{reason}");
                }
            }
            return;
        }
        if busy {
            return;
        }
        if let (Some(bg), Some(input)) = (&mut self.background, self.helper_input)
            && let Some((site, heat, name)) = w
                .hot_helpers()
                .into_iter()
                .filter(|(s, _, _)| {
                    !self
                        .attempted_helpers
                        .contains(&helper_attempt(w, s.definition))
                })
                .max_by_key(|(_, heat, _)| *heat)
        {
            self.attempted_helpers
                .insert(helper_attempt(w, site.definition));
            let trigger = if site.kind == egcl_runtime::abi::PROFILE_ENTRY {
                "entry"
            } else {
                "backedge"
            };
            if let Err(reason) = bg.submit_helper(w, input, site, heat, trigger, name.clone()) {
                eprintln!("T2-declined\t{name:?}\t{reason}");
            }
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
            if !eligible_saved(name, heat, self.background.is_some())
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

#[allow(clippy::too_many_arguments)]
pub(super) fn save(
    w: &Window,
    name: &str,
    executable: bool,
    code: &[u8],
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    blobs: Option<&[&[u8]]>,
    compiler: u64,
    entry: usize,
    report: Option<String>,
) -> Result<(), String> {
    // SAVE-LISP-AND-DIE's :REPORT, or the variable for a save the caller
    // does not write, as ASDF's is.
    let report = report
        .map(std::ffi::OsString::from)
        .or_else(|| std::env::var_os("EGCL_IMAGE_REPORT").filter(|path| !path.is_empty()));
    let mut sizes = report.is_some().then(egcl_runtime::size::Report::default);
    let destination = Path::new(name);
    let temp = destination.with_file_name(format!(".egcl-{}.tmp", std::process::id()));
    if destination.file_name().is_none() || destination == temp {
        return Err("invalid destination".into());
    }
    let mut out = private_output(executable)
        .read(executable && cfg!(all(target_os = "linux", target_arch = "x86_64")))
        .open(&temp)
        .map_err(|e| e.to_string())?;
    let result = (|| -> io::Result<()> {
        // The runtime: on macOS unsigned, its header kept for the
        // signature fix-up below.
        #[cfg(target_os = "macos")]
        let mut header = Vec::new();
        let offset = if executable {
            let mut runtime = egcl_runtime::executable_file()?;
            let len =
                Window::application_offset(&mut runtime)?.unwrap_or(runtime.metadata()?.len());
            runtime.rewind()?;
            #[cfg(not(target_os = "macos"))]
            let copied = io::copy(&mut runtime.take(len), &mut out)?;
            #[cfg(target_os = "macos")]
            let copied = {
                let mut base = Vec::new();
                runtime.take(len).read_to_end(&mut base)?;
                egcl_runtime::macho::unsigned_base(&mut base).map_err(io::Error::other)?;
                out.write_all(&base)?;
                base.truncate(egcl_runtime::macho::commands_size(&base).unwrap());
                header = base;
                out.stream_position()?
            };
            copied
        } else {
            0
        };
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let prepared = executable && std::env::var_os("EGCL_SAVE_REPL").is_none()
            && std::env::var_os("EGCL_SAVE_LANGUAGE").is_none();
        let magic = MAGIC;
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let packed = if prepared && let Some(blobs) = blobs {
            w.pack_compiler(code, blobs, offset as usize + 40).map_err(io::Error::other)?
        } else { None };
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let (code, magic) = packed.as_deref().map_or((code, magic), |bytes| (bytes, PACKED));
        out.write_all(magic)?;
        for word in [
            compiler,
            entry as u64,
            code.len() as u64,
            checksum(compiler, entry as u64, code),
        ] {
            out.write_all(&word.to_le_bytes())?;
        }
        out.write_all(code)?;
        let unit_end = out.stream_position()?;
        let aligned = unit_end.next_multiple_of(16);
        out.seek(SeekFrom::Start(aligned))?;
        #[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
        let prepared = false;
        let dump = match sizes.as_mut() {
            Some(sizes) => {
                sizes.section("runtime", "executable", offset as usize, None);
                sizes.section("runtime", "base system unit", (unit_end - offset) as usize, None);
                sizes.section("runtime", "alignment", (aligned - unit_end) as usize, None);
                w.dump_reporting(&mut out, prepared, sizes)
            }
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            None if prepared => w.dump_embedded_application(&mut out),
            None => w.dump_window(&mut out, &[]),
        };
        dump.map_err(io::Error::other)?;
        if let Some(sizes) = sizes.as_mut() {
            // Whatever a writer did not report still belongs to the file.
            let missing = out.stream_position()?.saturating_sub(sizes.accounted());
            sizes.section("unaccounted", "bytes no writer reported", missing as usize, None);
        }
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        if executable {
            // Verify the actual bytes of the private temporary file before
            // publication. No code from the new application is executed.
            use std::os::unix::fs::FileExt;
            let mut buf = vec![0; 65536];
            let mut pos = offset + 40;
            for bytes in code.chunks(buf.len()) {
                let chunk = &mut buf[..bytes.len()];
                out.read_exact_at(chunk, pos)?;
                if chunk != bytes {
                    return Err(io::Error::other("damaged application code"));
                }
                pos += bytes.len() as u64;
            }
            // SAFETY: the file is still exclusively owned by this writer.
            let end = out.stream_position()?;
            unsafe { egcl_runtime::heap::ConsSpace::check_saved_heap(&out, aligned, end) }
                .map_err(io::Error::other)?;
        }
        if executable {
            out.write_all(&offset.to_le_bytes())?;
            // The build marks the bundled REPL, which accepts runtime
            // flags, before a macOS signature would forbid a later patch.
            let footer = if std::env::var_os("EGCL_SAVE_REPL").is_some() {
                b"EGCLREP1"
            } else if std::env::var_os("EGCL_SAVE_LANGUAGE").is_some() {
                b"EGCLLNG1"
            } else {
                b"EGCLAPP1"
            };
            out.write_all(footer)?;
            if let Some(sizes) = sizes.as_mut() {
                sizes.section("runtime", "application footer", 16, None);
            }
        }
        #[cfg(target_os = "macos")]
        if executable {
            let total = out.stream_position()?;
            egcl_runtime::macho::cover(&mut header, total).map_err(io::Error::other)?;
            out.seek(SeekFrom::Start(0))?;
            out.write_all(&header)?;
        }
        out.sync_all()?;
        drop(out);
        #[cfg(target_os = "macos")]
        if executable {
            sign(&temp)?;
        }
        // Never truncate a mapped image, even on a failed save. A rename
        // replaces an existing file, as SBCL's save does, while processes
        // that mapped the old one keep its inode.
        fs::rename(&temp, destination)
    })();
    let _ = fs::remove_file(temp);
    result.map_err(|e| format!("{name}: {e}"))?;
    if let (Some(path), Some(sizes)) = (report, sizes) {
        // The image is complete. A report that cannot be written is
        // still an error, so a build that asked for one does not pass.
        let total = fs::metadata(destination).map_err(|e| format!("{name}: {e}"))?.len();
        fs::write(&path, sizes.render(name, total))
            .map_err(|e| format!("{}: {e}", Path::new(&path).display()))?;
    }
    Ok(())
}

/// The hardened runtime with JIT memory, and libraries that other teams
/// or ad-hoc signatures signed, since EGCL-FFI loads the user's own.
#[cfg(target_os = "macos")]
const ENTITLEMENTS: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.cs.allow-jit</key>
    <true/>
    <key>com.apple.security.cs.disable-library-validation</key>
    <true/>
</dict>
</plist>
"#;

/// Sign a saved executable: ad hoc, or with EGCL_CODESIGN_IDENTITY, such
/// as a Developer ID for notarization.
#[cfg(target_os = "macos")]
fn sign(path: &Path) -> io::Result<()> {
    let identity = std::env::var("EGCL_CODESIGN_IDENTITY").unwrap_or_else(|_| "-".into());
    let entitlements = path.with_extension("entitlements");
    fs::write(&entitlements, ENTITLEMENTS)?;
    let output = std::process::Command::new("/usr/bin/codesign")
        .args(["--force", "--sign", &identity, "--options", "runtime", "--entitlements"])
        .arg(&entitlements)
        .arg(path)
        .output();
    let _ = fs::remove_file(&entitlements);
    let output = output?;
    if !output.status.success() {
        return Err(io::Error::other(format!(
            "codesign: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        )));
    }
    Ok(())
}

pub(super) struct Restore {
    pub(super) repl: bool,
    pub(super) worker: Option<Worker>,
    pub(super) file: File,
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    pub(super) packed: Option<(usize, egcl_runtime::code::Executable)>,
    pub(super) compiler: u64,
    entry: usize,
    pub(super) embedded_app: bool,
    end: u64,
}

impl Restore {
    pub(super) fn restore(&mut self, w: &mut Window, count: usize) -> Result<usize, String> {
        if self.entry >= count {
            return Err("invalid saved entry".into());
        }
        // SAFETY: The CLI accepts trusted build-local images only. The
        // original unit has just been linked in a fresh window.
        let extra = unsafe {
            if self.embedded_app {
                w.restore_embedded_application(&mut self.file)
            } else {
                w.restore_window(&mut self.file)
            }
        }?;
        if !extra.is_empty() || self.file.stream_position().map_err(|e| e.to_string())? != self.end
        {
            return Err("trailing application data".into());
        }
        Ok(self.entry)
    }
}

static PRESTARTED: std::sync::Mutex<Option<Background>> = std::sync::Mutex::new(None);

pub(super) fn start(file: File, offset: u64, repl: bool) -> Completion {
    // A language executable restores the T2 worker beside the main image,
    // so the first hot procedure finds it ready. It costs one more image
    // restore of processor time and memory on every launch.
    // EGCL_WORKER_START=lazy waits for the first hot body instead, and
    // =eager asks for the early start in the Lisp REPL too.
    // ppc64le has T1 only. Its image holds no T2 compiler for a worker to
    // restore, and the worker would only report that.
    let early = !cfg!(target_arch = "powerpc64")
        && match std::env::var("EGCL_WORKER_START").as_deref() {
            Ok("eager") => true,
            Err(std::env::VarError::NotPresent) => egcl_runtime::executable_file()
                .ok()
                .and_then(|mut file| Window::image_footer(&mut file).ok().flatten())
                .is_some_and(|(_, kind)| kind == ImageKind::Language),
            _ => false,
        };
    if repl && early
        && let Ok(mut slot) = PRESTARTED.lock()
    {
        *slot = Background::start().ok();
    }
    load(file, offset, repl, None)
}

fn load(mut file: File, offset: u64, repl: bool, worker: Option<Worker>) -> Completion {
    // Only the embedded unit belongs to the running ELF. External --image
    // files still use a private copy for verification and linking.
    let executable = (offset != 0).then(Window::executable_bytes).flatten();
    let read = (|| -> io::Result<_> {
        // An embedded image ends at its footer, which a macOS signature follows.
        let end = if offset == 0 {
            file.metadata()?.len()
        } else {
            Window::payload_end(&mut file)?.saturating_sub(16)
        };
        file.seek(SeekFrom::Start(offset))?;
        let mut header = [0; 40];
        file.read_exact(&mut header)?;
        let word = |i: usize| u64::from_le_bytes(header[i..i + 8].try_into().unwrap());
        let (compiler, entry, len) = (word(8), word(16), word(24));
        let start = file.stream_position()?;
        let valid = &header[..8] == MAGIC;
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let packed = (&header[..8] == PACKED && offset != 0 && !repl
            && worker.is_none() && executable.is_some()).then_some(start as usize);
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        let valid = valid || packed.is_some();
        let limit = start
            .checked_add(len)
            .filter(|&limit| valid && limit <= end)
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
        // Only the running application's own image can rely on save-time
        // checks. Keep external images, language workers and REPLs strict.
        let embedded_app = cfg!(all(target_os = "linux", target_arch = "x86_64"))
            && offset != 0 && !repl && worker.is_none() && executable.is_some()
            && std::env::var_os("EGCL_VERIFY_IMAGE").is_none();
        if !embedded_app && checksum(compiler, entry, &code) != word(32) {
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
                embedded_app,
                #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                packed: packed.zip(executable.clone()),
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
