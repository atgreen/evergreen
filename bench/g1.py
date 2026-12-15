# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare EGCL heap pauses on Linux. Run after make release."""

import math
import os
import re
import statistics
import subprocess
import sys
import time

PROGRAM = """
(defun pressure (n)
  (let ((keep (make-array 1024 :initial-element nil)))
    (dotimes (i n)
      (let ((v (make-array 8192 :initial-element i)))
        (setf (svref v 0) v)
        (setf (svref keep (mod i 1024)) v)))
    (let ((v (svref keep (mod (1- n) 1024))))
      (list (eq v (svref v 0)) (svref v 1)))))
(pressure 8000)
"""


def run(binary, mode):
    start = time.monotonic()
    result = subprocess.run(
        ["/usr/bin/time", "-f", "rss_kib=%M", binary],
        env=dict(os.environ, EGCL_GC=mode, EGCL_GC_TRACE="1"),
        input=PROGRAM, text=True, capture_output=True, timeout=120,
    )
    seconds = time.monotonic() - start
    if result.returncode or result.stdout.splitlines()[-1:] != ["(T 7999)"]:
        raise RuntimeError((result.stdout, result.stderr))

    def samples(name):
        return [int(x) for x in re.findall(rf"\b{name}=([0-9]+)", result.stderr)]

    pauses = sorted(samples("pause_us"))
    if not pauses or (mode != "default" and not sum(samples("moved"))):
        raise RuntimeError("missing pause or evacuation evidence")
    percentiles = [pauses[math.ceil(p * len(pauses)) - 1] / 1000
                   for p in (0.50, 0.95, 0.99, 1.00)]
    return [seconds, samples("rss_kib")[0] / 1024, len(pauses), *percentiles,
            len(samples("mark_us")), sum(samples("moved")),
            sum(samples("wait_us")) / 1000, max(samples("graph_bytes"), default=0) / 2**20]


if __name__ == "__main__":
    binary = sys.argv[1] if len(sys.argv) > 1 else "target/release/egcl"
    print("mode seconds rss_MiB pauses p50_ms p95_ms p99_ms max_ms epochs "
          "moved wait_total_ms peak_graph_MiB")
    print("g1-verify", *run(binary, "g1-verify"), flush=True)
    trials = {"default": [], "g1": []}
    for i in range(4):
        for mode in list(trials)[::(-1)**i]:
            trials[mode].append(run(binary, mode))
    for mode, rows in trials.items():
        print(mode, *(round(statistics.median(col), 3) for col in zip(*rows)))
