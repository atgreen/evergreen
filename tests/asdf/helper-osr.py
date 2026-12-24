# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""The ordinary bundle can replace an active helper on its first call."""
from pathlib import Path
import json
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
program = """
(defparameter *calls* 0)
(defun sweep (n sum step)
  (incf *calls*)
  (dotimes (i n sum)
    (when (= i 999999999) (egcl-ext:gc :full t))
    (setq sum (+ sum step))))
(egcl-ext:events-start)
(format t "~&RESULT ~S~%" (multiple-value-call #'list
  (values (cons 22 44) :kept) (sweep 1000000000 10 2)))
(egcl-ext:events-stop)
(format t "TIER ~D CALLS ~D~%" (egcl-ext:function-tier 'sweep) *calls*)
(write-line (egcl-ext:events-json nil))
"""

with tempfile.TemporaryDirectory() as home:
    env = dict(HOME=home, PATH="/nonexistent", EGCL_TRACE_ENTRY_COST="1")
    for trips in (10000, 1000000000):
        run = subprocess.run([binary], cwd=home, env=env, text=True,
                             input=program.replace("1000000000", str(trips)),
                             capture_output=True, check=True, timeout=60)
        lines = run.stdout.splitlines()
        assert f"RESULT ((22 . 44) :KEPT {2 * trips + 10})" in lines, run
        events = json.loads(next(row for row in lines if row.startswith("{")))["events"]
        kinds = [e["kind"] for e in events]
        if trips == 10000:
            assert "TIER 1 CALLS 1" in lines and "osr" not in kinds, run
            assert "restore-us" not in run.stderr, run
        else:
            assert "TIER 2 CALLS 1" in lines and kinds.count("osr") == 1, run
            assert any(e["kind"] == "gc-moved" and e["value"] > 0
                       for e in events[kinds.index("osr") + 1:]), events
