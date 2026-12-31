#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Time the first and second source launches with exactly one v1 input each."""
import argparse
import json
from pathlib import Path
import platform
import random
import subprocess
import tempfile

from run import ENGINES, ROOT, SPEC, checkout, command, launch, payload, program

# No calibration and no in-process warm-up. Keep the original thunk and check.
DRIVER = """(define (run-r7rs-benchmark name count thunk correct?)
  (let loop ((remaining count))
    (let ((value (thunk)))
      (if (> remaining 1)
          (loop (- remaining 1))
          (if (correct? value)
              (begin (display "verified") (newline))
              (error "incorrect result" name value))))))"""


def pair(engine, case, work, timeout):
    script = work / f"{case}.scm"
    script.write_text(program(engine, case, DRIVER))
    cmd, env = command(engine, script)
    cache = work / "cache"
    cache.mkdir()
    env["XDG_CACHE_HOME"] = str(cache)
    if engine == "guile":
        env["GUILE_AUTO_COMPILE"] = "1"
    data = payload(case)
    results = {}
    stamp = None
    for phase in ("first", "repeat"):
        try:
            stdout, metrics = launch(cmd, env, data, work, timeout)
            if stdout != "verified\n":
                raise ValueError(f"unexpected output: {stdout[-700:]}")
            if engine == "guile":
                # A wrapper that forces a shared cache invalidates this trial.
                files = list(cache.rglob(script.name + ".go"))
                if len(files) != 1:
                    raise ValueError("missing or ambiguous compiled Guile script")
                info = files[0].stat()
                current = (info.st_ino, info.st_size, info.st_mtime_ns)
                if not info.st_size or (stamp is not None and stamp != current):
                    raise ValueError("Guile script cache missing or replaced on repeat")
                stamp = current
                metrics["cache_bytes"] = info.st_size
            results[phase] = metrics
        except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
            results["error"] = f"{phase}: {exc}"
            break
    return results


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--engines", nargs="+", choices=ENGINES, default=ENGINES)
    ap.add_argument("--cases", nargs="+", choices=list(SPEC["cases"]), default=list(SPEC["cases"]))
    ap.add_argument("--samples", type=int, default=10)
    ap.add_argument("--seed", type=int, default=816)
    ap.add_argument("--timeout", type=int, default=120)
    ap.add_argument("--out", type=Path, required=True)
    a = ap.parse_args()
    if min(a.samples, a.timeout) < 1:
        ap.error("samples and timeout must be positive")
    checkout()
    rev = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    rng = random.Random(a.seed)
    failures = 0
    with a.out.open("x") as out:
        print(json.dumps(dict(protocol="script-v1", revision=rev, suite=SPEC["commit"],
                              platform=platform.platform(), seed=a.seed, samples=a.samples,
                              cases=a.cases, engines=a.engines)), file=out)
        for trial in range(a.samples):
            jobs = [(engine, case) for engine in a.engines for case in a.cases]
            rng.shuffle(jobs)
            for engine, case in jobs:
                with tempfile.TemporaryDirectory() as work:
                    result = pair(engine, case, Path(work), a.timeout)
                print(json.dumps(dict(engine=engine, case=case, trial=trial, **result)),
                      file=out, flush=True)
                if "error" in result:
                    failures += 1
                    print(engine, case, result["error"], flush=True)
            print(f"Round {trial + 1}, {failures} failures so far", flush=True)
    return int(failures != 0)


if __name__ == "__main__":
    raise SystemExit(main())
