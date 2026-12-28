// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Symbol metadata and private text primitives used by the Lisp printer.
#[cfg(target_family = "wasm")]
use crate::host as std;
use super::{Execution, PackedString, Window};
use std::collections::HashMap;

pub(super) fn symbol_text(
    heap: &super::ConsSpace,
    value: usize,
    escape: bool,
    string: impl Fn(usize) -> Option<String>,
) -> Option<String> {
    let [name, home] = heap.objects.symbol_fields(value)?;
    let name = string(name)?;
    if !escape {
        return Some(name);
    }
    let package = if home == heap.nil() {
        None
    } else {
        Some(string(home)?)
    };
    Some(qualified(package.as_deref(), &name))
}

fn qualified(home: Option<&str>, name: &str) -> String {
    match home {
        None => format!("#:{name}"),
        Some("COMMON-LISP" | "COMMON-LISP-USER") => name.to_owned(),
        Some("KEYWORD") => format!(":{name}"),
        Some(package) => format!("{package}::{name}"),
    }
}

impl TextState {
    pub(super) fn change_home(&mut self, symbol: usize, package: Option<&str>) -> Option<()> {
        let (text, offset) = self.symbols.get_mut(&symbol)?;
        let bare = &text[*offset..];
        let updated = qualified(package, bare);
        *offset = updated.len() - bare.len();
        *text = updated;
        Some(())
    }
}

#[derive(Default)]
pub(super) struct TextState {
    symbols: HashMap<usize, (String, usize)>,
    parses: usize,
    failed_control: Option<String>,
}

impl Window {
    pub fn install_symbol_names(&mut self, names: &[String], bare_names: &[&str]) {
        self.text_state.symbols = names
            .iter()
            .zip(bare_names)
            .enumerate()
            .filter_map(|(i, (name, bare))| {
                Some((
                    self.symbol(i)?,
                    (name.clone(), name.strip_suffix(*bare)?.len()),
                ))
            })
            .collect();
    }

    pub fn pinned_symbol_text(&self, symbol: usize) -> Option<&str> {
        self.text_state
            .symbols
            .get(&symbol)
            .map(|(name, _)| name.as_str())
    }

    pub fn failed_format_control(&self) -> Option<&str> {
        self.text_state.failed_control.as_deref()
    }

    pub fn format_parses(&self) -> usize {
        self.text_state.parses
    }
}

// SAFETY: The emitter passes the active execution and a nonempty, aligned
// stack slice of live tagged words. The single mutator owns the arenas
// throughout the call. No argument pointer survives the return.
lisp_entry! {
pub(super) unsafe fn text_op(
    exec: *mut Execution,
    index: usize,
    argv: *const usize,
    count: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let state = unsafe { &mut *exec.text_state.cast::<TextState>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
    let argv = unsafe { std::slice::from_raw_parts(argv, count) };
    heap.advance(exec.cons_next);
    let objects = &heap.objects;
    let string = |value| {
        objects.text(value).or_else(|| {
            literals
                .iter()
                .find(|s| s.tagged() == value)
                .map(PackedString::text)
        })
    };
    // Private two-word form [fixnum zero, rendered text]. Lisp has
    // already run warning handlers, restarts and user report functions.
    if index == 0
        && let [0, value] = argv
    {
        use std::io::Write;
        if let Some(text) = string(*value)
            && std::io::stderr().lock().write_all(text.as_bytes()).is_ok()
        {
            return exec.nil;
        }
        exec.pending = 8;
        return 0;
    }
    let result = match (index, argv) {
        (1, [value, escape]) => {
            let escape = *escape != exec.nil;
            if *value == exec.nil {
                return super::allocation_result(exec, heap.objects.symbol_name("NIL"), heap.objects.due());
            } else if let Some((name, start)) = state.symbols.get(value) {
                let word = if escape {
                    heap.objects.string(name)
                } else {
                    heap.objects.symbol_name(&name[*start..])
                };
                return super::allocation_result(exec, word, heap.objects.due());
            } else if !escape {
                // MAKE-SYMBOL and INTERN already own a private name.
                // Return the traced string without a UTF-8 round trip.
                if let Some([name, _]) = heap.objects.symbol_fields(*value) {
                    return name;
                }
                None
            } else {
                symbol_text(heap, *value, true, string)
            }
        }
        (2, [_]) => {
            state.parses += 1;
            return exec.nil;
        }
        (3, [control]) => {
            state.failed_control = string(*control);
            None
        }
        _ => None,
    };
    if let Some(out) = result {
        let word = heap.objects.string(&out);
        super::allocation_result(exec, word, heap.objects.due())
    } else {
        exec.pending = 8;
        0
    }
}
}
