// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Bytes of a saved image by category. The image writers add a row for
//! each part as they write it, so the report follows the format without a
//! second decoder. Sections add up to the file. Details explain part of a
//! section and are not added again.
#[cfg(target_family = "wasm")]
use crate::host as std;
use std::collections::HashMap;
use std::fmt::Write;
use std::hash::{DefaultHasher, Hasher};

struct Row {
    group: &'static str,
    name: &'static str,
    bytes: u64,
    count: Option<u64>,
    detail: bool,
}

struct Function {
    name: Option<String>,
    bytes: u64,
    key: u64,
}

/// Bodies with the same text: how many, the first, and their names.
struct Copies<'a> {
    count: u64,
    first: usize,
    names: HashMap<&'a str, u64>,
}

impl Copies<'_> {
    /// Copies under a name that already has this text.
    fn redefinitions(&self) -> u64 {
        self.names.values().map(|n| n - 1).sum()
    }
}

#[derive(Default)]
pub struct Report {
    rows: Vec<Row>,
    names: Vec<Option<String>>,
    functions: Vec<Function>,
}

/// Identifies equal content. A collision would only misreport one copy.
pub fn key(bytes: &[u8]) -> u64 {
    let mut hasher = DefaultHasher::new();
    hasher.write(bytes);
    hasher.finish()
}

impl Report {
    fn push(&mut self, group: &'static str, name: &'static str, bytes: usize, count: Option<usize>, detail: bool) {
        if bytes == 0 && count.is_none_or(|n| n == 0) {
            return;
        }
        let (bytes, count) = (bytes as u64, count.map(|n| n as u64));
        match self.rows.iter_mut().find(|r| r.group == group && r.name == name && r.detail == detail) {
            Some(row) => {
                row.bytes += bytes;
                row.count = match (row.count, count) {
                    (None, None) => None,
                    (a, b) => Some(a.unwrap_or(0) + b.unwrap_or(0)),
                };
            }
            None => self.rows.push(Row { group, name, bytes, count, detail }),
        }
    }

    /// A part of the file. Every byte written belongs to exactly one.
    pub fn section(&mut self, group: &'static str, name: &'static str, bytes: usize, count: Option<usize>) {
        self.push(group, name, bytes, count, false)
    }

    /// Bytes already counted in a section, such as repeated content.
    pub fn detail(&mut self, group: &'static str, name: &'static str, bytes: usize, count: Option<usize>) {
        self.push(group, name, bytes, count, true)
    }

    /// The names of the compiled bodies, in the order `function` meets them.
    pub fn name_functions(&mut self, names: Vec<Option<String>>) {
        self.names = names;
    }

    /// One compiled body's text, before any address was written into it.
    pub fn function(&mut self, text: &[u8]) {
        let name = self.names.get(self.functions.len()).cloned().flatten();
        self.functions.push(Function { name, bytes: text.len() as u64, key: key(text) });
    }

    /// The bytes of all sections so far.
    pub fn accounted(&self) -> u64 {
        self.rows.iter().filter(|r| !r.detail).map(|r| r.bytes).sum()
    }

    fn table(&self, out: &mut String, total: u64, detail: bool) {
        let mut groups: Vec<&'static str> = Vec::new();
        for row in self.rows.iter().filter(|r| r.detail == detail) {
            if !groups.contains(&row.group) {
                groups.push(row.group);
            }
        }
        for group in groups {
            let mut rows: Vec<&Row> =
                self.rows.iter().filter(|r| r.detail == detail && r.group == group).collect();
            rows.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.name.cmp(b.name)));
            for row in rows {
                line(out, row.bytes, total, row.count, &format!("{group}: {}", row.name));
            }
        }
    }

    /// The report as text. Each table row is bytes, share of the file,
    /// a count where one applies, and the category.
    pub fn render(&self, file: &str, total: u64) -> String {
        let mut out = String::new();
        let _ = writeln!(out, "EGCL image size report");
        let _ = writeln!(out, "file: {file}");
        let _ = writeln!(out, "bytes: {total}");
        let _ = writeln!(out, "\n## Sections (these add up to the file)\n");
        heading(&mut out);
        self.table(&mut out, total, false);
        line(&mut out, self.accounted(), total, None, "total of sections");
        if self.rows.iter().any(|r| r.detail) {
            let _ = writeln!(out, "\n## Details (already counted in the sections above)\n");
            heading(&mut out);
            self.table(&mut out, total, true);
        }
        if !self.functions.is_empty() {
            self.functions(&mut out, total);
        }
        out
    }

    fn functions(&self, out: &mut String, total: u64) {
        // Bodies with the same text are copies of one function's code.
        let mut groups: HashMap<(u64, u64), Copies> = HashMap::new();
        for (i, f) in self.functions.iter().enumerate() {
            let copies = groups
                .entry((f.key, f.bytes))
                .or_insert(Copies { count: 0, first: i, names: HashMap::new() });
            copies.count += 1;
            if let Some(name) = f.name.as_deref() {
                *copies.names.entry(name).or_default() += 1;
            }
        }
        let repeats: u64 = groups.iter().map(|((_, bytes), c)| (c.count - 1) * bytes).sum();
        let copies: u64 = groups.values().map(|c| c.count - 1).sum();
        // A name that has the same text twice was defined twice.
        let redefined: u64 = groups.iter().map(|((_, bytes), c)| c.redefinitions() * bytes).sum();
        let redefinitions: u64 = groups.values().map(Copies::redefinitions).sum();
        let text: u64 = self.functions.iter().map(|f| f.bytes).sum();
        let _ = writeln!(out, "\n## Native code\n");
        heading(out);
        line(out, text, total, Some(self.functions.len() as u64), "text of all compiled functions");
        line(out, repeats, total, Some(copies), "repeat copies of identical text");
        line(out, redefined, total, Some(redefinitions), "  under a name that already has that text");
        line(
            out,
            repeats - redefined,
            total,
            Some(copies - redefinitions),
            "  under another name, or unnamed",
        );

        let mut packages: HashMap<&str, (u64, u64)> = HashMap::new();
        for f in &self.functions {
            let entry = packages.entry(package(f.name.as_deref())).or_default();
            entry.0 += f.bytes;
            entry.1 += 1;
        }
        let mut packages: Vec<_> = packages.into_iter().collect();
        packages.sort_by(|a, b| b.1.0.cmp(&a.1.0).then(a.0.cmp(b.0)));
        let _ = writeln!(out, "\n## Native code by package of the function's name\n");
        heading(out);
        let shown = packages.len().min(40);
        for (name, (bytes, count)) in &packages[..shown] {
            line(out, *bytes, total, Some(*count), name);
        }
        if packages.len() > shown {
            let rest = &packages[shown..];
            line(
                out,
                rest.iter().map(|p| p.1.0).sum(),
                total,
                Some(rest.iter().map(|p| p.1.1).sum()),
                &format!("{} other packages", rest.len()),
            );
        }

        let mut largest: Vec<_> = groups.into_iter().collect();
        largest.sort_by(|a, b| {
            (b.0.1 * b.1.count).cmp(&(a.0.1 * a.1.count)).then(a.1.first.cmp(&b.1.first))
        });
        let _ = writeln!(out, "\n## Largest functions (bytes of all copies, copies, name)\n");
        heading(out);
        for ((_, bytes), Copies { count: copies, first, names }) in largest.into_iter().take(25) {
            let name = self.functions[first].name.as_deref().unwrap_or("(unnamed)");
            // Copies under other names are different functions with the same code.
            let others = names.len().saturating_sub(1);
            let name = match others {
                0 => name.to_string(),
                _ => format!("{name} and {others} other names"),
            };
            line(out, bytes * copies, total, Some(copies), &name);
        }
    }
}

