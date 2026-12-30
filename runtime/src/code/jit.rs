// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! GDB JIT v1. The code window owns the registrations, including the
//! symfiles GDB reads when attaching to an already running process.

mod elf;
mod frame;

use std::collections::BTreeMap;
use std::ptr::{NonNull, null_mut};
use std::sync::{
    Mutex, OnceLock,
    atomic::{AtomicU64, Ordering},
};
use std::time::Instant;

use super::Window;

#[repr(C)]
struct Entry {
    next: *mut Entry,
    prev: *mut Entry,
    addr: *const u8,
    size: u64,
    _bytes: Box<[u8]>,
}

#[repr(C)]
struct Descriptor {
    version: u32,
    action: u32,
    relevant: *mut Entry,
    first: *mut Entry,
}

static LOCK: Mutex<()> = Mutex::new(());
#[unsafe(no_mangle)]
static mut __jit_debug_descriptor: Descriptor = Descriptor {
    version: 1,
    action: 0,
    relevant: null_mut(),
    first: null_mut(),
};

#[unsafe(no_mangle)]
#[inline(never)]
pub extern "C" fn __jit_debug_register_code() {
    // Keep this leaf free of global references. On ELFv2 PowerPC a TOC
    // setup would let local calls skip GDB's breakpoint at the entry.
    std::hint::black_box(());
}

fn notify() {
    // Make the stores observable even with LTO and no in-process reader.
    std::hint::black_box(&raw mut __jit_debug_descriptor);
    __jit_debug_register_code();
}

struct Registration(NonNull<Entry>);

impl Registration {
    fn new(bytes: Box<[u8]>) -> Self {
        let entry = Box::into_raw(Box::new(Entry {
            next: null_mut(),
            prev: null_mut(),
            addr: bytes.as_ptr(),
            size: bytes.len() as u64,
            _bytes: bytes,
        }));
        let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
        // Only the lock holder touches links or the descriptor. Each
        // published node stays at its original address until unlinked.
        unsafe {
            let d = &raw mut __jit_debug_descriptor;
            (*entry).next = (*d).first;
            if !(*d).first.is_null() {
                (*(*d).first).prev = entry;
            }
            (*d).first = entry;
            (*d).action = 1;
            (*d).relevant = entry;
            notify();
            Self(NonNull::new_unchecked(entry))
        }
    }
}

impl Drop for Registration {
    fn drop(&mut self) {
        let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
        // Unlink before notifying. Both the node and its ELF must survive
        // the unregister breakpoint, even for the last entry in the list.
        unsafe {
            let d = &raw mut __jit_debug_descriptor;
            let entry = self.0.as_ptr();
            let (prev, next) = ((*entry).prev, (*entry).next);
            if prev.is_null() {
                (*d).first = next;
            } else {
                (*prev).next = next;
            }
            if !next.is_null() {
                (*next).prev = prev;
            }
            (*d).action = 2;
            (*d).relevant = entry;
            notify();
            (*d).relevant = null_mut();
            (*d).action = 0;
            drop(Box::from_raw(entry));
        }
    }
}

fn mode() -> u8 {
    static MODE: OnceLock<u8> = OnceLock::new();
    *MODE.get_or_init(|| match std::env::var("EGCL_GDB_JIT").as_deref() {
        Ok("1") => 1,
        Ok("trace") => 2,
        _ => 0,
    })
}

pub(super) fn enabled() -> bool {
    mode() != 0
}

#[derive(Default)]
pub(super) struct Source {
    pub file: String,
    pub args: Vec<String>,
    // Operation, line, column. Scope endpoints are operation IDs too.
    pub lines: Vec<(u32, u32, u32)>,
    pub locals: Vec<(String, u32, u32, u32)>,
}

struct Unit {
    end: usize,
    generation: u64,
    _registration: Registration,
}

#[derive(Default)]
pub(super) struct Registry {
    installed: usize,
    units: BTreeMap<usize, Unit>,
    sources: BTreeMap<usize, Source>,
    names: BTreeMap<usize, String>,
}

static NEXT: AtomicU64 = AtomicU64::new(1);

