"""Measure the native Alexandria loader in a disposable instrumented build."""
import csv
from pathlib import Path
import subprocess
import sys
import tempfile
from time import perf_counter_ns

from alexandria import FILES, SOURCE

binary = Path(sys.argv[1]).resolve() / "target/release/egcl-asdf"
out = csv.writer(sys.stdout, lineterminator="\n")
out.writerow(["mode", "sample", "phase", "ns", "calls"])


def run(work, mode, sample):
    forms = []
    for i, name in enumerate(FILES):
        if mode == "build":
            forms.append(f'(if (compile-file "{SOURCE}/{name}.lisp" :output-file "{work}/{i}.fasl") :ok)')
        forms.append(f'(load "{i}.fasl")')
    forms.append("(list (alexandria:factorial 6) (alexandria:binomial-coefficient 6 2))")
    start = perf_counter_ns()
    p = subprocess.run([binary], input="\n".join(forms) + "\n", cwd=work,
                       env=dict(HOME=str(work), PATH="/nonexistent"), text=True,
                       capture_output=True, timeout=180)
    elapsed = perf_counter_ns() - start
    expected = ([":OK", "T"] if mode == "build" else ["T"]) * len(FILES)
    if p.returncode or p.stdout.splitlines() != expected + ["(720 15)"]:
        raise RuntimeError(p)
    out.writerow([mode, sample, "wall", elapsed, 1])
    for line in p.stderr.splitlines():
        key, ns, calls = line.split()
        assert key.startswith("startup."), line
        out.writerow([mode, sample, key.split(".")[1], ns, calls])
    sys.stdout.flush()


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    run(work, "build", 0)
    for sample in range(3):
        run(work, "load", sample)
