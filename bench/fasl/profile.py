# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Profile direct Alexandria or ASDF Babel in an instrumented build."""
import argparse
import csv
from pathlib import Path
import subprocess
import sys
import tempfile
from time import perf_counter_ns

from alexandria import FILES, ROOT, SOURCE

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("lab", type=Path)
parser.add_argument("--babel", action="store_true")
parser.add_argument("--request", action="store_true",
                    help="keep stage prefixes from the Babel request probe")
parser.add_argument("--census", type=argparse.FileType("w"))
parser.add_argument("--collections", type=argparse.FileType("w"))
parser.add_argument("--allocations", type=argparse.FileType("w"))
args = parser.parse_args()
if args.request and not args.babel:
    parser.error("--request requires --babel")
if args.census:
    census = csv.writer(args.census, lineterminator="\n")
    census.writerow(("mode sample stage event phase cumulative_object_bytes "
                     "young_packed young_string young_vector young_other "
                     "promoted_packed promoted_string promoted_vector promoted_other survivor_count survivor_capacity last_file").split())
if args.allocations:
    cons = csv.writer(args.allocations, lineterminator="\n")
    cons.writerow(["mode", "sample", "phase", "cons_bytes"])
babel = args.babel
if args.collections:
    gc = csv.writer(args.collections, lineterminator="\n")
    gc.writerow(("mode sample major cons_bytes object_bytes promoted_before hashes roots "
                 "copied promoted cards sweep_ns setup_ns roots_ns cards_ns trace_ns "
                 "hash_ns finish_ns total_ns fresh_count survivor_count fresh_ns survivor_ns").split())
binary = args.lab.resolve() / "target/release/egcl"
out = csv.writer(sys.stdout, lineterminator="\n")
out.writerow(["mode", "sample", "phase", "ns", "calls"])


def run(work, mode, sample):
    forms = []
    for i, name in enumerate(FILES):
        if mode == "build":
            forms.append(f'(if (compile-file "{SOURCE}/{name}.lisp" :output-file "{work}/{i}.fasl") :ok)')
        forms.append(f'(load "{i}.fasl")')
    forms.append("(list (alexandria:factorial 6) (alexandria:binomial-coefficient 6 2))")
    expected = ([":OK", "T"] if mode == "build" else ["T"]) * len(FILES) + ["(720 15)"]
    env = dict(HOME=str(work), PATH="/nonexistent", LANG="C.UTF-8")
    if babel:
        registry = ROOT / "build/babel-ports/ocicl"
        env["CL_SOURCE_REGISTRY"] = f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)'
        forms = ["(find-package :babel)", (ROOT / "tests/asdf/babel.lisp").read_text()]
        expected = ["NIL", "T", "*BYTES*", '"Héλ🌲"', "NIL", "NIL"]
        if args.request:
            forms = [forms[0], *(line for line in forms[1].splitlines()
                                 if line.strip() and not line.lstrip().startswith(";"))]
            if len(forms) != len(expected) or forms[1] != "(asdf:load-system :babel)":
                raise ValueError("Request probe needs the six one-line Babel forms in order")
    start = perf_counter_ns()
    p = subprocess.run([binary], input="\n".join(forms) + "\n", cwd=work,
                       env=env, text=True,
                       capture_output=True, timeout=180)
    elapsed = perf_counter_ns() - start
    if p.returncode or p.stdout.splitlines() != expected:
        raise RuntimeError(p)
    out.writerow([mode, sample, "wall", elapsed, 1])
    stages = set()
    timed = loads = 0
    for line in p.stderr.splitlines():
        if args.census and line.startswith("census "):
            census.writerow([mode, sample, *line.split(maxsplit=15)[1:]])
            continue
        if args.collections and line.startswith("gc "):
            gc.writerow([mode, sample, *line.split()[1:]])
            continue
        if args.allocations and line.startswith("cons "):
            cons.writerow([mode, sample, *line.split()[1:]])
            continue
        key, ns, calls = line.split()
        stage, phase = key.split(".")
        stages.add(stage)
        timed += int(ns)
        if key == "request.load":
            loads += int(calls)
        out.writerow([mode, sample, key if args.request else phase, ns, calls])
    expected_stages = {"startup", "ready", "request", "check", "shutdown"} if args.request else {"startup"}
    if stages != expected_stages:
        raise RuntimeError(f"Unexpected timer stages: {stages}")
    if args.request and (loads != 51 or timed > elapsed):
        raise RuntimeError(f"Invalid request profile: {loads} loads, {timed} ns of {elapsed}")
    sys.stdout.flush()
    if babel:
        files = {f: f.stat().st_mtime_ns for f in work.rglob("*.fasl")}
        if len(files) != 51:
            raise RuntimeError(f"Expected 51 Babel FASLs, found {len(files)}")
        return files


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    cached = run(work, "build", 0)
    for sample in range(3):
        if run(work, "load", sample) != cached:
            raise RuntimeError("FASL cache changed during load")
