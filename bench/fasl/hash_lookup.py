# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare GETHASH hits and misses on the same dense fixnum keys."""
import argparse
import csv
import random
import subprocess
import sys
from pathlib import Path

from alexandria import request


def measure(binary, order):
    with subprocess.Popen([binary], stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
        try:
            request(p, "(defparameter *lookup-table* (make-hash-table :test 'eql :size 4096))",
                    "*LOOKUP-TABLE*")
            request(p, "(dotimes (i 4096) (setf (gethash i *lookup-table*) (1+ i)))", "NIL")
            request(p, """(defun run-lookups (table base n)
              (let ((sum 0))
                (dotimes (i n sum)
                  (incf sum (gethash (+ base (logand i 4095)) table -1)))))""", "RUN-LOOKUPS")
            times = {}
            for base in order:
                expected = "2148007936" if base == 0 else "-1048576"
                times[base] = request(p, f"(run-lookups *lookup-table* {base} 1048576)", expected)
        finally:
            p.stdin.close()
    if p.returncode:
        raise RuntimeError(p.returncode)
    return times


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs=2)
    args = parser.parse_args()
    rng = random.Random(690)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["pair", "order", "binary", "first", "hit_ms", "miss_ms"])
    for pair in range(21):
        order = [0, 4096] if pair % 2 == 0 else [4096, 0]
        for index, side in enumerate(rng.sample([0, 1], 2)):
            times = measure(args.binary[side].resolve(), order)
            writer.writerow([pair, index, ("before", "after")[side],
                             "miss" if order[0] else "hit", times[0], times[4096]])
            sys.stdout.flush()
