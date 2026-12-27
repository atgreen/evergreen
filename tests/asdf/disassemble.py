# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check that DISASSEMBLE marks source forms in Linux T1 listings and promoted x86-64 code."""
from pathlib import Path
import platform
import re
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
arm64 = platform.machine() == "aarch64"
if platform.system() != "Linux" or platform.machine() not in ("x86_64", "aarch64"):
    print("SKIP: listings are tested on Linux x86-64 and AArch64")
    raise SystemExit(0)

forms = """(defun annotated (x y) (if (> x 3) (+ (* x 5) (car y)) (list x y)))
(disassemble 'annotated)
(defun make-adder (n) (lambda (x) (+ x n)))
(disassemble (make-adder 3))
"""
if not arm64:
    forms += """(let ((l (list 1))) (dotimes (i 1024) (annotated i l)))
(loop repeat 40000000 sum 1)
(sleep 1)
(egcl-ext:function-tier 'annotated)
(disassemble 'annotated)
"""
with tempfile.TemporaryDirectory() as home:
    result = subprocess.run([binary], cwd=home, input=forms, text=True, capture_output=True,
                            env=dict(PATH="/nonexistent", HOME=home), timeout=120)
assert not result.returncode, result.stderr[:500]
lines = result.stdout.splitlines()
architecture = "arm64" if arm64 else "x86-64"
headers = [i for i, line in enumerate(lines) if line.startswith("; ") and f" {architecture} (" in line]
assert len(headers) == (2 if arm64 else 3), lines[:5]
t1, closure, *promoted = (lines[a:b] for a, b in zip(headers, headers[1:] + [len(lines)]))
assert t1[0].startswith("; COMMON-LISP-USER::ANNOTATED T1 "), t1[0]
assert closure[0].startswith("; COMMON-LISP-USER::MAKE-ADDER/LOCAL-0 T1 "), closure[0]
assert "; (+ X N)" in closure, closure
if arm64:
    for listing in (t1, closure):
        assert any(re.match(r"  \+[0-9a-f]+:  ret$", line) for line in listing), listing
        assert "  +0000:  stp x29, x30, [sp, #-16]!" in listing, listing
else:
    # The tier query in between must report the promotion.
    assert lines[headers[2] - 1] == "2", lines[headers[2] - 1]
    assert promoted[0][0].startswith("; COMMON-LISP-USER::ANNOTATED T2 "), promoted[0][0]
for listing in (t1, *promoted):
    notes = [line for line in listing[1:] if line.startswith("; ")]
    for form in ("(> X 3)", "(* X 5)", "(CAR Y)", "(+ (* X 5) (CAR Y))", "(LIST X Y)"):
        assert f"; {form}" in notes, (form, notes)
    # DEFUN's implicit BLOCK was not written by the user.
    assert not any(note.startswith("; (BLOCK") for note in notes), notes
    # Each form appears above an instruction that resumes in it.
    for i, line in enumerate(listing[1:-1], 1):
        if line.startswith("; "):
            assert "resume " in listing[i + 1], (line, listing[i + 1])
print(f"DISASSEMBLE marked source forms in {len(headers)} {architecture} listings.")
