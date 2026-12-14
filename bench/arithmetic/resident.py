# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure a T1 caller of a saved UIOP function in three compilation modes."""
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


def measure(mode, work):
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
            assert call("(timed 10000 7)") == "1280007"
            times = []
            for _ in range(5):
                start = time.perf_counter_ns()
                value = call("(timed 2000000 7)")
                times.append((time.perf_counter_ns() - start) / 2_000_000)
                assert value == "256000007", value
            assert call(f"(egcl-ext:function-tier '{fn})") == ("1" if mode == "t1" else "2")
            proc.communicate(":quit\n", timeout=30)
            assert proc.returncode == 0
            return median(times)
        finally:
            if proc.poll() is None:
                proc.kill()


os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
rng = random.Random(73)
modes = ["generic", "guarded", "t1"]
rows = []
for _ in range(8):
    rng.shuffle(modes)
    with tempfile.TemporaryDirectory() as work:
        row = {mode: measure(mode, Path(work)) for mode in modes}
    print(row, flush=True)
    rows.append(row)
print("Median ns/iteration", {mode: median(row[mode] for row in rows) for mode in modes})
print("Median paired guarded/generic", median(row["guarded"] / row["generic"] for row in rows))
