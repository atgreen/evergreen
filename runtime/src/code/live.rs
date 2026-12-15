// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Live promotion and OSR while a managed invocation owns the main window's registry.
//! Only its unused suffix is writable. Keep the new frame map separate
//! until the adapter returns and the registry can grow again.
use super::*;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LiveRequest {
    pub definition: u32,
    pub revision: u32,
    pub operation: Option<u32>,
    pub epoch: u64,
}

pub trait LiveWorker {
    fn check(&mut self, request: LiveRequest, name: &str) -> Option<Vec<u8>>;
    fn admitted(&mut self, request: LiveRequest, name: &str);
    fn published(&mut self, candidate: usize, definition: u32, revision: u32, heat: u64);
}

pub(super) struct Live<'a> {
    pub worker: &'a mut dyn LiveWorker,
    pub base: NonNull<u8>,
    pub start: usize,
    pub symbols: usize,
    pub strings: usize,
    pub capacity: usize,
    pub literals: usize,
    pub seen_entries: std::collections::BTreeSet<usize>,
    pub installed: Vec<(Body, u64)>,
}

impl Live<'_> {
    fn has_osr(&self) -> bool {
        self.installed
            .last()
            .is_some_and(|(b, _)| !b.metadata.osr_entries.is_empty())
    }

    pub fn ranges(&self) -> impl Iterator<Item = crate::walk::CodeRange<'_>> + Clone {
        self.installed.iter().map(|(b, _)| crate::walk::CodeRange {
            start: self.base.as_ptr().addr() + b.start,
            metadata: &b.metadata,
        })
    }

    // OSR uses only ordinary T1 pool references. Never install a
    // speculative dependency without the normal owner's ticket checks.
    fn link(
        &mut self,
        obj: Verified<'_>,
        bindings: &[AtomicUsize],
        baseline: &Body,
        name: &str,
        epoch: u64,
    ) -> Result<(), LoadError> {
        let id = baseline.metadata.definition as usize - 1;
        let start = self.start;
        let size = obj.text.len().next_multiple_of(PAGE);
        if size > WINDOW - start {
            return Err(LoadError::Memory);
        }
        let mut text = obj.text.to_vec();
        let slots = bindings.len();
        for (pos, dest) in obj.patches {
            let target = match dest {
                Destination::Local(n) => start + n as usize,
                Destination::Slot(n)
                    if bindings
                        .get(n as usize)
                        .is_some_and(|v| v.load(Ordering::Acquire) != 0) =>
                {
                    n as usize * 8
                }
                Destination::Symbol(n) if (n as usize) < self.symbols => (slots + n as usize) * 8,
                Destination::String(n) if (n as usize) < self.strings => {
                    (slots + self.symbols + n as usize) * 8
                }
                Destination::Literal(n) if (n as usize) < self.literals => {
                    (slots + self.symbols + self.capacity + n as usize) * 8
                }
                Destination::Resume(operation, Phase::Before, Some(bytes)) => {
                    if bytes != baseline.metadata.frame.tagged_end {
                        return Err(LoadError::Resume);
                    }
                    let resume = baseline
                        .metadata
                        .resumes
                        .iter()
                        .find(|r| r.operation == operation && r.phase == Phase::Before)
                        .ok_or(LoadError::Resume)?;
                    baseline.start + resume.pc as usize
                }
                _ => return Err(LoadError::Fixup),
            };
            let p = pos as usize;
            let end = (p + 8).min(text.len());
            relative_field(start + p, target, &mut text[p..end])?;
        }
        // SAFETY: this is the page-aligned unused suffix of the pinned
        // window. No other primary-window installation can run in enter.
        let dest = unsafe { self.base.as_ptr().add(start) };
        unsafe {
            if mprotect(dest.cast(), size, RW) != 0 {
                return Err(LoadError::Memory);
            }
            dest.copy_from_nonoverlapping(text.as_ptr(), text.len());
            #[cfg(target_arch = "aarch64")]
            super::arm64::sync_text(dest, dest.add(text.len()));
            #[cfg(target_arch = "powerpc64")]
            super::egcl_sync_text(dest, dest.add(text.len()));
            if mprotect(dest.cast(), size, RX) != 0 {
                mprotect(dest.cast(), size, NONE);
                return Err(LoadError::Memory);
            }
        }
        let m = obj.metadata;
        self.start += size;
        let tier = if m.osr_entries.is_empty() {
            "T2"
        } else {
            "OSR"
        };
        self.installed.push((
            Body {
                name: Some(name.to_owned()),
                counter: None,
                start,
                len: text.len(),
                version: publication::Version::new(Some(id), Vec::new()),
                precompiled_t2: false,
                specialized: true,
                osr_baseline: Some(id),
                revocation: None,
                callable: Box::new(Callable {
                    header: header(CALLABLE_LAYOUT, 4).unwrap(),
                    entry: AtomicUsize::new(dest.addr()),
                    environment: 0,
                    version: (u64::from(m.definition) << 32) | u64::from(m.revision),
                }),
                metadata: m,
            },
            epoch,
        ));
        // Perf derives the PC range from the slice, so pass the sealed
        // mapping, never the temporary relocation buffer.
        // SAFETY: dest contains text.len() initialized, readable RX bytes.
        perf::publish(tier, name, unsafe {
            std::slice::from_raw_parts(dest, text.len())
        });
        Ok(())
    }
}

