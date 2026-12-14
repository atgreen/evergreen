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
parser.add_argument("--collections", type=argparse.FileType("w"))
parser.add_argument("--allocations", type=argparse.FileType("w"))
args = parser.parse_args()
if args.allocations:
    cons = csv.writer(args.allocations, lineterminator="\n")
    cons.writerow(["mode", "sample", "phase", "cons_bytes"])
babel = args.babel
if args.collections:
    gc = csv.writer(args.collections, lineterminator="\n")
    gc.writerow(("mode sample major cons_bytes object_bytes promoted_before hashes roots "
                 "copied promoted cards sweep_ns setup_ns roots_ns cards_ns trace_ns "
                 "hash_ns finish_ns total_ns").split())
binary = args.lab.resolve() / "target/release/egcl-asdf"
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
    start = perf_counter_ns()
    p = subprocess.run([binary], input="\n".join(forms) + "\n", cwd=work,
                       env=env, text=True,
                       capture_output=True, timeout=180)
    elapsed = perf_counter_ns() - start
    if p.returncode or p.stdout.splitlines() != expected:
        raise RuntimeError(p)
    out.writerow([mode, sample, "wall", elapsed, 1])
    for line in p.stderr.splitlines():
        if args.collections and line.startswith("gc "):
            gc.writerow([mode, sample, *line.split()[1:]])
            continue
        if args.allocations and line.startswith("cons "):
            cons.writerow([mode, sample, *line.split()[1:]])
            continue
        key, ns, calls = line.split()
        assert key.startswith("startup."), line
        out.writerow([mode, sample, key.split(".")[1], ns, calls])
    sys.stdout.flush()


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    run(work, "build", 0)
    for sample in range(3):
        run(work, "load", sample)
