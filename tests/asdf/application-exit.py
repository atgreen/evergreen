# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""A saved program must unwind, close files and flush output before exiting."""

from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    subprocess.run([egcl, "--no-init", "--eval", """
        (defun shutdown-test ()
          (write-string "running")
          (unwind-protect (uiop:quit 37)
            (with-open-file (s "marker" :direction :output :if-exists :supersede)
              (write-string "closed" s))
            (write-string " cleanup")))
        """, "--eval", """
        (egcl-ext:save-lisp-and-die "app" :application t :executable t
                                     :toplevel #'shutdown-test)
        """], cwd=work, check=True, capture_output=True, timeout=90)
    result = subprocess.run([work / "app"], cwd=work, capture_output=True, timeout=30)
    assert result.returncode == 37, result
    assert result.stdout == b"running cleanup" and not result.stderr, result
    assert (work / "marker").read_bytes() == b"closed"
