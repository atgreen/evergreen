//! String destination for the bootstrap FORMAT subset. The Rust helper
//! never polls or invokes Lisp. Allocation requests collection at the next mapped poll.
use super::{Execution, PackedString, Window, rational_parts};
use std::collections::HashMap;

pub enum FormatOp {
    Text(String),
    Aesthetic,
    Readable,
    Decimal,
    Hex,
}

#[derive(Default)]
pub(super) struct Formats {
    plans: Vec<Vec<FormatOp>>,
    symbols: HashMap<usize, String>,
    parses: usize,
}

impl Window {
    pub fn install_formats(&mut self, plans: Vec<Vec<FormatOp>>, names: &[String]) {
        self.formats.plans = plans;
        self.formats.symbols = names
            .iter()
            .enumerate()
            .filter_map(|(i, name)| Some((self.symbol(i)?, name.clone())))
            .collect();
    }

    pub fn format_parses(&self) -> usize {
        self.formats.parses
    }
}

fn parse(control: &str) -> Option<Vec<FormatOp>> {
    let mut chars = control.chars();
    let mut ops = Vec::new();
    let mut text = String::new();
    while let Some(ch) = chars.next() {
        if ch != '~' {
            text.push(ch);
            continue;
        }
        let op = match chars.next()?.to_ascii_uppercase() {
            '~' => {
                text.push('~');
                continue;
            }
            '%' => {
                text.push('\n');
                continue;
            }
            'A' => FormatOp::Aesthetic,
            'S' => FormatOp::Readable,
            'D' => FormatOp::Decimal,
            'X' => FormatOp::Hex,
            _ => return None,
        };
        if !text.is_empty() {
            ops.push(FormatOp::Text(std::mem::take(&mut text)));
        }
        ops.push(op);
    }
    if !text.is_empty() {
        ops.push(FormatOp::Text(text));
    }
    Some(ops)
}

// SAFETY: The emitter passes the active execution and a nonempty, aligned
// stack slice of live tagged words. The single mutator owns the arenas
// throughout the call. No argument pointer survives the return.
pub(super) unsafe extern "C" fn render(
    exec: *mut Execution,
    index: usize,
    argv: *const usize,
    count: usize,
) -> usize {
    let exec = unsafe { &mut *exec };
    let state = unsafe { &mut *exec.formats.cast::<Formats>() };
    let literals = unsafe { &*exec.literals.cast::<Vec<PackedString>>() };
    // The generated stack is suspended. Borrow only the string space,
    // leaving the native cons bump range untouched until the next poll.
    let strings = unsafe { &mut (*exec.heap.cast::<super::ConsSpace>()).strings };
    let string = |value| {
        strings.text(value).or_else(|| {
            literals
                .iter()
                .find(|s| s.tagged() == value)
                .map(PackedString::text)
        })
    };
    let mut args = unsafe { std::slice::from_raw_parts(argv, count) }
        .iter()
        .copied();
    let result = (|| {
        if args.next()? != exec.nil {
            return None;
        }
        let dynamic;
        let plan = if index == 0 {
            state.parses += 1;
            dynamic = parse(&string(args.next()?)?)?;
            &dynamic
        } else {
            state.plans.get(index - 1)?
        };
        let mut out = String::new();
        for op in plan {
            if let FormatOp::Text(text) = op {
                out.push_str(text);
                continue;
            }
            let value = args.next()?;
            let escape = matches!(op, FormatOp::Readable);
            if value == exec.nil {
                out.push_str("NIL");
            } else if let Some(ch) = crate::data::character_text(value, escape) {
                out.push_str(&ch);
            } else if let Some(name) = state.symbols.get(&value) {
                out.push_str(if escape {
                    name
                } else {
                    name.rsplit(':').next()?
                });
            } else if let Some(text) = string(value) {
                if escape {
                    out.push('"');
                    for ch in text.chars() {
                        if matches!(ch, '"' | '\\') {
                            out.push('\\');
                        }
                        out.push(ch);
                    }
                    out.push('"');
                } else {
                    out.push_str(&text);
                }
            } else {
                // Tagged numeric objects remain pinned during this helper.
                let (n, d) = unsafe { rational_parts(value) }?;
                if d != 1 {
                    out.push_str(&format!("{n}/{d}"));
                } else if matches!(op, FormatOp::Hex) {
                    if n < 0 {
                        out.push('-');
                    }
                    out.push_str(&format!("{:X}", n.unsigned_abs()));
                } else {
                    out.push_str(&n.to_string());
                }
            }
        }
        Some(out)
    })();
    if let Some(out) = result {
        if let Some(word) = strings.allocate(&out) {
            if strings.due() && !exec.context.is_null() {
                exec.poll = Some(super::poll);
            }
            return word;
        }
        exec.pending = exec.storage_error;
    } else {
        exec.pending = 8;
    }
    0
}
