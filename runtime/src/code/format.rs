//! String destination for the bootstrap FORMAT subset. The Rust helper
//! never polls or invokes Lisp. Allocation requests collection at the next mapped poll.
use super::{Execution, PackedString, Window, rational_parts};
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

impl Formats {
    pub(super) fn change_home(&mut self, symbol: usize, package: Option<&str>) -> Option<()> {
        let (text, offset) = self.symbols.get_mut(&symbol)?;
        let bare = &text[*offset..];
        let updated = qualified(package, bare);
        *offset = updated.len() - bare.len();
        *text = updated;
        Some(())
    }
}

pub enum FormatOp {
    Text(String),
    Aesthetic,
    Readable,
    FreshLine,
    Decimal,
    Radix(u8),
    Optional,
    End,
    Iterate(usize),
    IterateRemaining(usize),
    LogicalBlock(usize),
    EndBlock,
    Lowercase,
    EndLowercase,
    Repeat,
    Escape,
}

#[derive(Default)]
pub(super) struct Formats {
    plans: Vec<Vec<FormatOp>>,
    symbols: HashMap<usize, (String, usize)>,
    parses: usize,
    failed_control: Option<String>,
}

impl Window {
    pub fn install_formats(
        &mut self,
        plans: Vec<Vec<FormatOp>>,
        names: &[String],
        bare_names: &[&str],
    ) {
        self.formats.plans = plans;
        self.formats.symbols = names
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
        self.formats
            .symbols
            .get(&symbol)
            .map(|(name, _)| name.as_str())
    }

    pub fn failed_format_control(&self) -> Option<&str> {
        self.formats.failed_control.as_deref()
    }

    pub fn format_parses(&self) -> usize {
        self.formats.parses
    }
}

fn write_radix(out: &mut String, n: i128, radix: u8) {
    if n < 0 {
        out.push('-');
    }
    let mut magnitude = n.unsigned_abs();
    let mut digits = [0u8; 128];
    let mut start = digits.len();
    loop {
        start -= 1;
        let digit = magnitude % u128::from(radix);
        digits[start] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"[digit as usize];
        magnitude /= u128::from(radix);
        if magnitude == 0 {
            break;
        }
    }
    out.push_str(std::str::from_utf8(&digits[start..]).unwrap());
}

fn parse(control: &str) -> Option<Vec<FormatOp>> {
    let mut chars = control.chars();
    let mut ops = Vec::new();
    let mut nest = Vec::new();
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
            '&' => FormatOp::FreshLine,
            'A' => FormatOp::Aesthetic,
            'S' => FormatOp::Readable,
            'D' => FormatOp::Decimal,
            'X' => FormatOp::Radix(16),
            digit @ '0'..='9' => {
                let mut radix = digit as u8 - b'0';
                loop {
                    match chars.next()? {
                        'R' | 'r' if (2..=36).contains(&radix) => break,
                        d @ '0'..='9' if radix <= 3 => radix = radix * 10 + (d as u8 - b'0'),
                        _ => return None,
                    }
                }
                FormatOp::Radix(radix)
            }
            '@' => match chars.next()? {
                '[' => FormatOp::Optional,
                '{' => FormatOp::IterateRemaining(0),
                '<' => FormatOp::LogicalBlock(0),
                ':' if chars.next()? == '>' => FormatOp::EndBlock,
                _ => return None,
            },
            ':' => match chars.next()? {
                '>' => FormatOp::EndBlock,
                '@' if chars.next()? == '>' => FormatOp::EndBlock,
                _ => return None,
            },
            '(' => FormatOp::Lowercase,
            ')' => FormatOp::EndLowercase,
            ']' => FormatOp::End,
            '{' => FormatOp::Iterate(0),
            '}' => FormatOp::Repeat,
            '^' => FormatOp::Escape,
            _ => return None,
        };
        if !text.is_empty() {
            ops.push(FormatOp::Text(std::mem::take(&mut text)));
        }
        match op {
            FormatOp::Optional
            | FormatOp::Iterate(_)
            | FormatOp::IterateRemaining(_)
            | FormatOp::LogicalBlock(_)
            | FormatOp::Lowercase => nest.push(ops.len()),
            FormatOp::End | FormatOp::Repeat | FormatOp::EndBlock | FormatOp::EndLowercase => {
                let start = nest.pop()?;
                match (&ops[start], &op) {
                    (FormatOp::Optional, FormatOp::End)
                    | (FormatOp::Lowercase, FormatOp::EndLowercase) => {}
                    (FormatOp::LogicalBlock(_), FormatOp::EndBlock) => {
                        ops[start] = FormatOp::LogicalBlock(ops.len() - start - 1);
                    }
                    (FormatOp::IterateRemaining(_), FormatOp::Repeat) => {
                        ops[start] = FormatOp::IterateRemaining(ops.len() - start - 1);
                    }
                    (FormatOp::Iterate(_), FormatOp::Repeat) => {
                        ops[start] = FormatOp::Iterate(ops.len() - start - 1);
                    }
                    _ => return None,
                }
            }
            _ => {}
        }
        ops.push(op);
    }
    if !text.is_empty() {
        ops.push(FormatOp::Text(text));
    }
    nest.is_empty().then_some(ops)
}

