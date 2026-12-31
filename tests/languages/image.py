# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check argument ownership separately from compiler availability."""
import os
from pathlib import Path
import subprocess
import tempfile

egcl = Path("target/release/egcl").resolve()
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    for kind, mark in (("app", b"EGCLAPP1"), ("language", b"EGCLLNG1")):
        binary = work / kind
        src = work / "entry.lisp"
        src.write_text(f"""
(defun start (&optional step)
  (format t "~S ~S~%" step (cdr (egcl-ext:raw-command-line-arguments)))
  (when (eql step 1) 1))
(egcl-ext:save-lisp-and-die "{kind}" :executable t :application t :toplevel #'start)
""")
        env = dict(os.environ)
        if kind == "language":
            env["EGCL_SAVE_LANGUAGE"] = "1"
        subprocess.run([egcl, "--no-init", "--load", src], cwd=work, check=True, env=env)
        with binary.open("rb") as stream:
            stream.seek(-8, 2)
            assert stream.read() == mark, kind
        result = subprocess.run([binary, "--help", "--eval"], cwd=work,
                                text=True, capture_output=True, check=True)
        steps = ["NIL"] if kind == "app" else ["1", "2"]
        assert result.stdout.splitlines() == [
            f'{step} ("--help" "--eval")' for step in steps], result
    result = subprocess.run([egcl, "--no-init", "--eval", "(+ 40 2)"], cwd=work,
                            text=True, capture_output=True, check=True)
    assert result.stdout == "42\n", result
print("Saved applications, embedded compilers and the EGCL command line passed.")