impl Registry {
    #[cfg(test)]
    pub(super) fn registered(&self, id: usize) -> bool {
        self.units.range(..=id).next_back().is_some_and(|(_, u)| id < u.end)
    }

    pub(super) fn retire(&mut self, id: usize) {
        self.sources.remove(&id);
        self.names.remove(&id);
        self.units.remove(&id);
    }
}

fn component(value: &str) -> String {
    if !value.is_empty()
        && value
            .chars()
            .all(|c| c.is_alphanumeric() || "-+*/<>=!?_$%&~^".contains(c))
    {
        value.to_owned()
    } else {
        format!(
            "|{}|",
            value
                .replace('\\', "\\\\")
                .replace('|', "\\|")
                .replace('\0', "\\0")
        )
    }
}

impl Window {
    // %NATIVE-BODY accepts a three-element identity from %PUBLISH-FUNCTION
    // or a four-element source record from the resident compiler. Copy all
    // strings before returning to Lisp. The GC never visits this registry.
    pub(super) fn debug_query(
        &mut self,
        id: usize,
        heap: &super::ConsSpace,
        query: usize,
        text: impl Fn(usize) -> Option<String>,
    ) -> Option<()> {
        fn number(v: usize) -> Option<u32> {
            if v & 1 != 0 {
                return None;
            }
            u32::try_from(v >> 1).ok()
        }
        let mut fields = heap.objects.vector_elements(query)?;
        match fields.len() {
            3 => {
                let p = text(fields.next()?)?;
                let s = text(fields.next()?)?;
                let writer = fields.next()? != heap.nil();
                let n = format!("{}::{}", component(&p), component(&s));
                let display = if writer { format!("(SETF {n})") } else { n };
                // Keep the ordinary reflection and profiling names unchanged.
                self.name_body(
                    id,
                    &format!("{}{p}::{s}", if writer { "SETF-" } else { "" }),
                    false,
                );
                self.refresh_debug(id, None, Some(display));
            }
            4 => {
                let file = text(fields.next()?)?;
                if file.contains('\0') {
                    return None;
                }
                let mut source = Source {
                    file,
                    ..Default::default()
                };
                for arg in heap.objects.vector_elements(fields.next()?)? {
                    source.args.push(component(&text(arg)?));
                }
                for row in heap.objects.vector_elements(fields.next()?)? {
                    let mut r = heap.objects.vector_elements(row)?;
                    source
                        .lines
                        .push((number(r.next()?)?, number(r.next()?)?, number(r.next()?)?));
                }
                for row in heap.objects.vector_elements(fields.next()?)? {
                    let mut r = heap.objects.vector_elements(row)?;
                    source.locals.push((
                        component(&text(r.next()?)?),
                        number(r.next()?)?,
                        number(r.next()?)?,
                        number(r.next()?)?,
                    ));
                }
                self.refresh_debug(id, Some(source), None);
            }
            _ => return None,
        }
        Some(())
    }

    pub(super) fn register_replacement(&mut self, id: usize) {
        if enabled() {
            self.register_unit(id, id + 1, NEXT.fetch_add(1, Ordering::Relaxed));
        }
    }

    pub(super) fn register_code(&mut self) {
        let start = self.jit.installed;
        let end = self.bodies.len();
        if enabled() && start < end {
            let generation = NEXT.fetch_add((end - start) as u64, Ordering::Relaxed);
            if self.pages.allocations.is_empty() {
                self.register_unit(start, end, generation);
            } else {
                // Independently retired helpers need independent symfiles.
                for id in start..end {
                    self.register_unit(id, id + 1, generation + (id - start) as u64);
                }
            }
            self.jit.installed = end;
        }
    }

