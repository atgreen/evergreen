#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run the frozen Evergreen Scheme workload in independent processes."""
import argparse
import json
import os
from pathlib import Path
import platform
import random
import re
import signal
import subprocess as sp
import sys
from tempfile import TemporaryDirectory
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SPEC = json.loads((HERE / "v1.json").read_text())
SUITE = ROOT / "build/r7rs-benchmarks"
CHIBI = Path(os.environ.get("CHIBI_SCHEME", ROOT / "build/chibi-scheme")).resolve()
MEASURE = (HERE / "measure.scm").read_text()
ENGINES = ("t1", "t2", "auto", "chibi", "chez", "guile", "racket")
CHEZ = """(import (chezscheme))
(define (jiffies-per-second) 1000000000)
(define (current-jiffy)
  (let ((t (current-time 'time-monotonic)))
    (+ (* 1000000000 (time-second t)) (time-nanosecond t))))
"""
RACKET = """#lang r5rs
(#%require (only racket/base when unless error current-inexact-monotonic-milliseconds))
(define inexact exact->inexact)
(define exact inexact->exact)
(define (jiffies-per-second) 1000000000)
(define (current-jiffy)
  (inexact->exact (round (* 1000000 (current-inexact-monotonic-milliseconds)))))
"""


def checkout():
    if not SUITE.exists():
        sp.run(["git", "clone", "--no-checkout", SPEC["repository"], SUITE], check=True)
        sp.run(["git", "-C", SUITE, "checkout", "--detach", SPEC["commit"]], check=True)
    if sp.check_output(["git", "-C", SUITE, "rev-parse", "HEAD"], text=True).strip() != SPEC["commit"]:
        sys.exit(f"Expected {SPEC['commit']} at {SUITE}")
    sp.run(["git", "-C", SUITE, "diff", "--exit-code", "HEAD", "--", "src", "inputs"], check=True)


def program(engine, case, driver=MEASURE):
    body = (SUITE / "src" / (case + ".scm")).read_text()
    imports = re.search(r"^\(import .*\)$", body, re.M)
    if not imports:
        raise ValueError(f"No imports for {case}")
    prefix = {"chez": CHEZ, "racket": RACKET}.get(engine, imports[0])
    body = body[:imports.start()] + body[imports.end():]
    hide = (SUITE / "src/common.scm").read_text().split("(define (run-r7rs-benchmark")[0]
    return "\n".join([prefix, hide, driver, body, "(run-benchmark)\n"])


def payload(case, scale=1):
    args = SPEC["cases"][case]
    if isinstance(args, int):
        original = (SUITE / "inputs" / (case + ".input")).read_text()
        args = re.sub(r"^\d+", str(args), original, count=1)
    return re.sub(r"^\d+", lambda m: str(scale * int(m[0])), args, count=1) + "\n"


def command(engine, script):
    env = os.environ.copy()
    if engine == "chibi":
        env.update(CHIBI_MODULE_PATH=str(CHIBI / "lib"), LD_LIBRARY_PATH=str(CHIBI))
        cmd = [CHIBI / "chibi-scheme"]
    elif engine == "chez":
        cmd = [env.get("CHEZ", "chezscheme"), "--script"]
    elif engine == "guile":
        cmd = [env.get("GUILE", "guile"), "--r7rs"]
    elif engine == "racket":
        cmd = [env.get("RACKET", "racket")]
    else:
        cmd = [Path(env.get("EGSCM", ROOT / "target/release/egscm")).resolve(), "--tier", engine]
    return [*cmd, script], env


def sample(engine, case, work, scale, timeout):
    script = work / f"{case}-{engine}.scm"
    if not script.exists():
        script.write_text(program(engine, case))
    cmd, env = command(engine, script)
    data = payload(case, scale)
    try:
        stdout, metrics = launch(cmd, env, data, work, timeout)
    except (OSError, sp.TimeoutExpired, ValueError) as exc:
        return {"error": str(exc)}
    match = re.fullmatch(r"verified ([1-9]\d*) ([1-9]\d*) ([1-9]\d*)\n", stdout)
    if not match:
        return {"error": f"unexpected output: {stdout[-700:]}"}
    units, ticks, hz = map(int, match.groups())
    return {"units": units, "ticks": ticks, "hz": hz,
            "ms": 1000 * ticks / hz / units, **metrics}


def launch(cmd, env, data, work, timeout):
    usage = work / "usage"
    start = time.perf_counter_ns()
    with sp.Popen(["/usr/bin/time", "-f", "%M", "-o", usage, *cmd],
                  cwd=SUITE, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE,
                  text=True, env=env, start_new_session=True) as p:
        try:
            stdout, stderr = p.communicate(data, timeout=timeout)
        except sp.TimeoutExpired:
            # Reap both GNU time and the Scheme process it launched.
            os.killpg(p.pid, signal.SIGKILL)
            p.communicate()
            raise
    wall = time.perf_counter_ns() - start
    if p.returncode:
        raise ValueError(f"exit {p.returncode}: {(stderr + stdout)[-700:]}")
    return stdout, {"process_ms": wall / 1e6, "peak_kib": int(usage.read_text())}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--engines", nargs="+", choices=ENGINES, default=ENGINES)
    ap.add_argument("--cases", nargs="+", choices=list(SPEC["cases"]), default=list(SPEC["cases"]))
    ap.add_argument("--samples", type=int, default=10)
    ap.add_argument("--scale", type=int, default=1)
    ap.add_argument("--seed", type=int, default=701)
    ap.add_argument("--timeout", type=int, default=120)
    ap.add_argument("--out", required=True, type=Path)
    a = ap.parse_args()
    if min(a.samples, a.scale, a.timeout) < 1:
        ap.error("samples, scale and timeout must be positive")
    checkout()
    rng = random.Random(a.seed)
    rev = sp.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    errors = 0
    with TemporaryDirectory() as d, a.out.open("x") as out:
        print(json.dumps(dict(revision=rev, suite=SPEC["commit"], platform=platform.platform(),
                              seed=a.seed, scale=a.scale, engines=a.engines, argv=sys.argv[1:])), file=out)
        for index in range(a.samples):
            pairs = [(e, c) for c in a.cases for e in a.engines]
            rng.shuffle(pairs)
            for engine, case in pairs:
                result = sample(engine, case, Path(d), a.scale, a.timeout)
                print(json.dumps(dict(engine=engine, case=case, trial=index, **result)), file=out, flush=True)
                errors += "error" in result
                print(index, engine, case, result.get("error", result.get("ms")), flush=True)
    return int(errors > 0)


if __name__ == "__main__":
    sys.exit(main())
