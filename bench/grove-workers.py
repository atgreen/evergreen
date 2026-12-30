# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Paused collection scaling. One Lisp mutator, independent rooted lists."""
import csv
import os
import re
import statistics
import subprocess
import sys

PROGRAM = """
(defparameter *trees* (make-array 16384 :initial-element nil))
(dotimes (i 16384) (setf (svref *trees* i) (make-list 128 :initial-element i)))
(egcl-ext:gc :full t)
(egcl-ext:gc :full t)
(write-line "READY" *error-output*)
(dotimes (i 10) (egcl-ext:gc :full t))
(loop for i below 16384 always
   (let ((v (svref *trees* i))) (and (= (length v) 128) (= (car v) i))))
"""


def run(count):
    env = dict(os.environ, EGCL_GC_WORKERS=str(count), EGCL_GC_TRACE="1",
               EGCL_HEAP_MAX="1G", EGCL_GC="timber")
    env.pop("EGCL_GC_VERIFY_PARALLEL", None)
    result = subprocess.run(["target/release/egcl"], env=env, input=PROGRAM,
                            text=True, capture_output=True, timeout=90, check=True)
    _, ready, trace = result.stderr.partition("READY\n")
    if not ready or result.stdout.splitlines()[-1:] != ["T"]:
        raise RuntimeError((result.stdout[-500:], result.stderr[-500:]))

    def metric(field):
        return [int(x)/1000 for x in re.findall(rf"\b{field}=(\d+)", trace)][:10]

    pauses = metric("pause_us")
    if len(pauses) != 10 or (count > 1 and trace.count(f"paused_workers={count} ") < 10):
        raise RuntimeError(trace[-1000:])
    return [count, statistics.median(pauses), max(pauses),
            sum(metric("parallel_mark_us")) if count > 1 else "",
            sum(metric("parallel_sweep_us")) if count > 1 else ""]


if __name__ == "__main__":
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["workers", "median_ms", "max_ms", "mark_total_ms", "sweep_total_ms"])
    for n in (1, 2, 4, 8, 8, 4, 2, 1):
        writer.writerow(run(n))
        sys.stdout.flush()
