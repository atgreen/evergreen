# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""The bundled UIOP's compile-time definitions reach loaded source:
DEFINE-MODIFY-MACRO (APPENDF, which cffi-grovel uses), DEFTYPE, also
for a computed TYPEP, and DEFSETF. The cold image once kept only its DEFMACROs."""
from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"

forms = """(let ((x (list 1))) (uiop:appendf x '(2) '(3)) x)
(let ((x 5)) (uiop/utility::latest-timestamp-f x 9 3) x)
(typep 3 'uiop/utility::timestamp)
(typep "a" 'uiop/utility::timestamp)
(typep 3 (find-symbol "TIMESTAMP" "UIOP/UTILITY"))
(values (subtypep 'uiop/image::fatal-condition 'condition))
(progn (setf (uiop:getenv "EGCL_DEFINITIONS_TEST") "set") (uiop:getenv "EGCL_DEFINITIONS_TEST"))
(defun appendf-user (x) (uiop:appendf x (list :b)) x)
(appendf-user (list :a))
"""

with tempfile.TemporaryDirectory() as tmp:
    (Path(tmp) / "use.lisp").write_text(
        "(defun grow (x) (uiop:appendf x (list :z)) x)\n")
    proc = subprocess.run([egcl, "--no-userinit"], input=forms + """(load (compile-file "use.lisp"))
(grow (list :y))
""", text=True, cwd=tmp, env=dict(PATH="/nonexistent", HOME=tmp),
                          capture_output=True, check=True, timeout=120)
    assert proc.stderr == "", proc
    out = proc.stdout.splitlines()
    assert out[:7] == ["(1 2 3)", "9", "T", "NIL", "T", "T", '"set"'], out
    assert out[7:9] == ["APPENDF-USER", "(:A :B)"], out
    assert out[-1] == "(:Y :Z)", out
print("asdf definitions: ok")
