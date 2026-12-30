#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare T1 bytes and wall time to a first checked result, in alternating order."""
import argparse
from pathlib import Path
import re
import statistics
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument("binaries", type=Path, nargs="+")
parser.add_argument("--samples", type=int, default=6)
args = parser.parse_args()
forms = """
(defun tiny-add (x y) (+ x y))
(defun tiny-bounded (x y)
  (declare (type (integer 0 1023) x y) (optimize (speed 3) (safety 1)))
  (+ x y))
(defun tiny-call (x) (declare (notinline tiny-add)) (tiny-add x 1))
(defun tiny-loop (n) (let ((s 0)) (dotimes (i n s) (incf s i))))
(list (tiny-add 2 3) (tiny-bounded 2 3) (tiny-call 4) (tiny-loop 5))
"""
disassembly = "(mapc #'disassemble '(tiny-add tiny-bounded tiny-call tiny-loop))\n"


def run(binary, source):
    return subprocess.run([binary.resolve(), "--no-init", "--noinform"], input=source,
                          capture_output=True, text=True, timeout=30, check=True).stdout


for binary in args.binaries:
    code = run(binary, forms + disassembly)
    sizes = re.findall(r"::(TINY-\w+) T1 [^\n]*?\((\d+) bytes\)", code)
    assert len(sizes) == 4, code[:300]
    print(binary, dict(sizes))

for label, source in [("startup", "(+ 2 3)\n"), ("startup and four definitions", forms)]:
    samples = {binary: [] for binary in args.binaries}
    for i in range(args.samples):
        for binary in args.binaries[::1 if i % 2 == 0 else -1]:
            start = time.monotonic_ns()
            output = run(binary, source)
            elapsed = (time.monotonic_ns() - start) / 1e6
            assert output.splitlines()[-1] == ("5" if label == "startup" else "(5 5 5 10)"), output
            samples[binary].append(elapsed)
    for binary, times in samples.items():
        print(binary, label, f"{statistics.median(times):.1f} ms median",
              f"({min(times):.1f} to {max(times):.1f})")
