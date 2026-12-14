# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare raw arguments in native and cross-compiled macro and file code."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
offline = {"PATH": "/nonexistent"}

with tempfile.TemporaryDirectory() as work:
    unit = Path(work) / "args.lisp"
    unit.write_text("""(defmacro captured () (list 'quote (egcl-ext:raw-command-line-arguments)))
(defun main (n)
  (let ((args (egcl-ext:raw-command-line-arguments)))
    (unless (and (= n 42) (equal args (captured))
                 (not (eq (car args) (car (egcl-ext:raw-command-line-arguments)))))
      (error "argument mismatch"))
    (dolist (arg args) (write-string arg) (write-char #\\Newline)) (values)))
""")
    for mode, env in [(["--cold-file", image], offline), (["--script"], None)]:
        argv = [binary, *mode, unit, "42", "--", "", "λ 二", 'a"b\\c', "--", ""]
        result = subprocess.run(argv, cwd=work, capture_output=True, text=True,
                                timeout=90, env=env)
        assert (result.returncode, result.stdout, result.stderr) == (
            0, "".join(f"{arg}\n" for arg in argv), ""), result
    result = subprocess.run([binary, "--repl", image], cwd=work, text=True,
                            input="(length (egcl-ext:raw-command-line-arguments))\n",
                            capture_output=True, timeout=90, env=offline)
    assert (result.returncode, result.stdout, result.stderr) == (0, "3\n", ""), result
print("Raw command line passed in file execution and macro expansion.")
