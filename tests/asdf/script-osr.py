# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""A bundled script can promote a loop below MAIN without replaying input."""
import os
from pathlib import Path
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"

with tempfile.TemporaryDirectory() as home:
    script = Path(home) / "script.lisp"
    script.write_text("""
(defun add-many (n sum step)
  (dotimes (i n sum)
    (setq sum (+ sum step))))
(defun main (n) (add-many n 10 2))
""")
    for forced, disabled in ((False, False), (True, False), (False, True)):
        env = dict(os.environ, HOME=home)
        env.pop("EGCL_AUTO_T2", None)
        if disabled:
            env["EGCL_AUTO_T2"] = "0"
        args = ["--tier", "T1"] if forced else []
        run = subprocess.run([binary, "--trace", *args, "--script", script, "2000000000"],
                             cwd=home, env=env, text=True, capture_output=True,
                             check=True, timeout=120)
        assert run.stdout.strip() == "4000000010", run
        if forced or disabled:
            assert "osr-entries=" not in run.stderr, run
        else:
            assert "osr-entries=1 osr-body=ADD-MANY" in run.stderr, run
