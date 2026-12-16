# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure a non-inlined three-argument call with two profiled EGCL builds and SBCL."""
import argparse
import csv
from pathlib import Path
import random
import statistics
import subprocess
import sys
import tempfile

from alexandria import DRIVER, SBCL, request

TARGET = """(defun prefix-target (a b c)
  (declare (ignore b c) (optimize (speed 3) (safety 1)))
  a)"""
CALLER = """(defun run-prefix (b n)
  (declare (notinline prefix-target) (optimize (speed 3) (safety 1)))
  (let ((s 0))
    (dotimes (i n s)
      (incf s (prefix-target (1+ i) b -1)))))"""


def measure(binary):
    cmd = [binary.resolve()] if binary else SBCL + ["--eval", DRIVER, "--quit"]
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile() as log:
        dump = Path(home) / "dump"
        env = None
        if binary:
            env = dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="background",
                       EGCL_PERF_MAP=str(Path(home) / "jit"), EGCL_PERF_JITDUMP=str(dump))
        with subprocess.Popen(cmd, env=env, stdin=-1, stdout=-1, stderr=log, bufsize=0) as p:
            def run():
                return request(p, "(run-prefix 7 1048576)", str(1048576 * 1048577 // 2))

            try:
                request(p, TARGET, "PREFIX-TARGET")
                request(p, CALLER, "RUN-PREFIX")
                for _ in range(190):
                    run()
                if binary:
                    data = dump.read_bytes()
                    for name in ("RUN-PREFIX", "PREFIX-TARGET"):
                        if f"T2:COMMON-LISP-USER::{name}\0".encode() not in data:
                            raise RuntimeError(f"{name} did not promote")
                return statistics.median(run() for _ in range(9))
            finally:
                p.stdin.close()
                try:
                    p.wait(30)
                except subprocess.TimeoutExpired:
                    p.kill()
                    raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--rounds", type=int, default=15)
    args = parser.parse_args()
    builds = {"before": args.before, "after": args.after, "sbcl": None}
    rng = random.Random(690)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["round", "order", "binary", "ms"])
    for i in range(args.rounds):
        for j, name in enumerate(rng.sample(list(builds), len(builds))):
            writer.writerow([i, j, name, measure(builds[name])])
            sys.stdout.flush()


if __name__ == "__main__":
    main()
