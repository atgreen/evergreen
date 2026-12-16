# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare two adaptive EGCL bundles with optimized SBCL on REPL-defined readers."""
import argparse
import csv
from pathlib import Path
import random
import statistics
import subprocess
import sys
import tempfile

from alexandria import DRIVER, SBCL, request


def measure(binary, optional):
    sbcl = binary is None
    cmd = SBCL + ["--eval", DRIVER, "--quit"] if sbcl else [binary.resolve()]
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile() as log:
        env = None if sbcl else dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="adaptive")
        with subprocess.Popen(cmd, cwd=home, env=env, stdin=-1, stdout=-1, stderr=log, bufsize=0) as p:
            try:
                request(p, "(defstruct reader-record pad item)", "READER-RECORD")
                request(p, "(defparameter *rec* (make-reader-record :pad 8 :item 9))", "*REC*")
                params = "x &optional (bias 0)" if optional else "x"
                fields = "(+ (reader-record-pad x) (reader-record-item x))"
                result = f"(+ {fields} bias)" if optional else fields
                request(p, f"""(defun dynamic-row ({params})
                  (declare (optimize (speed 3) (safety 1)))
                  {result})""", "DYNAMIC-ROW")
                if optional:
                    request(p, "(dynamic-row *rec* 5)", "22")
                request(p, """(defun sum-many (x n)
                  (declare (optimize (speed 3) (safety 1)))
                  (let ((sum 0)) (dotimes (i n sum) (incf sum (dynamic-row x)))))""", "SUM-MANY")

                def sample():
                    return request(p, "(sum-many *rec* 1048576)", "17825792")

                for _ in range(40):
                    sample()
                for phase in ("before", "after"):
                    if not sbcl:
                        for name in ("dynamic-row", "sum-many"):
                            request(p, f"(egcl-ext:function-tier '{name})", "2")
                    if phase == "before":
                        times = [sample() for _ in range(20)]
                p.stdin.close()
                if p.wait(30):
                    raise RuntimeError(p.returncode)
                return statistics.median(times[-9:])
            finally:
                if p.poll() is None:
                    p.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--pairs", type=int, default=13)
    parser.add_argument("--optional", action="store_true", help="add an omitted optional bias")
    args = parser.parse_args()
    rng = random.Random(7)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["pair", "order", "before_ms", "after_ms", "sbcl_ms"])
    binaries = {"c": args.before, "p": args.after, "s": None}
    for i in range(args.pairs):
        order = "".join(rng.sample(list(binaries), 3))
        times = {key: measure(binaries[key], args.optional) for key in order}
        writer.writerow([i, order, times["c"], times["p"], times["s"]])
        sys.stdout.flush()
