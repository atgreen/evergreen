# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time EMG1 graphs containing one packed octet vector in resident EGCL."""
import argparse
import csv
import random
import subprocess
import sys

from alexandria import request

BENCH = """(defun bench-encode (n repeats)
  (let ((w (session-world (resident-session)))
        (v (make-array n :element-type '(unsigned-byte 8) :initial-element 33)))
    (dotimes (i repeats t)
      (let ((out (encode-metadata w v (make-hash-table :test #'equal))))
        (assert (= (length out) (+ n 13)))
        (assert (= (aref out (+ n 12)) 33))))))"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="+")
    parser.add_argument("--pairs", type=int, default=21)
    args = parser.parse_args()
    rng = random.Random(690)
    rows = csv.writer(sys.stdout, lineterminator="\n")
    rows.writerow(["sample", "binary", "octets", "repeats", "us_per_graph"])
    for sample in range(args.pairs):
        order = rng.sample([8, 16, 64, 512, 8193], 5)
        for i in rng.sample(range(len(args.binary)), len(args.binary)):
            with subprocess.Popen([args.binary[i]], stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
                try:
                    request(p, "(in-package :egcl.xc)", '"EGCL.XC"')
                    request(p, BENCH, "BENCH-ENCODE")
                    request(p, "(bench-encode 512 1000)", "T")
                    for n in order:
                        repeats = 100 if n == 8193 else 1000
                        ms = request(p, f"(bench-encode {n} {repeats})", "T")
                        rows.writerow([sample, i, n, repeats, ms * 1000 / repeats])
                finally:
                    p.stdin.close()
                p.wait(timeout=30)
            if p.returncode:
                raise RuntimeError(p.returncode)


if __name__ == "__main__":
    main()
