# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure launch through exit for one checked evaluation on Linux."""
import argparse
import csv
import os
from pathlib import Path
import resource
import statistics
import subprocess
import sys
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cpu", type=int)
parser.add_argument("egcl", type=Path)
parser.add_argument("sbcl", type=Path)
args = parser.parse_args()
os.sched_setaffinity(0, {args.cpu})
commands = {
    "egcl": [args.egcl.resolve(), "--no-init", "--eval", "(+ 3 4)"],
    "sbcl": [args.sbcl.resolve(), "--noinform", "--no-sysinit", "--no-userinit",
             "--non-interactive", "--eval", '(format t "~D~%" (+ 3 4))'],
}
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow(["pair", "cpu", "lisp", "elapsed_ns", "minor_faults"])
times = {name: [] for name in commands}
with tempfile.TemporaryDirectory() as work:
    for pair in range(-1, 16):
        for name in (reversed(commands) if pair % 2 else commands):
            faults = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt
            start = time.monotonic_ns()
            p = subprocess.run(commands[name], cwd=work, input=b"", capture_output=True,
                               env={"PATH": "/nonexistent", "HOME": work}, timeout=30)
            elapsed = time.monotonic_ns() - start
            faults = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt - faults
            if p.returncode or p.stderr or p.stdout != b"7\n":
                raise RuntimeError(p)
            if pair >= 0:
                times[name].append(elapsed)
                writer.writerow([pair, args.cpu, name, elapsed, faults])
for name, values in times.items():
    print(name, "median ms", statistics.median(values) / 1e6, file=sys.stderr)
