#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Sample Racket CS allocation around the same calibrated batches as trace.py."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from run import ROOT, SPEC, SUITE, checkout, command, payload, program


def instrument(case, passes):
    source = program("racket", case)
    require = "(only racket/base "
    start = "(let ((elapsed (batch units)))"
    assert source.count(require) == source.count(start) == 1
    assert source.endswith("(run-benchmark)\n")
    source = source.replace(require, require + "current-memory-use current-gc-milliseconds ")
    source = source.replace(start, """(let* ((before (current-memory-use 'cumulative))
                         (start-gc (current-gc-milliseconds))
                         (elapsed (batch units))
                         (gc (- (current-gc-milliseconds) start-gc))
                         (bytes (- (current-memory-use 'cumulative) before)))
                    (write bytes) (display " ") (write gc) (newline)""")
    return source.removesuffix("(run-benchmark)\n") + f"""
(do ((i 0 (+ i 1))) ((= i {passes})) (run-benchmark))
"""


def trace(case, passes, work):
    script = work / f"{case}.scm"
    script.write_text(instrument(case, passes))
    cmd, env = command("racket", script)
    p = subprocess.run(cmd, input=payload(case) * passes, cwd=SUITE, env=env,
                       capture_output=True, text=True, timeout=180)
    rows = p.stdout.splitlines()
    if p.returncode or len(rows) != passes * 2:
        raise ValueError(f"exit {p.returncode}: {(p.stderr + p.stdout)[-500:]}")
    samples = []
    for memory, result in zip(rows[::2], rows[1::2]):
        counts = re.fullmatch(r"(\d+) (\d+)", memory)
        verified = re.fullmatch(r"verified ([1-9]\d*) ([1-9]\d*) ([1-9]\d*)", result)
        if not counts or not verified:
            raise ValueError((memory, result))
        allocated, gc_ms = map(int, counts.groups())
        units, ticks, hz = map(int, verified.groups())
        samples.append(dict(units=units, ticks=ticks, hz=hz, allocated=allocated, gc_ms=gc_ms))
    return samples


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--cases", nargs="+", choices=list(SPEC["cases"]), default=list(SPEC["cases"]))
    ap.add_argument("--passes", type=int, default=4)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    if args.passes < 1:
        ap.error("passes must be positive")
    checkout()
    rev = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    failed = False
    with tempfile.TemporaryDirectory() as work, args.out.open("x") as out:
        for case in args.cases:
            row = dict(revision=rev, suite=SPEC["commit"], case=case, tier="racket")
            try:
                row["samples"] = trace(case, args.passes, Path(work))
            except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
                row["error"] = str(exc)
                failed = True
            print(json.dumps(row), file=out, flush=True)
            print(case, row.get("error", "verified"), flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
