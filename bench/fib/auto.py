"""Compare undeclared FIB after invocation-boundary promotion on Linux."""
import csv
import os
from pathlib import Path
import re
import subprocess
import sys

cpu = int(sys.argv[1]) if len(sys.argv) > 1 else min(os.sched_getaffinity(0))
os.sched_setaffinity(0, {cpu})
binary = os.environ.get("EGCL", "target/release/egcl")
source = Path("tests/preview/real-fib.lisp")
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow(["mode", "cpu", "training_cpu_ns", "compile_wall_ns", "bytes", "guards",
                 "sample", "fib27_cpu_ns", "fib27_wall_ns"])


def measure(mode):
    # Alternate inputs without restarting the process or replaying definitions.
    args = [binary, "--tier", mode, "--trace", "--entry", "fib", "--script",
            str(source), "20"] + ["--next", "27"] * 9 + ["--next", "6.0", "--next", "16"]
    result = subprocess.run(args, capture_output=True, text=True, check=True, timeout=240)
    assert result.stdout.splitlines() == ["6765"] + ["196418"] * 9 + ["8.0", "987"]
    (guards, size, compile_ns), = re.findall(
        r"promoted=FIB heat=21891 exits=(\d+) text=(\d+) compile-ns=(\d+)", result.stderr)
    stops = list(map(int, re.findall(r"deoptimizations=(\d+)", result.stderr)))
    assert stops == [0] * 10 + [12 if mode == "auto" else 0, 0]
    samples = re.findall(r"invoke-ns=(\d+) invoke-cpu-ns=(\d+)", result.stderr)
    assert len(samples) == 12
    for i, (wall, used) in enumerate(samples[1:10]):
        writer.writerow([mode, cpu, samples[0][1], compile_ns, size, guards, i, used, wall])
    sys.stdout.flush()


for tier in ("auto-generic", "auto"):
    measure(tier)

# Same undeclared definition. Batch to amortize SBCL's elapsed-time resolution.
form = """(dotimes (i 9)
           (let* ((start (get-internal-real-time)) (cpu (get-internal-run-time))
                  (sum (loop repeat 64 sum (fib 27)))
                  (used (- (get-internal-run-time) cpu)) (end (get-internal-real-time)))
             (assert (= sum (* 64 196418)))
             (dolist (ticks (list used (- end start)))
               (format t "~D " (round (* 1000000000 ticks) (* 64 internal-time-units-per-second))))
             (terpri)))"""
out = subprocess.check_output(["sbcl", "--noinform", "--no-userinit", "--no-sysinit",
                               "--non-interactive", "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))",
                               "--load", str(source), "--eval", form], text=True)
for i, row in enumerate(out.splitlines()):
    writer.writerow(["sbcl", cpu, "", "", "", "", i, *row.split()])
