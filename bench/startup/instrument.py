# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Add exclusive timers to a disposable copy of the runtime."""
from pathlib import Path
import sys

src = Path(sys.argv[1]) / "runtime/src"
(src / "timing.rs").write_bytes(Path(__file__).with_name("timer.rs").read_bytes())
with (src / "lib.rs").open("a") as out:
    out.write("\npub mod timing;\n")


def change(file, *edits):
    path = src / (file + ".rs")
    text = path.read_text()
    for anchor, replacement in edits:
        assert text.count(anchor) == 1, (file, anchor)
        text = text.replace(anchor, replacement)
    path.write_text(text)


def span(name, start, end=None, cli=False):
    module = "egcl_runtime" if cli else "crate"
    edits = [(start, f'let _{name} = {module}::timing::enter("{name}");\n        ' + start)]
    if end:
        edits.append((end, f'drop(_{name});\n        ' + end))
    return edits


change("bin/egcl/main",
       ("let result = native::run();",
        "{ egcl_runtime::timing::start(); }\n    let result = native::run();\n    egcl_runtime::timing::report();"))
change("bin/egcl/native",
       *span("read", "let bytes = std::fs::read(&image)", "let unit = bytes.strip_prefix(COLD_MAGIC).ok_or(\"invalid cold image\")?;\n        let implicit", True),
       *span("decode", "let implicit = tier == \"auto-core\";", "let mut local;\n    let interactive", True),
       *span("link", "let (w, mut bodies) = if let Some(current)", "let selected = bodies[entry];", True),
       *span("allocate_helpers", "w.enable_compiler().map_err(load_error)?;\n        if dump", "if dump {\n            return repl::dump", True))
change("bin/egcl/repl",
       *span("allocate_user", "let mut image = Window::interactive().map_err(load_error)?;\n    let mut initialized", "let mut initialized = false;", True),
       ("let mut source = String::new();", 'egcl_runtime::timing::stage("input"); let mut source = String::new();'),
       ("return if continuation {", 'egcl_runtime::timing::stage("shutdown"); return if continuation {'),
       *span("compile", "let result = unsafe { compiler.invoke_compiler(entry, &[text, 4, pkg]) };", "continuation = false;\n        refresh = false;", True),
       *span("copy_unit", "let data = cold_unit(compiler, *fields)?;\n                let mut installed", "let mut installed = false;\n                let result", True))
change("object", *span("verify", "let mut r = Reader(bytes);\n    if r.word()? != OBJECT_MAGIC"),
       *span("verify_maps", "verify::maps(Target::LinuxX64", "let mut resumes = Vec::new();"),
       *span("verify_checkpoints", "for point in &mut checkpoints", "for source in &osr_sources"))
change("code", *span("allocate_window", "let mut w = Self::with_literals(objects.len(), symbols, strings, root_count, graph, 0)?;", "for (slot, obj) in objects.into_iter().enumerate()"),
       *span("literal_graph", "let nodes = literal_nodes(graph)?;\n        let start = self.literal_roots.len();", "let slots = objects\n            .iter()"),
       *span("install", "// Verified currently describes only Linux x86-64 objects."),
       *span("publish", "self.protect(page, n + guard_bytes + data_size, RW)?;", "let callable = Box::new(Callable {"))
change("code/image", *span("restore", "let pins = self.core_pins();"))
change("code/environment", *span("fingerprint", "static BINARY: OnceLock<u64>"))
change("heap/image", *span("map_check", "let mapping = unsafe { Mapping::open(file)? };", "link(&mut unit, &mut pins, &mut versions)?;"),
       *span("allocate_heap", "let mut heap = Self::with_old_capacity(self.young.len(), self.old.len());", "heap.serial = words[8] as u32;"),
       *span("relocate", "let mut ids = pins;"))
