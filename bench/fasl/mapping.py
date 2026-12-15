# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise runtime sequence calls with a dynamic operator and callback."""
import csv
import random
import subprocess
import sys

from alexandria import DRIVER, SBCL, request


def trial(binary, cases):
    command = [*SBCL, "--eval", DRIVER, "--quit"] if binary == "sbcl" else [binary]
    with subprocess.Popen(command, stdin=-1, stdout=-1, bufsize=0) as process:
        try:
            request(process, "(defparameter *xs* (make-array 10000 :initial-element 7))", "*XS*")
            request(process, "(defun probe (op f xs n) (let ((total 0)) "
                    "(dotimes (i n total) "
                    "(when (funcall op f xs) (incf total)))))", "PROBE")
            request(process, "(defun discard (f xs) (map nil f xs))", "DISCARD")
            request(process, "(defun yes (x) (= x 7))", "YES")
            request(process, "(defun no (x) (= x 8))", "NO")
            for op, fn in cases:
                def run(n):
                    return request(process, f"(probe #'{op} #'{fn} *xs* {n})",
                                   str(n if op == 'every' else 0))
                run(2)
                yield op, run(50)
        finally:
            process.stdin.close()
        if process.wait(timeout=30):
            raise RuntimeError(process.returncode)


if __name__ == "__main__":
    before, after = sys.argv[1:]
    rng = random.Random(2026)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["sample", "binary", "operation", "ms"])
    for sample in range(21):
        cases = [("discard", "yes"), ("every", "yes"), ("some", "no")]
        rng.shuffle(cases)
        for name, binary in rng.sample([("before", before), ("after", after), ("sbcl", "sbcl")], 3):
            for op, ms in trial(binary, cases):
                writer.writerow([sample, name, op, ms])
            sys.stdout.flush()