// A sampled entry is a non-collecting callback. It may originate in a
// helper with an overlapping definition number, so match the pinned
// counter address as well as the definition and binding.
pub(super) fn entry(ctx: &mut PollContext<'_>, counter: usize, definition: usize) -> Option<()> {
    let live = ctx.live.as_mut()?;
    if live.has_osr() {
        return None;
    }
    let id = definition.checked_sub(1)?;
    let body = ctx.bodies.get(id)?;
    let meta = &body.metadata;
    let name = body.name.as_deref()?;
    // Bound the suffix per invocation. Frequent internal lookups must
    // not consume the whole budget before application code runs.
    if live.installed.len() >= 16 || (live.installed.len() >= 8 && name.starts_with("EGCL-")) {
        return None;
    }
    let base = live.base.as_ptr().addr();
    let epoch = ctx.epochs.get(id)?.get();
    if body.specialized
        || meta.definition as usize != definition
        || body.counter?.as_ptr().addr() != counter
        || meta.rest_start.is_some()
        || meta.arity.start() != meta.arity.end()
        || epoch == u64::MAX
        || !body.version.available()
        || ctx.bindings.get(id)?.load(Ordering::Acquire)
            != (std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize)
        || body.callable.entry.load(Ordering::Acquire) != base + body.start
        || live.seen_entries.insert(id)
    {
        return None;
    }
    let request = LiveRequest {
        definition: meta.definition,
        revision: meta.revision,
        operation: None,
        epoch,
    };
    let bytes = live.worker.check(request, name)?;
    let entry = base + live.start;
    let result = crate::object::verify(&bytes).and_then(|obj| {
        let m = &obj.metadata;
        if obj.target != Target::LinuxX64
            || m.definition != meta.definition
            || m.revision != meta.revision
            || m.arity != meta.arity
            || m.rest_start != meta.rest_start
            || !m.osr_entries.is_empty()
            || obj
                .patches
                .iter()
                .any(|(_, d)| matches!(d, Destination::Resume(..)))
        {
            return Err(LoadError::Resume);
        }
        live.link(obj, ctx.bindings, body, name, epoch)
    });
    if let Err(error) = result {
        eprintln!("T2-declined\t{name:?}\t{error:?}");
        return None;
    }
    // No dependency or speculative exit. The live range is already
    // registered and remains visible until the adapter adopts it.
    body.version.advance();
    body.callable.entry.store(entry, Ordering::Release);
    live.worker.admitted(request, name);
    events::record("promotion", ctx.bodies.len() + live.installed.len() - 1);
    Some(())
}

pub(super) fn admit(ctx: &mut PollContext<'_>, fp: usize, pc: usize) -> Option<usize> {
    let live = ctx.live.as_mut()?;
    if live.has_osr() {
        return None;
    }
    let base = live.base.as_ptr().addr();
    let relative = pc.checked_sub(base)?;
    let id = ctx
        .bodies
        .partition_point(|b| b.start < relative)
        .checked_sub(1)?;
    let body = &ctx.bodies[id];
    let meta = &body.metadata;
    let name = body.name.as_deref()?;
    if body.specialized
        || relative >= body.start + body.len
        || meta.definition as usize != id + 1
        || meta.rest_start.is_some()
        || meta.arity.start() != meta.arity.end()
        || ctx.bindings.get(id)?.load(Ordering::Acquire)
            != (std::ptr::from_ref(&*body.callable).addr() | CALLABLE_TAG as usize)
        || body.callable.entry.load(Ordering::Acquire) != base + body.start
    {
        return None;
    }
    let source = meta
        .osr_sources
        .iter()
        .find(|s| s.depth == 0 && body.start + s.pc as usize + 31 == relative)?;
    let request = LiveRequest {
        definition: meta.definition,
        revision: meta.revision,
        operation: Some(source.operation),
        epoch: ctx.epochs.get(id)?.get(),
    };
    if request.epoch == u64::MAX {
        return None;
    }
    let bytes = live.worker.check(request, name)?;
    let obj = crate::object::verify(&bytes).ok()?;
    let m = &obj.metadata;
    if obj.target != Target::LinuxX64
        || m.definition != meta.definition
        || m.revision != meta.revision
        || m.arity != meta.arity
        || m.rest_start != meta.rest_start
        || !recovery::import_fits(fp, m.frame.size)
    {
        return None;
    }
    let entry = m.osr_entries.iter().find(|e| {
        e.operation == source.operation && e.depth == source.depth && e.homes == source.homes
    })?;
    let landing = base + live.start + entry.pc as usize;
    if let Err(error) = live.link(obj, ctx.bindings, body, name, request.epoch) {
        eprintln!("OSR-declined\t{name:?}\t{error:?}");
        return None;
    }
    live.worker.admitted(request, name);
    events::record("osr", id);
    Some(landing)
}
