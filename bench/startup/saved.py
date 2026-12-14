# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Alternate saved ASDF executables and check each response through exit."""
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
parser.add_argument("before", type=Path)
parser.add_argument("after", type=Path)
parser.add_argument("--evergreen", action="store_true",
                    help="before is the original Evergreen CLI with a banner and prompts")
args = parser.parse_args()
os.sched_setaffinity(0, {args.cpu})
programs = [args.before.resolve(), args.after.resolve()]
times = [[], []]
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow(["pair", "cpu", "version", "elapsed_ns", "minor_faults"])
with tempfile.TemporaryDirectory() as work:
    for pair in range(-1, 16):
        for index in ((1, 0) if pair % 2 else (0, 1)):
            source = b"(asdf:asdf-version)\n" if pair < 0 else b"(+ 3 4)\n"
            original = args.evergreen and index == 0
            command = [programs[index]] + (["--no-init"] if original else [])
            faults = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt
            start = time.monotonic_ns()
            p = subprocess.run(command, cwd=work, input=source, capture_output=True,
                               env={"PATH": "/nonexistent", "HOME": work}, timeout=30)
            elapsed = time.monotonic_ns() - start
            faults = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt - faults
            expected = b'"3.3.7"\n' if pair < 0 else b"7\n"
            if original:
                if (p.returncode or p.stderr.strip() != b"CL-USER> CL-USER>"
                        or not p.stdout.startswith(b"Evergreen Common Lisp ")
                        or p.stdout.rstrip().splitlines()[-1] != expected.strip()):
                    raise RuntimeError(p)
            elif p.returncode or p.stderr or p.stdout != expected:
                raise RuntimeError(p)
            if pair >= 0:
                times[index].append(elapsed)
                writer.writerow([pair, args.cpu, ("before", "after")[index], elapsed, faults])
print("Median ms", *(statistics.median(t) / 1e6 for t in times), file=sys.stderr)
print("Median paired ratio", statistics.median(b / a for a, b in zip(*times)), file=sys.stderr)
