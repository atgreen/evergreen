# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise concurrent marking and evacuation with a promoted slot writer."""
from pathlib import Path
import re
import subprocess
import tempfile
import time


binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
program = """
(defclass paint () ((ink :accessor shade)))
(defparameter *paint* (make-instance 'paint))
(defun pressure (n)
  (let ((keep (make-array 1024 :initial-element nil)))
    (dotimes (i n)
      (let* ((pair (list i)) (v (make-array 8192 :initial-element pair)))
        (setf (cdr pair) v)
        (setf (svref keep (mod i 1024)) v)
        (setf (shade *paint*) pair)
        (unless (eq (shade *paint*) pair) (error "lost slot"))
        (setf (shade *paint*) i)))
    (dotimes (j 1024)
      (let* ((v (svref keep j)) (pair (svref v 0)))
        (unless (and (eq pair (svref v 8191)) (eq v (cdr pair))
                     (= (car pair) (+ j (- n 1024))))
          (error "lost cycle"))))
    (shade *paint*)))
"""


def run(tmp, mode, tier="T2"):
    dump = Path(tmp) / (mode + "-" + tier + ".dump")
    # The 1 GiB limit selects a small nursery even on a large farm host.
    env = dict(HOME=tmp, PATH="/nonexistent", EGCL_GC=mode, EGCL_GC_TRACE="1",
               EGCL_HEAP_MAX="1G", EGCL_PERF_JITDUMP=str(dump))
    if tier == "T1":
        env["EGCL_AUTO_T2"] = "0"
    with tempfile.TemporaryFile(mode="w+") as log, subprocess.Popen(
            [binary], cwd=tmp, text=True, env=env, stdin=-1, stdout=-1, stderr=log) as proc:
        try:
            print(program, file=proc.stdin)
            # A fixed number of calls can finish before the worker runs.
            # Return to the REPL between batches and wait for installation.
            deadline = time.monotonic() + 30
            marker = tier.encode() + b":SETF-COMMON-LISP-USER::SHADE\0"
            while not dump.exists() or marker not in dump.read_bytes():
                assert proc.poll() is None and time.monotonic() < deadline, mode
                print("(dotimes (i 12000) (setf (shade *paint*) i))", file=proc.stdin, flush=True)
                time.sleep(.03)
            output, _ = proc.communicate("(pressure 8192)\n", timeout=120)
        finally:
            if proc.poll() is None:
                proc.kill()
        log.seek(0)
        trace = log.read()
        assert proc.returncode == 0, trace[-2000:]
        assert output.splitlines()[-1:] == ["8191"], (output, trace[-1000:])

    if tier == "T1":
        assert b"T2:SETF-COMMON-LISP-USER::SHADE" not in dump.read_bytes()

    def total(field):
        return sum(int(n) for n in re.findall(rf"\b{field}=([0-9]+)", trace))

    # Fail if an unsupported selector silently chose the paused collector.
    assert "grove mark_us=" in trace and total("deletions"), trace[-1000:]
    if mode.startswith("grove-live"):
        assert "grove live_us=" in trace and not total("graph_bytes"), trace[-1000:]
        assert not total("moved"), trace[-1000:]
    elif mode.startswith("grove-mark"):
        assert total("graph_bytes") and not total("moved"), trace[-1000:]
    else:
        assert total("moved"), trace[-1000:]
    print(tier, mode, "moved", total("moved"), "deletions", total("deletions"))


with tempfile.TemporaryDirectory() as work:
    for collector in ("grove-verify", "grove", "grove-mark-verify", "grove-live-verify", "grove-live"):
        run(work, collector)
    for collector in ("grove-verify", "grove-live-verify"):
        run(work, collector, tier="T1")
