# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare EGCL heap pauses on Linux. Run after make release."""

import argparse
import math
import os
import re
import statistics
import subprocess
import time

PHASES = ("remark", "sweep", "reindex", "rank", "evacuation", "snapshot")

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


ALIASES = """
(defun ref-pressure (n)
  (let ((keep (make-array 512 :initial-element nil)))
    (dotimes (i n)
      (let* ((pair (cons i nil)) (v (make-array 4096 :initial-element pair)))
        (setf (cdr pair) v)
        (setf (svref keep (mod i 512)) v)))
    (dotimes (j 512 t)
      (let* ((v (svref keep j)) (p (svref v 2047)))
        (unless (and (eq (cdr p) v) (eq p (svref v 4095))
                     (= (car p) (+ j (- n 512))))
          (return nil))))))
(ref-pressure 6144)
"""


def run(binary, mode, aliases=False):
    start = time.monotonic()
    result = subprocess.run(
        ["/usr/bin/time", "-f", "rss_kib=%M", binary],
        env=dict(os.environ, EGCL_GC=mode, EGCL_GC_TRACE="1"),
        input=ALIASES if aliases else PROGRAM, text=True, capture_output=True, timeout=120,
    )
    seconds = time.monotonic() - start
    expected = "T" if aliases else "(T 7999)"
    if result.returncode or result.stdout.splitlines()[-1:] != [expected]:
        raise RuntimeError((result.stdout, result.stderr))

    def samples(name):
        return [int(x) for x in re.findall(rf"\b{name}=([0-9]+)", result.stderr)]

    pauses = sorted(samples("pause_us"))
    if not pauses or (mode != "timber" and not sum(samples("moved"))):
        raise RuntimeError("missing pause or evacuation evidence")
    percentiles = [pauses[math.ceil(p * len(pauses)) - 1] / 1000
                   for p in (0.50, 0.95, 0.99, 1.00)]
    # Extra small slices change the percentile population. Also compare
    # ordinary collections alone, and include every slice in total time.
    ordinary = sorted(int(x) for x in re.findall(r"^gc pause_us=(\d+)$", result.stderr, re.M))
    slices = [int(x) for x in re.findall(r"^gc pause_us=(\d+) satb_slice=1$", result.stderr, re.M)]
    if not ordinary or len(ordinary) + len(slices) != len(pauses):
        raise RuntimeError("missing or unrecognized collector timing")
    totals = [sum(samples(name + "_us")) / 1000 for name in PHASES]
    return [seconds, samples("rss_kib")[0] / 1024, len(pauses), *percentiles,
            len(samples("mark_us")), sum(samples("moved")),
            sum(samples("wait_us")) / 1000, max(samples("graph_bytes"), default=0) / 2**20,
            *totals, len(slices), max(slices, default=0) / 1000,
            ordinary[math.ceil(.99 * len(ordinary)) - 1] / 1000,
            sum(pauses) / 1000, sum(samples("deletions")), sum(samples("snapshot_cancelled"))]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", default="target/release/egcl")
    parser.add_argument("--aliases", action="store_true", help="fill vectors with repeated references")
    parser.add_argument("--baseline", help="compare Grove against a baseline using the legacy g1 selector")
    parser.add_argument("--runs", type=int, default=4)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("runs must be positive")
    print("mode seconds rss_MiB pauses p50_ms p95_ms p99_ms max_ms epochs "
          "moved wait_total_ms peak_graph_MiB",
          *(name + "_total_ms" for name in PHASES),
          "slices max_slice_ms ordinary_p99_ms total_pause_ms deletions cancelled")
    print("grove-verify", *run(args.binary, "grove-verify", args.aliases), flush=True)
    control = ("baseline", args.baseline, "g1") if args.baseline else ("timber", args.binary, "timber")
    configs = [control, ("grove", args.binary, "grove")]
    trials = {name: [] for name, _, _ in configs}
    for i in range(args.runs):
        for name, binary, mode in configs[::(-1)**i]:
            trials[name].append(run(binary, mode, args.aliases))
    for mode, rows in trials.items():
        print(mode, *(round(statistics.median(col), 3) for col in zip(*rows)))
