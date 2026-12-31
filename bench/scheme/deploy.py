#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Time fresh Linux processes for verified scripts, builds and saved applications."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import platform
import random
from statistics import median
import subprocess
import tempfile
import time

here = Path(__file__).resolve().parent
root = here.parents[1]


def workloads(directory, scale, libraries):
    data = bytes(range(256)) * (16 * scale) + b"Evergreen" * scale
    counts = Counter(data)
    (directory / "data").write_bytes(data)
    histogram = "#(" + " ".join(str(counts[b]) for b in range(256)) + ")\n"
    n = 250 * scale
    ledger = f"(sales . {n * 3 // 2})\n(refunds . {-2 * n})\n"
    return {
        "egcase": (root / "examples/scheme/egcase.scm", libraries, ["-s", "snake"],
                   "HTTPServer\ngetUserId\n" * scale, "http_server\nget_user_id\n" * scale),
        "ledger": (here / "ledger.scm", [], [],
                   "sales 1/2\nrefunds -2\nsales 1\n" * n, ledger),
        "histogram": (here / "histogram.scm", [], ["data"], "", histogram),
    }


def measure(command, directory, data="", expected=""):
    usage = directory / "usage"
    start = time.perf_counter_ns()
    p = subprocess.run(["/usr/bin/time", "-o", usage, "-f", "%M", *command],
                       input=data, text=True, capture_output=True, cwd=directory,
                       env={"HOME": str(directory), "PATH": ""}, timeout=120)
    elapsed = time.perf_counter_ns() - start
    if p.returncode or p.stderr or p.stdout != expected:
        raise ValueError(f"{command}: exit {p.returncode}, {p.stderr[-256:]}, "
                         f"got {p.stdout[:128]!r}, expected {expected[:128]!r}")
    return {"ms": elapsed / 1e6, "peak_kib": int(usage.read_text())}


def run(args, directory, out):
    binary = Path(os.environ.get("EGSCM", root / "target/release/egscm")).resolve()
    libraries = [x for path in args.snow for x in ("--snow", path.resolve())]
    libraries.extend(["--akku", args.akku.resolve()])
    cases = workloads(directory, args.scale, libraries)
    revision = subprocess.check_output(["git", "-C", root, "rev-parse", "HEAD"], text=True).strip()
    print(json.dumps(dict(revision=revision, platform=platform.platform(), seed=args.seed,
                          binary_bytes=binary.stat().st_size, scale=args.scale)), file=out)
    rng = random.Random(args.seed)
    results = {}
    for trial in range(args.samples):
        for name in rng.sample(list(cases), len(cases)):
            script, paths, argv, data, expected = cases[name]
            app = directory / name
            command = [binary, *paths]
            for mode in ("build", *rng.sample(["script", "saved"], 2)):
                row = dict(case=name, trial=trial, mode=mode)
                try:
                    if mode == "build":
                        row.update(measure([*command, "--build", app, script], directory))
                        row["artifact_bytes"] = app.stat().st_size
                    else:
                        exe = [app] if mode == "saved" else [*command, script]
                        row.update(measure([*exe, *argv], directory, data, expected))
                except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
                    row["error"] = str(exc)
                    raise
                finally:
                    print(json.dumps(row), file=out, flush=True)
                results.setdefault((name, mode), []).append(row)
            app.unlink()
    for (name, mode), rows in sorted(results.items()):
        print(name, mode, *(f"{median(row[k] for row in rows):.2f} {k}"
                            for k in ("ms", "peak_kib", "artifact_bytes") if k in rows[0]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snow", type=Path, action="append", required=True)
    parser.add_argument("--akku", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--samples", type=int, default=10)
    parser.add_argument("--scale", type=int, default=1)
    parser.add_argument("--seed", type=int, default=701)
    args = parser.parse_args()
    if min(args.samples, args.scale) < 1:
        parser.error("samples and scale must be positive")
    with tempfile.TemporaryDirectory() as tmp, args.out.open("x") as out:
        run(args, Path(tmp), out)