    fn register_unit(&mut self, start: usize, end: usize, generation: u64) {
        let now = Instant::now();
        let mut output = elf::Object::default();
        for id in start..end {
            let body = &self.bodies[id];
            if body.len == 0 || body.specialized || body.precompiled_t2 {
                continue;
            }
            let linkage = format!(
                "eg2_d{}_t1_v{}",
                generation + (id - start) as u64,
                body.metadata.revision
            );
            let name = self
                .jit
                .names
                .get(&id)
                .or(body.name.as_ref())
                .or(self.perf_labels.get(&id));
            output.function(
                self.text(id).unwrap(),
                &linkage,
                name.map(String::as_str),
                &body.metadata,
                self.jit.sources.get(&id),
            );
        }
        let Some(bytes) = output.finish() else { return };
        let size = bytes.len();
        let ready = Instant::now();
        self.jit.units.remove(&start);
        let registration = Registration::new(bytes);
        self.jit.units.insert(
            start,
            Unit {
                end,
                generation,
                _registration: registration,
            },
        );
        if mode() == 2 {
            eprintln!(
                "GDB JIT: {} bodies, {} bytes, generate {:?}, register {:?}",
                end - start,
                size,
                ready - now,
                ready.elapsed()
            );
        }
    }

    pub(super) fn refresh_debug(
        &mut self,
        id: usize,
        source: Option<Source>,
        name: Option<String>,
    ) {
        if !enabled() {
            return;
        }
        if let Some(s) = source {
            self.jit.sources.insert(id, s);
        }
        if let Some(n) = name {
            self.jit.names.insert(id, n);
        }
        if let Some((&start, unit)) = self.jit.units.range(..=id).next_back()
            && id < unit.end
        {
            self.register_unit(start, unit.end, unit.generation);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entries() -> Vec<*mut Entry> {
        let _guard = LOCK.lock().unwrap();
        let mut result = Vec::new();
        unsafe {
            let mut node = __jit_debug_descriptor.first;
            let mut prev = null_mut();
            while !node.is_null() {
                assert_eq!((*node).prev, prev);
                assert_eq!((*node).size as usize, (*node)._bytes.as_ref().len());
                result.push(node);
                prev = node;
                node = (*node).next;
            }
        }
        result
    }

    #[test]
    fn unlink_middle_and_head() {
        let a = Registration::new(Box::new([1]));
        let b = Registration::new(Box::new([2]));
        let c = Registration::new(Box::new([3]));
        let old = b.0.as_ptr();
        assert!(entries().contains(&old));
        drop(b);
        let list = entries();
        assert!(!list.contains(&old));
        assert!(list.contains(&a.0.as_ptr()));
        assert!(list.contains(&c.0.as_ptr()));
        drop(c);
        assert!(entries().contains(&a.0.as_ptr()));
        assert_eq!(component("a:|b"), r"|a:\|b|");
    }

    // tests/targets/jit.sh supplies a real object from each T1 emitter.
    #[test]
    #[ignore = "requires tests/targets/jit.sh"]
    fn installed_object() {
        let path = std::env::var("EGCL_JIT_OBJECT").unwrap();
        let bytes = std::fs::read(&path).unwrap();
        let mut w = Window::reserve(2).unwrap();
        let id = w.install(crate::object::verify(&bytes).unwrap()).unwrap();
        w.name_body(id, "MY-PKG::PROBE", false);
        w.refresh_debug(
            id,
            Some(Source {
                file: "jit-probe.lisp".into(),
                args: vec!["X".into()],
                lines: vec![(1, 2, 3), (2, 3, 5)],
                locals: vec![("Y".into(), 1, 2, 3)],
            }),
            None,
        );
        assert_eq!(unsafe { w.invoke(id, &[42]) }.unwrap()[1], 42);
        let node = w.jit.units[&id]._registration.0.as_ptr();
        assert_eq!(entries(), [node]);
        unsafe {
            std::fs::write(format!("{path}.elf"), &(*node)._bytes).unwrap();
        }
        let mut other = Window::reserve(2).unwrap();
        let next = other
            .install(crate::object::verify(&bytes).unwrap())
            .unwrap();
        other.name_body(next, "MY-PKG::PROBE", false);
        assert_eq!(unsafe { other.invoke(next, &[40]) }.unwrap()[1], 40);
        assert_eq!(entries().len(), 2);
        drop(w);
        assert!(!entries().contains(&node));
        drop(other);
        assert!(entries().is_empty());
    }
}