fn heading(out: &mut String) {
    let _ = writeln!(out, "{:>13} {:>7} {:>9}  category", "bytes", "share", "count");
}

fn line(out: &mut String, bytes: u64, total: u64, count: Option<u64>, name: &str) {
    let share = if total == 0 { 0.0 } else { 100.0 * bytes as f64 / total as f64 };
    let count = count.map_or("-".to_string(), |n| n.to_string());
    let _ = writeln!(out, "{bytes:>13} {share:>6.2}% {count:>9}  {name}");
}

/// The package a body's name was printed with, as in `PACKAGE::NAME`.
fn package(name: Option<&str>) -> &str {
    let Some(name) = name else {
        return "(unnamed)";
    };
    let name = name.strip_prefix("(SETF ").unwrap_or(name);
    match name.split_once(':') {
        Some((package, _)) if !package.is_empty() => package,
        Some(_) => "KEYWORD",
        None => "(no package in name)",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sections_add_up_and_details_do_not() {
        let mut report = Report::default();
        report.section("heap", "cons cells", 32, Some(2));
        report.section("heap", "cons cells", 16, Some(1));
        report.section("runtime", "executable", 100, None);
        report.detail("heap", "duplicate strings", 8, Some(1));
        report.section("heap", "nothing", 0, None);
        assert_eq!(report.accounted(), 148);
        let text = report.render("app", 148);
        assert!(text.contains("           48  32.43%         3  heap: cons cells"), "{text}");
        assert!(text.contains("          148 100.00%         -  total of sections"), "{text}");
        assert!(!text.contains("nothing"), "{text}");
        assert!(text.find("Details").unwrap() < text.find("duplicate strings").unwrap());
    }

    #[test]
    fn functions_group_by_text_and_package() {
        let mut report = Report::default();
        report.name_functions(vec![
            Some("APP::MAIN".into()),
            Some("APP::HELPER".into()),
            Some("(SETF LIB:SLOT)".into()),
            None,
        ]);
        report.function(&[1, 2, 3, 4]);
        report.function(&[1, 2, 3, 4]);
        report.function(&[9; 10]);
        report.function(&[7]);
        let text = report.render("app", 100);
        assert!(text.contains("            4   4.00%         1  repeat copies of identical text"), "{text}");
        assert!(text.contains("            0   0.00%         0    under a name that already has that text"), "{text}");
        assert!(text.contains("            4   4.00%         1    under another name, or unnamed"), "{text}");
        assert!(text.contains("            8   8.00%         2  APP::MAIN and 1 other names\n"), "{text}");
        assert!(text.contains("            8   8.00%         2  APP\n"), "{text}");
        assert!(text.contains("           10  10.00%         1  LIB\n"), "{text}");
        assert!(text.contains("            1   1.00%         1  (unnamed)\n"), "{text}");
        let mut twice = Report::default();
        twice.name_functions(vec![Some("APP::MAIN".into()), Some("APP::MAIN".into())]);
        twice.function(&[5; 6]);
        twice.function(&[5; 6]);
        let text = twice.render("app", 100);
        assert!(text.contains("            6   6.00%         1    under a name that already has that text"), "{text}");
        assert!(text.contains("           12  12.00%         2  APP::MAIN\n"), "{text}");
        assert_eq!(package(Some(":KEY")), "KEYWORD");
        assert_eq!(package(Some("PLAIN")), "(no package in name)");
    }
}
