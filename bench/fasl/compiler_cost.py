# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare COMPILE-FILE separately from ASDF planning and dependency loads."""
import argparse
import csv
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from alexandria import DRIVER, SBCL, request

MEASURE = """(defun measure-file (n)
  (dotimes (i n t)
    (unless (compile-file "sample.lisp" :output-file "out.fasl" :verbose nil :print nil)
      (error "Compilation failed"))))"""


def sample_text(case, constants=False, loops=False):
    if loops:
        return "".join(f"(defun probe-{i} (n) (loop for i below n sum i))\n" for i in range(case))
    if constants:
        return "".join(f"(defconstant +probe-{i}+ {i})\n" for i in range(case))
    if isinstance(case, int):
        return "".join(f"(defun probe-{i} (x) (+ x {i + 1}))\n" for i in range(case))
    # Each comment line has 64 UTF-8 bytes, including its terminator.
    if case == "empty":
        return ""
    payload = {"ascii": "a" * 62, "mixed": "abcéλ🌲" * 5 + "x" * 7}[case]
    return (";" + payload + "\n") * 1024


def measure(binary, order, constants=False, loops=False, *, sbcl=SBCL):
    cmd = [*sbcl, "--eval", "(require :asdf)", "--eval", DRIVER, "--quit"] if binary == "sbcl" else [
        Path(binary).resolve()]
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "sample.lisp"
        output = Path(tmp) / "out.fasl"
        with subprocess.Popen(cmd, cwd=tmp, stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
            try:
                request(p, MEASURE, "MEASURE-FILE")
                source.write_text("(defun warmup (x) (+ x 1))\n")
                request(p, "(measure-file 1)", "T")
                for n in order:
                    source.write_bytes(sample_text(n, constants, loops).encode("utf-8"))
                    output.unlink()
                    repeats = 10 if n in (0, 1, "empty") else 3
                    ms = request(p, f"(measure-file {repeats})", "T")
                    yield n, repeats, round(ms / repeats, 4), output.stat().st_size
            finally:
                p.stdin.close()
            p.wait(timeout=30)
        if p.returncode:
            raise RuntimeError(p.returncode)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="+", help="paths to EGCL binaries or sbcl")
    parser.add_argument("--pairs", type=int, default=21)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--loops", action="store_true", help="compile extended LOOP forms")
    mode.add_argument("--constants", action="store_true", help="compile integer DEFCONSTANT forms")
    mode.add_argument("--source", action="store_true",
                      help="compile empty and 64 KiB comment files to isolate source costs")
    args = parser.parse_args()
    cases = ["empty", "ascii", "mixed"] if args.source else [0, 1, 20, 100]
    rng = random.Random(690)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["sample", "binary", "source" if args.source else "definitions", "repeats", "ms_per_file", "bytes"])
    for sample in range(args.pairs):
        order = rng.sample(cases, len(cases))
        for i in rng.sample(range(len(args.binary)), len(args.binary)):
            for row in measure(args.binary[i], order, args.constants, args.loops):
                writer.writerow([sample, i, *row])
            sys.stdout.flush()
