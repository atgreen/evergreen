# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure whole-process CPU and latency, including worker shutdown."""
import argparse
import csv
from pathlib import Path
import resource
import subprocess
import sys
import tempfile
import time

from alexandria import ROOT, request
from phases import CHECK, cache
from promotion import cpu as thread_cpu

LOOP = "loop-worker::accumulate-step"


def cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def run(binary, home, policy, workload):
    env = dict(HOME=home, PATH="/nonexistent", EGCL_TRACE_ENTRY_COST="1")
    if workload == "babel":
        registry = ROOT / "build/babel-ports/ocicl"
        env.update(LANG="C.UTF-8",
                   CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    if policy != "t1":
        env["EGCL_AUTO_T2"] = "adaptive"
        env["EGCL_WORKER_START"] = policy
    with tempfile.TemporaryFile(mode="w+") as log:
        before = cpu()
        start = time.monotonic_ns()
        with subprocess.Popen([binary], cwd=home, env=env, stdin=-1, stdout=-1,
                              stderr=log, bufsize=0) as proc:
            try:
                overlap = 0
                if workload == "tiny":
                    elapsed = request(proc, "(+ 3 4)", "7")
                elif workload == "babel":
                    request(proc, "(find-package :babel)", "NIL")
                    initial = thread_cpu(proc)
                    elapsed = request(proc, "(asdf:load-system :babel)", "T")
                    final = thread_cpu(proc)
                    overlap = sum(t - initial.get(tid, 0) for tid, t in final.items() if tid != proc.pid)
                    request(proc, CHECK, "T")
                else:
                    elapsed = request(proc, f"({LOOP} 100000000 7 3)", "300000007")
                proc.communicate(timeout=60)
                assert proc.returncode == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
        wall = (time.monotonic_ns() - start) / 1e6
        used = cpu() - before
        log.seek(0)
        lines = [line.rstrip().split("\t") for line in log]
        costs = {row[1]: int(row[2]) for row in lines if row[0] == "T2-cost"}
        trips = sum(int(r[5]) for r in lines if r[0] == "T1" and r[4] == "backedge"
                    and LOOP.upper() in r[-1])
        if workload == "loop":
            assert any(r[0] == "OSR" and LOOP.upper() in r[-1] for r in lines) == (policy != "t1")
        return [round(t, 3) for t in (elapsed, wall, used)] + [
            costs.get("restore-us", 0), costs.get("restore-cpu-us", 0), trips, round(overlap / 1e6, 3)]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--samples", type=int, default=6)
    parser.add_argument("--modes", nargs="+", default=["eager", "lazy", "t1"])
    parser.add_argument("--babel", action="store_true", help="include cached Babel with pinned ports")
    args = parser.parse_args()
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow("pair mode workload answer_ms total_ms cpu_ms restore_us restore_cpu_us trips other_cpu_in_load_ms".split())
    modes = args.modes
    with tempfile.TemporaryDirectory() as home:
        workloads = ["tiny", "loop"]
        if args.babel:
            run(args.binary.resolve(), home, "t1", "babel")
            files = cache(Path(home))
            assert len(files) == 51
            workloads.append("babel")
        for i in range(args.samples):
            for workload in workloads:
                for mode in modes:
                    out.writerow([i, mode, workload, *run(args.binary.resolve(), home, mode, workload)])
                    if workload == "babel":
                        assert cache(Path(home)) == files
                    sys.stdout.flush()
            modes = modes[1:] + modes[:1]
