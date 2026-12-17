# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""EGCL_HEAP_MAX bounds the heap: past it, allocation signals
STORAGE-CONDITION, the handler runs, and the session keeps working
(GitHub #471). The loop stops at about 1.6 GB even if no condition comes."""
from pathlib import Path
import os
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
form = ("(progn (print (let ((l nil) (n 0))"
        " (handler-case (progn (loop repeat 2000 do (push (make-array 100000) l) (incf n)) :no-error)"
        "   (storage-condition () (setf l nil) (list :caught (< n 2000))))))"
        " (print (length (make-list 10))) (terpri) (uiop:quit))")
env = dict(os.environ, EGCL_HEAP_MAX="256M")
p = subprocess.run([binary, "--no-init", "--eval", form], env=env,
                   capture_output=True, text=True, timeout=300)
lines = p.stdout.split()
assert p.returncode == 0 and "(:CAUGHT T)" in p.stdout and lines[-1] == "10", (p.returncode, p.stdout, p.stderr[-500:])
print("EGCL_HEAP_MAX signalled STORAGE-CONDITION and the session continued.")
