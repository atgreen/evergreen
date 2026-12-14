# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Alternate fresh processes on one CPU. Measure only invocation."""
import os
import re
import statistics
import subprocess
import sys

cpu = int(sys.argv[1]) if len(sys.argv) > 1 else min(os.sched_getaffinity(0))
os.sched_setaffinity(0, {cpu})
source = sys.argv[2] if len(sys.argv) > 2 else "bench/fib/fib.lisp"


def egcl():
    p = subprocess.run(["target/release/egcl", "--tier", "allocated", "--trace",
                        "--entry", "fib", "--script", source, "37"],
                       text=True, capture_output=True, check=True)
    assert p.stdout.strip() == "24157817" and "deoptimizations=0 " in p.stderr
    return [int(t) / 1e6 for t in re.search(r"invoke-ns=(\d+) invoke-cpu-ns=(\d+)", p.stderr).groups()]


def sbcl():
    form = """(let* ((start (get-internal-real-time)) (cpu (get-internal-run-time))
                     (v (fib 37)) (used (- (get-internal-run-time) cpu))
                     (end (get-internal-real-time)))
                (assert (= 24157817 v))
                (dolist (ticks (list (- end start) used))
                  (format t "~D " (round (* 1000000000 ticks)
                                         internal-time-units-per-second))))"""
    return [int(t) / 1e6 for t in subprocess.check_output(["sbcl", "--noinform", "--no-sysinit",
               "--no-userinit", "--non-interactive", "--load", source,
               "--eval", form]).split()]


print("pair,cpu,egcl_ms,sbcl_ms,egcl_cpu_ms,sbcl_cpu_ms", flush=True)
ratios = []
for i in range(10):
    times = {f: f() for f in ((egcl, sbcl) if i % 2 == 0 else (sbcl, egcl))}
    ratio = times[egcl][1] / times[sbcl][1]
    ratios.append(ratio)
    print(i, cpu, *(round(times[f][k], 3) for k in (0, 1) for f in (egcl, sbcl)), sep=",", flush=True)
print("Median paired ratio", statistics.median(ratios), file=sys.stderr)
