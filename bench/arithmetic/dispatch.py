# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare warmed BENCH-METHOD on the same Lisp source, checking driver, generic and reader tiers."""
import argparse
from contextlib import ExitStack
import csv
from pathlib import Path
import random
import select
from statistics import median
import subprocess
import sys
import tempfile
import time

from local import process_clock


def prepare(stack, binary, expected, iterations, alternate):
    sbcl = binary == "sbcl"
    work = stack.enter_context(tempfile.TemporaryDirectory())
    command = (["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger",
                "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))", "--script", "/dev/stdin"]
               if sbcl else [str(Path(binary).resolve())])
    env = None if sbcl else dict(HOME=work, PATH="/nonexistent", EGCL_AUTO_T2="background")
    proc = stack.enter_context(subprocess.Popen(
        command, cwd=work, env=env, text=True, stdin=-1, stdout=-1,
        stderr=None if sbcl else stack.enter_context(tempfile.TemporaryFile())))

    def call(form):
        if sbcl:
            form = f'(progn (format t "~A~%" {form}) (finish-output))'
        print(form, file=proc.stdin, flush=True)
        if not select.select([proc.stdout], [], [], 30)[0]:
            raise TimeoutError(form)
        result = proc.stdout.readline().strip()
        assert result, form
        return result

    def ready():
        return sbcl or call("(list (egcl-ext:function-tier 'bench-method) "
                            "(egcl-ext:function-tier 'bench-add) "
                            "(egcl-ext:function-tier 'bench-delta))") == expected

    clock = process_clock(proc.pid)

    def sample(n):
        before = time.clock_gettime_ns(clock)
        args = "*op* *other*" if alternate else "*op*"
        value = call(f"(bench-method {n} {args})")
        elapsed = time.clock_gettime_ns(clock) - before
        assert int(value) == 3 * n + (n // 2 if alternate else 0), value
        return elapsed

    text = Path(__file__).resolve().parents[1].joinpath("thesis.lisp").read_text()
    block = text[text.index("(defclass bench-adder"):text.index("(defun bench-closure")]
    if alternate:
        block = block[:block.index("(defun bench-method")] + (
            "(defclass bench-child (bench-adder) ())\n"
            "(defun bench-method (n op other) (let ((x 0)) "
            "(dotimes (i n x) (setf x (bench-add (if (evenp i) op other) x)))))")
    for form in block.strip().replace("\n  ", " ").splitlines():
        call(form)
    call("(defparameter *op* (make-instance 'bench-adder :delta 3))")
    if alternate:
        call("(defparameter *other* (make-instance 'bench-child :delta 4))")
    start = time.monotonic()
    while True:
        sample(5000)
        if ready():
            break
        assert time.monotonic() - start < 30, (binary, expected)
        time.sleep(.02)
    print(binary, "warmup", round(time.monotonic() - start, 4), file=sys.stderr)

    def measure():
        elapsed = sample(iterations)
        assert ready() and elapsed >= 200_000_000, (binary, elapsed)
        return elapsed

    return proc, measure


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    parser.add_argument("--iterations", type=int, default=2700000)
    parser.add_argument("--sbcl-iterations", type=int, default=80000000)
    parser.add_argument("--baseline-t1-generics", action="store_true")
    parser.add_argument("--alternate", action="store_true", help="alternate parent and child receivers")
    parser.add_argument("--pairs", type=int, default=15)
    args = parser.parse_args()
    rng = random.Random(771)
    ratios = []
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["pair", "binary", "iterations", "cpu_ns"])
    with ExitStack() as stack:
        runs = []
        for i, binary in enumerate((args.baseline, args.candidate)):
            tiers = "(2 1 1)" if i == 0 and args.baseline_t1_generics else "(2 2 2)"
            n = args.sbcl_iterations if binary == "sbcl" else args.iterations
            proc, measure = prepare(stack, binary, tiers, n, args.alternate)
            runs.append((binary, proc, measure, n))
        for pair in range(args.pairs):
            times = [0, 0]
            for i in rng.sample([0, 1], 2):
                binary, _, measure, n = runs[i]
                elapsed = measure()
                times[i] = elapsed / n
                out.writerow([pair, binary, n, elapsed])
                sys.stdout.flush()
            ratios.append(times[1] / times[0])
        for binary, proc, _, _ in runs:
            proc.communicate("" if binary == "sbcl" else ":quit\n", timeout=15)
            assert proc.returncode == 0
    dist = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(10000))
    print(f"CPU ratio {median(ratios):.4f} 95% [{dist[250]:.4f}, {dist[9750]:.4f}]", file=sys.stderr)


if __name__ == "__main__":
    main()
