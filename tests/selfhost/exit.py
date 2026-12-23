# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check target exit requests across compiler, file and interactive boundaries."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
offline = {"PATH": "/nonexistent"}


def check(args, code, stdout="", source="", host=False):
    proc = subprocess.run([binary, *args], cwd=work, input=source,
                          capture_output=True, text=True, timeout=90,
                          env=None if host else offline)
    assert (proc.returncode, proc.stdout, proc.stderr) == (code, stdout, ""), (args, proc)


with tempfile.TemporaryDirectory() as work:
    unit = Path(work) / "exit.lisp"
    unit.write_text("""(defun main ()
  (unwind-protect
       (progn (write-string "before") (egcl::%exit 37) (write-string "after"))
    (write-string "cleanup")))
""")
    check(["--cold-file", image, unit], 37, "beforecleanup")
    check(["--script", unit], 37, "beforecleanup", host=True)
    unit.write_text("""(defmacro stop () (egcl::%exit 23))
(defun main () (stop))
""")
    check(["--cold-file", image, unit], 23)
    check(["--script", unit], 23, host=True)
    for form in ("(defun main () (funcall #'egcl-ext:exit :code 45))",
                 "(defmacro stop () (exit :code 45)) (defun main () (stop))"):
        unit.write_text(form)
        check(["--cold-file", image, unit], 45)
        check(["--script", unit], 45, host=True)
    check(["--repl", image], 0, "42\n", "(+ 40 2)\n(egcl::%exit)\n99\n")
    check(["--repl", image], 255, "done",
          '(unwind-protect (egcl::%exit -1) (write-string "done"))\n99\n')
    check(["--repl", image], 29, "STOP\n",
          "(defmacro stop () (egcl::%exit 29))\n(stop)\n99\n")
print("Exit status and cleanup passed for files, macro expansion and the REPL.")
