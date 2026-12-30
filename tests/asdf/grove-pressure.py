# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Reproduce heap history, alias ordering and pause counter regressions."""
import os
from pathlib import Path
import re
import runpy
import subprocess

ROOT = Path(__file__).resolve().parents[2]
PRESSURE = runpy.run_path(str(ROOT / "bench/g1.py"))["PROGRAM"]
HISTORY = """
(defparameter *bulk* (make-list 2200000 :initial-element 1))
(egcl-ext:gc :full t)
(egcl-ext:gc :full t)
(length *bulk*)
(setf *bulk* nil)
(egcl-ext:gc :full t)
(egcl-ext:gc :full t)
(defun gc-time () (getf (egcl-ext:memory-snapshot) :gc-pause-us))
(gc-time)
(write-line "PRESSURE" *error-output*)
"""
LOCALITY = """
(defun locality (run)
  (let ((keep (make-array 1024 :initial-element nil))
        (a (list 42)) (b (list 43)))
    (dotimes (i 8000)
      (let ((v (make-array 8192 :initial-element a)))
        (loop for j from run below 8192 by (* 2 run) do
          (dotimes (k run) (setf (svref v (+ j k)) b)))
        (setf (svref keep (mod i 1024)) v)))
    (every (lambda (v) (and (eq (svref v 0) a) (eq (svref v 8191) b)))
           keep)))
"""


def execute(program, **settings):
    env = dict(HOME="/nonexistent", PATH="/nonexistent", EGCL_GC_TRACE="1",
               EGCL_HEAP_MAX="1G", EGCL_GC="grove-verify")
    env.update(settings)
    p = subprocess.run([ROOT / "target/release/egcl"], text=True, capture_output=True,
                       env=env, input=program, timeout=180, check=True)
    return p.stdout.splitlines(), p.stderr


out, log = execute(HISTORY + PRESSURE + "(gc-time)\n")
assert out[-2] == "(T 7999)" and "2200000" in out, out
before = int(out[out.index("GC-TIME")+1])
delta = int(out[-1]) - before
pressure = log.split("PRESSURE\n")[-1]
durations = [int(x) for x in re.findall(r"duration_ns=(\d+)", pressure)]
assert "event=marked" in pressure and "satb_slice=1" in pressure, pressure[-1000:]
assert abs(sum(durations)//1000 - delta) <= 1, (sum(durations), delta)
assert "reason=node_budget" not in pressure
print("history", pressure.count("event=marked"), "marks,", delta, "us including standalone slices")

peaks = []
for width in (4096, 1):
    out, log = execute(LOCALITY + f"(locality {width})\n")
    assert out[-1] == "T" and "event=marked" in log, (out, log[-1000:])
    peaks.append(max(map(int, re.findall(r"graph_bytes=(\d+)", log))))
assert peaks[1] <= 2 * peaks[0], peaks
print("grouped and alternating peak graph bytes", *peaks)

out, log = execute(PRESSURE, EGCL_GROVE_POLICY="adaptive", EGCL_GROVE_PAUSE_US="1")
assert out[-1] == "(T 7999)" and "reason=pause_budget" in log, log[-1000:]
assert not re.search(r"\bmoved=[1-9]", log)
print("adaptive pause veto preserved the graph")

out, log = execute("""
(egcl-ext:gc :full t)
(egcl-thread:join-thread (egcl-thread:make-thread (lambda () 42)))
(egcl-ext:gc :full t)
""", EGCL_GC="grove-live-verify", EGCL_GC_WORKERS="4", EGCL_GC_VERIFY_PARALLEL="1")
assert "42" in out and "event=fallback reason=explicit_full" in log, (out, log[-1000:])
assert "event=disabled reason=parallel_mutators" in log and "grove_shutdown=1" in log
assert log.count("duration_ns=") == log.count("gc pause_us=")
after = log.split("grove_shutdown=1")[-1]
assert "paused_workers=4" in after and "event=start" not in after, after[-1000:]
print("explicit full, permanent switch and verified parallel major")
