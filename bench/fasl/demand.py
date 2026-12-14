# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure distinct executed FASL bodies in a disposable Linux x86-64 build."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from babel import trial
from alexandria import ROOT


def change(path, old, new):
    text = path.read_text()
    assert text.count(old) == 1, old
    path.write_text(text.replace(old, new))


def instrument(lab):
    assert lab.resolve() != ROOT
    code = lab / "runtime/src/code.rs"
    helpers = code.with_suffix("") / "helpers.rs"
    # Keep callable identity, frame PCs and branch displacements unchanged.
    # The unshared prefix writes a byte via scratch R11 then falls through.
    # No stack, calls or polls. A pinned flag lives as long as its body.
    change(code, "struct Body {", "struct Body {\n    hit: Box<std::sync::atomic::AtomicU8>,")
    change(helpers, "self.code.install_body(obj, None, &[], true, 0)?",
           "self.code.install_body(obj, None, &[], true, 14)?")
    change(code, "let entry = unsafe {\n            let dest = self.base.as_ptr().add(start);", """
        let hit = Box::new(std::sync::atomic::AtomicU8::new(0));
        let entry = unsafe {
            let dest = self.base.as_ptr().add(start);
            if linking && offset == 14 {
                let ptr = hit.as_ptr().expose_provenance().to_le_bytes();
                let prefix = [&[0x49, 0xbb][..], &ptr, &[0x41, 0xc6, 0x03, 1]].concat();
                dest.sub(offset).copy_from_nonoverlapping(prefix.as_ptr(), offset);
            }""")
    change(code, "entry: AtomicUsize::new(entry.addr()),",
           "entry: AtomicUsize::new(entry.addr() - if linking && offset == 14 {14} else {0}),")
    change(code, "self.bodies.push(Body {", "self.bodies.push(Body {\n            hit,")
    # Only nonzero slices come from FASL groups. Omit saved-image functions
    # and the temporary code used to compile individual REPL expressions.
    change(helpers, "struct Arena {", "struct Arena {\n    spans: Vec<usize>,")
    change(helpers, "preflight: Preflight::default(),",
           "spans: Vec::new(), preflight: Preflight::default(),")
    change(helpers, "arena.install(heap, code, pools, bounds)", """
        if code == 0 && pools == 0 {
            let mut totals = [0usize; 6];
            for &id in &arena.spans {
                let b = &arena.code.bodies[id];
                let ops = b.metadata.resumes.iter()
                    .filter(|r| r.phase == crate::object::Phase::Before).count();
                for (j, n) in [1, ops, b.len].into_iter().enumerate() {
                    totals[j] += n;
                    if b.hit.load(Ordering::Relaxed) != 0 { totals[j+3] += n; }
                }
            }
            eprintln!("DEMAND {:?}", totals);
            return Ok(heap.nil());
        }
        let result = arena.install(heap, code, pools, bounds)?;
        if pools != heap.nil() && matches!(bounds, [start, _] if *start > 0) {
            arena.spans.push(arena.code.bodies.len()-1);
        }
        Ok(result)""")


def measure(lab):
    exe = lab.resolve() / "target/release/egcl"
    registry = ROOT / "build/babel-ports/ocicl"
    forms = """(asdf:load-system :babel)
(egcl-prim:install-code 0 0)
(let ((bytes (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
  (and (equal (coerce bytes 'list) '(72 195 169 206 187 240 159 140 178))
       (string= (babel:octets-to-string bytes :encoding :utf-8) "Héλ🌲")))
(egcl-prim:install-code 0 0)
"""
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        trial(exe, home)
        def cache():
            return {p: p.stat().st_mtime_ns for p in home.rglob("*.fasl")}
        cold = cache()
        assert len(cold) == 51
        for _ in range(3):
            p = subprocess.run([exe], input=forms, text=True, capture_output=True,
                               cwd=home, env=dict(HOME=directory, PATH="/nonexistent",
                               LANG="C.UTF-8", CL_SOURCE_REGISTRY=
                               f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)'))
            assert p.returncode == 0 and p.stdout.splitlines() == ["T", "NIL", "T", "NIL"], p
            assert cache() == cold
            lines = p.stderr.splitlines()
            assert len(lines) == 2 and all(x.startswith("DEMAND ") for x in lines), lines
            print(*lines, sep="\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lab", type=Path)
    parser.add_argument("--measure", action="store_true")
    args = parser.parse_args()
    (measure if args.measure else instrument)(args.lab)
