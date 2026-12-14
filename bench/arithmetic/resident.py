# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure a resident caller of a saved UIOP function in three compilation modes."""
import argparse
import os
from pathlib import Path
import random
import select
from statistics import median
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
fn = "uiop/launch-program::%signal-to-exit-code"


def measure(mode, work, saved_caller):
    env = dict(PATH="/nonexistent", HOME=str(work))
    if mode != "t1":
        env["EGCL_AUTO_T2"] = "background"
    trace = work / "trace"
    with trace.open("w") as err, subprocess.Popen(
            [binary], cwd=work, env=env, text=True, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=err) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            if not select.select([proc.stdout], [], [], 30)[0]:
                raise TimeoutError(form)
            value = proc.stdout.readline().strip()
            if not value:
                raise RuntimeError(trace.read_text()[:500])
            return value

        try:
            caller = "loop-worker::signal-loop" if saved_caller else "timed"
            if not saved_caller:
                assert call(f"(defun timed (n x) (dotimes (i n x) (setq x ({fn} x))))") == "TIMED"
            # The first input stays below the 256-sample threshold. The
            # second reaches the same heat in both T2 training cohorts.
            operand = "1.5" if mode == "generic" else "7"
            assert call(f"(loop repeat 4096 do ({fn} 7))") == "NIL"
            assert call(f"(loop repeat 12288 do ({fn} {operand}))") == "NIL"
            if mode != "t1":
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    if time.monotonic() >= deadline:
                        raise TimeoutError(trace.read_text()[:500])
                    time.sleep(0.01)
                guarded = any(line.startswith("T2-guards\t") and fn.upper() in line
                              for line in trace.read_text().splitlines())
                assert guarded == (mode == "guarded")
            if saved_caller and mode != "t1":
                assert call(f"({caller} 20000 7)") == "2560007"
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{caller})") != "2":
                    if time.monotonic() >= deadline:
                        raise TimeoutError(trace.read_text()[:500])
                    time.sleep(0.01)
            assert call(f"({caller} 10000 7)") == "1280007"
            # First field of Linux schedstat is time on CPU in ns for
            # this task only. The worker and Python driver are excluded.
            stat = Path(f"/proc/{proc.pid}/task/{proc.pid}/schedstat")

            def cpu_ns():
                return int(stat.read_text().split()[0])

            times, cpu = [], []
            for _ in range(5):
                before = cpu_ns()
                start = time.perf_counter_ns()
                value = call(f"({caller} 2000000 7)")
                times.append((time.perf_counter_ns() - start) / 2_000_000)
                cpu.append((cpu_ns() - before) / 2_000_000)
                assert value == "256000007", value
            assert call(f"(egcl-ext:function-tier '{fn})") == ("1" if mode == "t1" else "2")
            if saved_caller:
                assert call(f"(egcl-ext:function-tier '{caller})") == ("1" if mode == "t1" else "2")
            proc.communicate(":quit\n", timeout=30)
            assert proc.returncode == 0
            return median(times), median(cpu)
        finally:
            if proc.poll() is None:
                proc.kill()


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--saved-caller", action="store_true",
                    help="use a --preload tests/asdf/loop-worker.lisp build")
args = parser.parse_args()
os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
rng = random.Random(73)
modes = ["generic", "guarded", "t1"]
rows = []
for _ in range(8):
    rng.shuffle(modes)
    with tempfile.TemporaryDirectory() as work:
        row = {mode: measure(mode, Path(work), args.saved_caller) for mode in modes}
    print(row, flush=True)
    rows.append(row)
for i, clock in enumerate(("wall", "main thread CPU")):
    print(clock, "ns/iteration", {mode: median(row[mode][i] for row in rows) for mode in modes})
    for control in ("generic", "t1"):
        print(clock, f"paired guarded/{control}",
              median(row["guarded"][i] / row[control][i] for row in rows))
