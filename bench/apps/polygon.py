# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare warmed geometry, image error or filter response with two EGCL builds and SBCL."""

import argparse
import contextlib
import csv
from pathlib import Path
import time

import run
from score_events import session
from scoreboard import EVENTS, execute, measure


def warm_response(job):
    # The map includes retired bodies. Read the active entry too so a
    # demoted baseline cannot be mistaken for a warmed T2 result.
    initial = run.GO.replace(b"bench-app::run", b"bench-app::initial")
    if job.lisp == "sbcl":
        for _ in range(12):
            job.send(run.GO, b"BENCH-DONE")
        return
    check = b"(egcl-ext:function-tier 'bench-app::advance)\n"

    def tier():
        return next(int(x) for x in job.evaluate(check).splitlines() if x in (b"1", b"2"))

    for _ in range(100):
        job.send(initial, b"BENCH-DONE")
        time.sleep(.025)
        if tier() == 2:
            break
    else:
        raise run.Failed("integer filter did not reach T2")
    exits = 0
    for i in range(24):
        output, counts = job.phase(f"response-{i}", run.GO)
        if b"BENCH-FAIL" in output or b"BENCH-DONE" not in output or counts["exits"] is None:
            raise run.Failed("invalid filter result or incomplete exit counts")
        exits += counts["exits"]
        time.sleep(.025)
    active = tier()
    versions = sum(row.endswith(" T2:BENCH-APP::ADVANCE") for row in job.tiers())
    print(job.directory.name, "transition exits", exits, "versions", versions, "tier", active)
    if active != 2 and job.directory.name != "parent":
        raise run.Failed("double filter did not reach T2")


def warm(job, workload):
    source = Path(__file__).resolve().with_name(workload + ".lisp")
    job.evaluate(f'(defpackage :bench-app (:use :cl))\n(load "{source}")\n'.encode())
    if workload == "response":
        warm_response(job)
        phases = ()
    elif workload == "polygon":
        phases = (("integer", b"integer-grid"), ("double", b"run"))
        required = ("INSIDE-P", "COVERAGE", "ORIENTATION")
    else:
        phases = (("image", b"run"),)
        required = ("FRAME-ERROR",)
    for label, function in phases:
        request = run.GO.replace(b"bench-app::run", b"bench-app::" + function)
        for _ in range(12):
            job.send(request, b"BENCH-DONE")
            if job.lisp == "egcl":
                for _ in range(12):
                    time.sleep(.012)
                    job.evaluate()
        if job.lisp == "egcl":
            bodies = job.tiers()
            for name in required:
                expected = 2 if name == "ORIENTATION" and label == "double" else 1
                if sum(row.endswith(" T2:BENCH-APP::" + name) for row in bodies) != expected:
                    raise run.Failed(f"unexpected {label} T2 versions of {name}")
    execute(job, workload)
    before = job.tiers()
    _, diagnostics = job.phase("steady", run.GO)
    if diagnostics and diagnostics["exits"] != 0:
        raise run.Failed(f"unexpected steady exits {diagnostics}")
    return before


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("parent", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--cpu", type=int, required=True)
    parser.add_argument("--workload", choices=("polygon", "frame-error", "response"), default="polygon")
    parser.add_argument("--reverse", action="store_true")
    args = parser.parse_args()
    root = args.directory.resolve()
    root.mkdir()
    run.WARM.add(args.workload)
    versions = [("parent", args.parent.resolve()), ("candidate", args.candidate.resolve()),
                ("sbcl", "sbcl")]
    if args.reverse:
        versions.reverse()
    with contextlib.ExitStack() as stack, (root / "trials.csv").open("x") as out:
        writer = csv.DictWriter(out, ["version", "sample", "cpu", "seconds", *EVENTS],
                                lineterminator="\n")
        writer.writeheader()
        jobs, tiers = {}, {}
        for name, binary in versions:
            engine = "sbcl" if name == "sbcl" else "egcl"
            jobs[name] = stack.enter_context(session(root / name, engine, binary, args.cpu,
                                                     root / ("cache-" + name)))
            tiers[name] = warm(jobs[name], args.workload)
        order = list(jobs)
        for mode, repeats in (("stat", 6), ("time", 9)):
            for i in range(repeats):
                for name in order:
                    result = measure(jobs[name], args.workload, mode, i, {})
                    row = result if mode == "stat" else {"seconds": result}
                    writer.writerow(dict(version=name, sample=i, cpu=args.cpu, **row))
                if any(job.tiers() != tiers[name] for name, job in jobs.items()):
                    raise run.Failed("tier changed during measurement")
                order.append(order.pop(0))


if __name__ == "__main__":
    main()
