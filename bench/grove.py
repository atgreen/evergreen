# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare the same release image across GC plans. Linux, GNU time."""
import argparse
import csv
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time

from g1 import ALIASES, PROGRAM

LISTS = """
(defun rotate-lists ()
  (let ((keep (make-array 4 :initial-element nil)))
    (dotimes (i 80)
      (setf (svref keep (mod i 4)) (make-list 100000 :initial-element i)))
    (loop for j below 4 always
          (let ((l (svref keep j)))
            (and (= (length l) 100000) (= (car (last l)) (+ j 76)))))))
(rotate-lists)
"""

MUTATION = """
(defclass node () ((payload :accessor payload :initform nil)))
(defun rotate-payloads ()
  (let ((keep (make-array 512 :initial-element nil)))
    (dotimes (j 512) (setf (svref keep j) (make-instance 'node)))
    (dotimes (i 8192)
      (let* ((item (svref keep (mod i 512)))
             (v (make-array 4096 :initial-element item)))
        (setf (svref v 0) i (payload item) v)))
    (loop for j below 512 always
          (let* ((item (svref keep j)) (v (payload item)))
            (and (eq item (svref v 4095)) (= (svref v 0) (+ j 7680)))))))
(rotate-payloads)
"""

# Run from the repository root. Exercise native compilation, loading and
# repeated sparse retention of promoted strings on the restored REPL heap.
STRINGS = """
(compile-file "bench/apps/leaf-sparse.lisp" :output-file "@FASL@")
(load "@FASL@")
(dotimes (i 60) (retain-samples i))
(every (lambda (s) (equal s "aaaaaaaa")) *retain*)
"""

WORKLOADS = {"integers": (PROGRAM, "(T 7999)"), "aliases": (ALIASES, "T"),
             "lists": (LISTS, "T"), "clos": (MUTATION, "T"), "strings": (STRINGS, "T")}
PLANS = ("timber", "grove", "grove-mark", "grove-live", "adaptive")


def utilization(intervals, window):
    """Least fraction of any window outside GC, for serial, disjoint pauses."""
    # Maximum intersection occurs at a pause start or a pause end minus window.
    def worst(spans):
        total = peak = j = 0
        for a, b in spans:
            while j < len(spans) and spans[j][0] < a + window:
                total += spans[j][1] - spans[j][0]
                j += 1
            peak = max(peak, total - max(0, spans[j-1][1] - a - window))
            total -= b - a
        return peak
    reverse = [(-b, -a) for a, b in reversed(intervals)]
    return max(0, 1 - max(worst(intervals), worst(reverse)) / window)


def run(args, name, plan, verify=False):
    source, expected = WORKLOADS[name]
    mode = "grove" if plan == "adaptive" else plan
    if verify:
        mode += "-verify"
    env = dict(os.environ, EGCL_GC=mode, EGCL_HEAP_MAX=args.heap,
               EGCL_GC_WORKERS=str(args.workers),
               EGCL_GROVE_POLICY="adaptive" if plan == "adaptive" else "fixed")
    env.pop("EGCL_GROVE_PAUSE_US", None)
    env.pop("EGCL_GC_VERIFY_PARALLEL", None)
    env.pop("EGCL_GC_TRACE", None)
    if not args.no_trace or verify:
        env["EGCL_GC_TRACE"] = "1"
    with tempfile.TemporaryDirectory() as tmp:
        source = source.replace("@FASL@", os.path.join(tmp, "samples.fasl"))
        start = time.monotonic()
        result = subprocess.run(["/usr/bin/time", "-f", "rss=%M user=%U sys=%S", args.binary],
                                env=env, text=True, capture_output=True, input=source, timeout=180)
        wall = time.monotonic() - start
    trace = result.stderr
    if (result.returncode or result.stdout.splitlines()[-1:] != [expected]
            or (name == "strings" and "; wrote " not in result.stdout)):
        raise RuntimeError((name, mode, result.stdout[-500:], trace[-1200:]))
    rss, user, system = re.search(r"rss=(\d+) user=([.\d]+) sys=([.\d]+)", trace).groups()
    row = dict(wall_s=wall, cpu_s=float(user)+float(system), rss_mib=int(rss)/1024)
    if args.no_trace and not verify:
        return row

    def values(field):
        return [int(n) for n in re.findall(rf"\b{field}=(\d+)", trace)]

    intervals = [(int(s), int(s)+int(ns)/1000)
                 for s, ns in re.findall(r"gc start_us=(\d+) duration_ns=(\d+)", trace)]
    pauses = values("pause_us")
    marks = len(values("mark_us"))
    if not pauses or len(intervals) != len(pauses):
        raise RuntimeError(("incomplete pause timing", name, mode, trace[-600:]))
    # Pure cons churn may hit the admission limit on every epoch. Keep
    # that result separate from a completed graph trace or a disabled GC.
    refusals = trace.count("event=fallback reason=node_budget")
    budget_only = name == "lists" and plan in ("grove", "grove-mark", "adaptive") and (
        not marks and refusals > 0 and refusals == trace.count("event=start"))
    if plan != "timber" and ((not marks and not budget_only) or "event=disabled" in trace):
        raise RuntimeError(("no sustained Grove coverage", name, mode, trace[-600:]))
    if plan == "grove-live" and (not values("live_us") or any(values("graph_bytes"))):
        raise RuntimeError("live tracing unexpectedly built a graph or did not complete")
    if plan == "grove-mark" and ((marks and not values("snapshot_us")) or any(values("moved"))):
        raise RuntimeError("mark-only control did not capture or moved old objects")
    row.update(max_ms=max(pauses)/1000, total_ms=sum(pauses)/1000,
               capture_ms=sum(values("snapshot_us"))/1000, live_ms=sum(values("live_us"))/1000,
               wait_ms=sum(values("wait_us"))/1000, move_ms=sum(values("evacuation_us"))/1000,
               graph_mib=max(values("graph_bytes"), default=0)/2**20,
               marks=marks, fallbacks=trace.count("event=fallback"), moved=sum(values("moved")),
               mmu50=utilization(intervals, 50000), mmu100=utilization(intervals, 100000))
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default="target/release/egcl")
    parser.add_argument("--runs", type=int, default=4)
    parser.add_argument("--heap", default="1G")
    parser.add_argument("--workers", type=int, default=1)
    parser.add_argument("--no-trace", action="store_true", help="time uninstrumented runs")
    parser.add_argument("--plans", nargs="+", choices=PLANS, default=PLANS)
    parser.add_argument("--workloads", nargs="+", choices=WORKLOADS, default=list(WORKLOADS))
    args = parser.parse_args()
    if args.runs < 1 or not 1 <= args.workers <= 16:
        parser.error("runs must be positive and workers between 1 and 16")
    writer = None
    for name in args.workloads:
        trials = {plan: [] for plan in args.plans}
        for plan in trials:
            if plan != "timber":
                run(args, name, plan, verify=True)
        for i in range(args.runs):
            for plan in args.plans[::(-1)**i]:
                trials[plan].append(run(args, name, plan))
        for plan, rows in trials.items():
            data = dict(workload=name, plan=plan, heap=args.heap, workers=args.workers, runs=args.runs)
            data.update({k: round(statistics.median(row[k] for row in rows), 4) for k in rows[0]})
            if writer is None:
                writer = csv.DictWriter(sys.stdout, data.keys(), lineterminator="\n")
                writer.writeheader()
            writer.writerow(data)
        sys.stdout.flush()


if __name__ == "__main__":
    main()