struct Iteration {
    start: usize,
    end: usize,
    depth: usize,
    // Only plain ~{ switches to a nested list. ~@{ keeps the current
    // argument source, which can be a slice or an APPLY list.
    outer: Option<usize>,
    case_depth: usize,
    // Brent cycle detection bounds space even for long argument lists.
    checkpoint: (usize, Option<usize>, usize),
    period: usize,
    remaining: usize,
}

// Walk both arms without consuming the native stack. Only ancestors are
// active, so shared tails print again while a back edge fails promptly.
fn print_list(
    heap: &super::ConsSpace,
    root: usize,
    out: &mut String,
    mut atom: impl FnMut(usize, &mut String) -> Option<()>,
) -> Option<()> {
    enum Step {
        Value(usize),
        Tail(usize),
        Leave(usize),
    }
    let mut active = std::collections::HashSet::new();
    let mut work = vec![Step::Value(root)];
    while let Some(step) = work.pop() {
        let value = match step {
            Step::Leave(pair) => {
                active.remove(&pair);
                continue;
            }
            Step::Tail(v) if v == heap.nil() => {
                out.push(')');
                continue;
            }
            Step::Value(v) | Step::Tail(v) => v,
        };
        let tail = matches!(step, Step::Tail(_));
        if value != heap.nil()
            && let Some((car, cdr)) = heap.fields(value)
        {
            if !active.insert(value) {
                return None;
            }
            out.push(if tail { ' ' } else { '(' });
            work.push(Step::Leave(value));
            work.push(Step::Tail(cdr));
            work.push(Step::Value(car));
        } else {
            if tail {
                out.push_str(" . ");
            }
            atom(value, out)?;
            if tail {
                out.push(')');
            }
        }
    }
    Some(())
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
    let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
    let argv = unsafe { std::slice::from_raw_parts(argv, count) };
    // Both direct iteration arguments and the variadic adapter can
    // contain freshly allocated lists. Publish before reading fields.
    let packed = index == 0 && matches!(argv, [0, _, _, _]);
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
    let mut args = argv.iter().copied();
    let result = (|| {
        let initial = args.next()?;
        let dynamic;
        let plan = if index == 0 {
            state.parses += 1;
            dynamic = parse(&string(args.next()?)?)?;
            &dynamic
        } else {
            state.plans.get(index - 1)?
        };
        let mut rest = if packed { args.next()? } else { exec.nil };
        let mid_line = (if packed { args.next()? } else { initial }) != exec.nil;
        let mut out = String::new();
        // ~@[ consumes NIL but leaves any true argument for the body,
        // including an empty body or another nested conditional.
        let mut pending = None;
        let mut depth = 0usize;
        let mut skipping = None;
        let mut loops = Vec::<Iteration>::new();
        let mut lists = 0usize;
        let mut cases = Vec::new();
        let finish_case = |out: &mut String, start: usize| {
            let lower = out[start..].to_lowercase();
            out.truncate(start);
            out.push_str(&lower);
        };
        let mut pc = 0;
        while let Some(op) = plan.get(pc) {
            pc += 1;
            if matches!(op, FormatOp::End) {
                if skipping == Some(depth) {
                    skipping = None;
                }
                depth = depth.checked_sub(1)?;
                continue;
            }
            if matches!(op, FormatOp::Optional) {
                depth += 1;
            }
            if skipping.is_some() {
                continue;
            }
            let list_source = packed || lists != 0;
            let exhausted = pending.is_none()
                && if list_source {
                    rest == exec.nil
                } else {
                    args.len() == 0
                };
            if matches!(op, FormatOp::Lowercase) {
                cases.push(out.len());
                continue;
            }
            if matches!(op, FormatOp::EndLowercase) {
                finish_case(&mut out, cases.pop()?);
                continue;
            }
            if matches!(op, FormatOp::Escape) {
                if exhausted {
                    let keep = loops.last().map_or(0, |frame| frame.case_depth);
                    while cases.len() > keep {
                        finish_case(&mut out, cases.pop()?);
                    }
                    let Some(frame) = loops.last() else {
                        return Some(out);
                    };
                    pc = frame.end;
                    depth = frame.depth;
                }
                continue;
            }
            if matches!(op, FormatOp::EndBlock) {
                // Flat output for ~@<...~:> and its fill variant. Enter
                // once, even with no arguments, and consume the remainder
                // of this argument source without disturbing outer lists.
                let frame = loops.pop()?;
                if pc != frame.end + 1 || depth != frame.depth {
                    return None;
                }
                pending = None;
                if list_source {
                    rest = exec.nil;
                } else {
                    args = [].iter().copied();
                }
                continue;
            }
            if matches!(op, FormatOp::Repeat) {
                let frame = loops.last_mut()?;
                if pc != frame.end + 1 || depth != frame.depth {
                    return None;
                }
                if exhausted {
                    if let Some(outer) = loops.pop()?.outer {
                        lists -= 1;
                        rest = outer;
                    }
                } else {
                    let cursor = (rest, pending, args.len());
                    if cursor == frame.checkpoint {
                        return None;
                    }
                    frame.remaining -= 1;
                    if frame.remaining == 0 {
                        frame.checkpoint = cursor;
                        frame.period = frame.period.checked_mul(2)?;
                        frame.remaining = frame.period;
                    }
                    pc = frame.start;
                }
                continue;
            }
            if matches!(op, FormatOp::FreshLine) {
                if (mid_line || !out.is_empty()) && !out.ends_with('\n') {
                    out.push('\n');
                }
                continue;
            }
            if let FormatOp::Text(text) = op {
                out.push_str(text);
                continue;
            }
            let mut next_value = || -> Option<usize> {
                Some(if let Some(value) = pending.take() {
                    value
                } else if list_source {
                    if rest == exec.nil {
                        return None;
                    }
                    let (first, next) = heap.fields(rest)?;
                    rest = next;
                    first
                } else {
                    args.next()?
                })
            };
            if let FormatOp::Iterate(count)
            | FormatOp::IterateRemaining(count)
            | FormatOp::LogicalBlock(count) = op
            {
                let end = pc.checked_add(*count)?;
                let block = matches!(op, FormatOp::LogicalBlock(_));
                if !matches!(
                    (block, plan.get(end)?),
                    (true, FormatOp::EndBlock) | (false, FormatOp::Repeat)
                ) {
                    return None;
                }
                let outer = if matches!(op, FormatOp::Iterate(_)) {
                    let value = next_value()?;
                    if value == exec.nil {
                        pc = end + 1;
                        continue;
                    }
                    lists += 1;
                    Some(std::mem::replace(&mut rest, value))
                } else if exhausted && !block {
                    pc = end + 1;
                    continue;
                } else {
                    None
                };
                loops.push(Iteration {
                    start: pc,
                    end,
                    depth,
                    outer,
                    case_depth: cases.len(),
                    checkpoint: (rest, pending, args.len()),
                    period: 1,
                    remaining: 1,
                });
                continue;
            }

            let value = next_value()?;
            if matches!(op, FormatOp::Optional) {
                if value == exec.nil {
                    skipping = Some(depth);
                } else {
                    pending = Some(value);
                }
                continue;
            }
            let escape = matches!(op, FormatOp::Readable);
            let atom = |value: usize, out: &mut String| {
                if value == exec.nil {
                    out.push_str("NIL");
                } else if let Some(ch) = crate::data::character_text(value, escape) {
                    out.push_str(&ch);
                } else if let Some((name, start)) = state.symbols.get(&value) {
                    out.push_str(if escape { name } else { &name[*start..] });
                } else if let Some(name) = symbol_text(heap, value, escape, string) {
                    out.push_str(&name);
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
                    } else if let FormatOp::Radix(radix) = op {
                        write_radix(out, n, *radix);
                    } else {
                        out.push_str(&n.to_string());
                    }
                }
                Some(())
            };
            if matches!(op, FormatOp::Aesthetic | FormatOp::Readable)
                && value != exec.nil
                && value & crate::abi::TAG_MASK as usize == crate::abi::LIST_TAG as usize
            {
                print_list(heap, value, &mut out, atom)?;
            } else {
                atom(value, &mut out)?;
            }
        }
        (depth == 0 && loops.is_empty()).then_some(out)
    })();
    if let Some(out) = result {
        if let Some(word) = heap.objects.string(&out) {
            if heap.objects.due() && !exec.context.is_null() {
                exec.poll = Some(super::poll);
            }
            return word;
        }
        exec.pending = exec.storage_error;
    } else {
        state.failed_control = if index == 0 {
            argv.get(1).and_then(|&word| string(word))
        } else {
            None
        };
        exec.pending = 8;
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn radix_bounds() {
        for bad in ["~0R", "~1R", "~37R", "~258R", "~2", "~3D"] {
            assert!(parse(bad).is_none());
        }
        let mut out = String::new();
        write_radix(&mut out, i128::MIN, 2);
        assert_eq!(out, format!("-1{}", "0".repeat(127)));
    }

    #[test]
    fn logical_blocks_require_matching_delimiters() {
        assert!(parse("~@<~@<text~:>~@:>").is_some());
        for bad in ["~@<", "~:>", "~@<~}", "~@<~@[~:>~]", "~@{~@:>"] {
            assert!(parse(bad).is_none());
        }
    }

    #[test]
    fn list_printer_rejects_cycles_on_either_arm() {
        let mut heap = super::super::ConsSpace::new(4);
        for cdr in [false, true] {
            let pair = heap.cons(heap.nil(), heap.nil()).unwrap();
            assert!(heap.store(pair, cdr, pair));
            assert_eq!(
                print_list(&heap, pair, &mut String::new(), |_, _| Some(())),
                None
            );
        }
    }
}
