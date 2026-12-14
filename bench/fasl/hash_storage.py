# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare hash growth, steady integer lookups and sparse RSS in fresh saved images."""
import argparse
import csv
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from alexandria import request


def measure(binary, home, hint, count):
    peak = home / "peak"
    cmd = ["/usr/bin/time", "-f", "%M", "-o", peak, binary.resolve()]
    env = dict(PATH="/nonexistent", HOME=str(home), LANG="C.UTF-8")
    with subprocess.Popen(cmd, cwd=home, env=env, stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
        try:
            request(p, "(find-package :babel)", "NIL")
            request(p, """(defun probe (h mask)
              (let ((s 0))
                (dotimes (i 524288 s)
                  (setf s (+ s (gethash (logand i mask) h))))))""", "PROBE")
            setup = request(p, f"""(progn
              (defparameter *table* (make-hash-table :size {hint}))
              (dotimes (i {count}) (setf (gethash i *table*) i))
              (hash-table-count *table*))""", str(count))
            form = f"(probe *table* {count-1})"
            expected = str((count - 1) * 262144)
            request(p, form, expected)
            lookup = request(p, form, expected)
        finally:
            p.stdin.close()
    if p.returncode:
        raise RuntimeError(p.returncode)
    return round(setup, 3), round(lookup, 3), int(peak.read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs=2, type=Path)
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("pair build hint count setup_ms lookup_ms peak_kib".split())
    rng = random.Random(2026)
    builds = list(zip(["before", "after"], args.binary))
    for pair in range(args.pairs):
        for hint, count in [(8, 64), (8, 65536), (1048576, 64)]:
            for name, binary in rng.sample(builds, 2):
                with tempfile.TemporaryDirectory() as directory:
                    result = measure(binary, Path(directory), hint, count)
                writer.writerow([pair, name, hint, count, *result])
                sys.stdout.flush()


if __name__ == "__main__":
    main()
