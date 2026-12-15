# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare packing 100 simple or adjustable FASL sections in resident EGCL."""
import argparse
import csv
import random
import subprocess
import sys

from alexandria import request

BENCH = """(defun bench-pack (adjustable repeats)
  (let* ((v (if adjustable
                (make-array 640 :adjustable t :fill-pointer 512
                                :element-type '(unsigned-byte 8) :initial-element 33)
                (make-array 512 :element-type '(unsigned-byte 8) :initial-element 33)))
         (parts (make-array 100 :initial-element v)))
    (dotimes (i repeats t)
      (let ((out (egcl.xc::pack-fasl-sections parts)))
        (assert (= (length out) 51600))
        (assert (= (aref out 51599) 33))))))"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="+")
    parser.add_argument("--pairs", type=int, default=21)
    args = parser.parse_args()
    rng = random.Random(690)
    rows = csv.writer(sys.stdout, lineterminator="\n")
    rows.writerow(["sample", "binary", "adjustable", "repeats", "ms_per_file", "bytes"])
    for sample in range(args.pairs):
        order = rng.sample([0, 1], 2)
        for i in rng.sample(range(len(args.binary)), len(args.binary)):
            with subprocess.Popen([args.binary[i]], stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
                try:
                    request(p, BENCH, "BENCH-PACK")
                    # Keep the first large allocation burst outside either timed case.
                    request(p, "(bench-pack nil 200)", "T")
                    for flag in order:
                        value = "t" if flag else "nil"
                        request(p, f"(bench-pack {value} 5)", "T")
                        ms = request(p, f"(bench-pack {value} 200)", "T")
                        rows.writerow([sample, i, flag, 200, ms / 200, 51600])
                finally:
                    p.stdin.close()
                p.wait(timeout=30)
            if p.returncode:
                raise RuntimeError(p.returncode)


if __name__ == "__main__":
    main()
