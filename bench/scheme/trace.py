#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Trace independent invocations within one process, separate from v1 scores."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from run import MEASURE, ROOT, SPEC, SUITE, checkout, command, payload, program


def instrument(tier, case, passes):
    # Leave calibration and the workload alone. Snapshot memory just
    # outside the measured batch, then validate using the usual driver.
    source = program(tier, case)
    imports, rest = source.split("\n", 1)
    start = "(let ((elapsed (batch units)))"
    assert MEASURE.count(start) == 1 and rest.endswith("(run-benchmark)\n")
    driver = MEASURE.replace(start, """(let* ((before (memory-counts))
                         (elapsed (batch units))
                         (after (memory-counts)))
                    (write (map - after before)) (newline)""")
    definitions = rest.removesuffix("(run-benchmark)\n").replace(MEASURE, driver)
    return imports[:-1] + """ (evergreen diagnostics))
(start-loop-measurement)
""" + definitions + f"""
(write (loop-tiers)) (newline)
(do ((i 0 (+ i 1))) ((= i {passes}))
  (start-events)
  (run-benchmark)
  (display (finish-events)) (newline)
  (write (loop-tiers)) (newline))
(stop-loop-measurement)
"""


def trace(case, tier, passes, work):
    script = work / f"{case}.scm"
    script.write_text(instrument(tier, case, passes))
    cmd, env = command(tier, script)
    env["EGCL_TRACE_ENTRY_COST"] = "1"
    p = subprocess.run(cmd, input=payload(case) * passes, cwd=SUITE, env=env,
                       capture_output=True, text=True, timeout=180)
    rows = p.stdout.replace(str(work) + "/", "").splitlines()
    if p.returncode or len(rows) != 1 + passes * 4:
        raise ValueError(f"exit {p.returncode}: {(p.stderr + p.stdout)[-500:]}")
    costs = {}
    for line in p.stderr.splitlines():
        linked = re.fullmatch(r"T2-cost\tcompile-us\t(\d+)\t(\d+)", line)
        if linked:
            costs.setdefault("linked", []).append(dict(us=int(linked[1]), definition=int(linked[2])))
            continue
        item = re.fullmatch(r"T2-cost\t(restore-us|restore-cpu-us)\t(\d+)", line)
        if not item:
            raise ValueError(line)
        costs.setdefault(item[1], []).append(int(item[2]))
    samples = []
    for i in range(1, len(rows), 4):
        memory, result, events, loops = rows[i:i + 4]
        counts = re.fullmatch(r"\((\d+) (\d+) (\d+)\)", memory)
        verified = re.fullmatch(r"verified ([1-9]\d*) ([1-9]\d*) ([1-9]\d*)", result)
        if not counts or not verified:
            raise ValueError((memory, result))
        allocated, gc, pause = map(int, counts.groups())
        units, ticks, hz = map(int, verified.groups())
        log = json.loads(events)
        if log["dropped"]:
            raise ValueError("incomplete event log")
        samples.append(dict(units=units, ticks=ticks, hz=hz, allocated=allocated,
                            gc=gc, pause_us=pause, loops=loops, log=log))
    return dict(initial=rows[0], costs=costs, samples=samples)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cases", nargs="+", choices=list(SPEC["cases"]), default=list(SPEC["cases"]))
    parser.add_argument("--tiers", nargs="+", choices=["auto", "t1", "t2"], default=["auto"])
    parser.add_argument("--passes", type=int, default=4)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.passes < 1:
        parser.error("passes must be positive")
    checkout()
    rev = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    failed = False
    with tempfile.TemporaryDirectory() as work, args.out.open("x") as out:
        for case in args.cases:
            for tier in args.tiers:
                row = dict(revision=rev, suite=SPEC["commit"], case=case, tier=tier)
                try:
                    row.update(trace(case, tier, args.passes, Path(work)))
                except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
                    row["error"] = str(exc)
                    failed = True
                print(json.dumps(row), file=out, flush=True)
                print(case, tier, row.get("error", "verified"), flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
