# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""A --load action can promote a hot callee before the next action."""
from pathlib import Path
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"

with tempfile.TemporaryDirectory() as home:
    source = Path(home) / "batch input.lisp"
    source.write_text("""
(defun advance (x) (+ x 1))
(let ((n *count*))
  (loop repeat 500 do
    (dotimes (i 1000000) (setf n (advance n)))
    (when (= 2 (egcl-ext:function-tier 'advance)) (return)))
  (setf *count* n))
(defparameter *loaded-tier* (egcl-ext:function-tier 'advance))
(egcl-ext:gc :full t)
(assert (= (advance 41) 42))
""")
    for disabled in (False, True):
        env = dict(HOME=home, PATH="/nonexistent")
        if disabled:
            env["EGCL_AUTO_T2"] = "0"
        result = subprocess.run(
            [binary, "--eval", "(defparameter *count* 0)", "--load", source,
             "--eval", "(list *count* *loaded-tier* (egcl-ext:function-tier 'advance))"],
            cwd=home, env=env, input='(error "unexpected REPL")\n',
            text=True, capture_output=True, timeout=60, check=True)
        first, last = result.stdout.splitlines()
        assert first == "*COUNT*" and not result.stderr, result
        count, loaded, tier = map(int, last.strip("()").split())
        assert loaded == tier == (1 if disabled else 2), result
        assert count % 1000000 == 0 and 0 < count <= 500000000, result
