# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare local recursion and explicit jumps in warmed REPL processes."""
import argparse
import csv
import os
from pathlib import Path
import random
import select
from statistics import median
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack

forms = [
    """(defun sum-down (n)
         (labels ((walk (i acc)
                    (if (zerop i) acc (walk (1- i) (+ acc i)))))
           (walk n 0)))""",
    """(defun sum-jump (n)
         (let ((i n) (acc 0))
           (tagbody again
             (if (zerop i) (return-from sum-jump acc))
             (psetq i (1- i) acc (+ acc i))
             (go again))))""",
]
names = ["sum-down", "sum-jump"]
for name in names:
    forms.append(f"""(defun many-{name} (n)
                       (let ((result 0))
                         (dotimes (k n result) (incf result ({name} 100)))))""")


def definitions(typed):
    if not typed:
        return forms
    # Keep the driver identical. Only the two 0..100 sum kernels gain
    # integer facts, with the same bounds in both implementations.
    result = forms.copy()
    for i in range(2):
        result[i] = result[i].replace("(n)", "(n) (declare (type (integer 0 100) n))", 1)
    facts = " (declare (type (integer 0 100) i) (type (integer 0 5050) acc))"
    result[0] = result[0].replace("(walk (i acc)", "(walk (i acc)" + facts)
    result[1] = result[1].replace("(acc 0))", "(acc 0))" + facts)
    return result


def prepare(stack, binary, t1, typed=False):
    sbcl = binary == "sbcl"
    work = stack.enter_context(tempfile.TemporaryDirectory())
    args = (["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger",
             "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))", "--script", "/dev/stdin"]
            if sbcl else [str(Path(binary).resolve())])
    env = dict(os.environ) if sbcl else dict(PATH="/nonexistent", HOME=work)
    if not sbcl and not t1:
        env["EGCL_AUTO_T2"] = "background"
    proc = stack.enter_context(subprocess.Popen(
        args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None if sbcl else subprocess.DEVNULL,
        text=True, cwd=work, env=env))

    def call(form):
        if sbcl:
            form = f'(progn (format t "~A~%" {form}) (finish-output))'
        print(form, file=proc.stdin, flush=True)
        if not select.select([proc.stdout], [], [], 30)[0]:
            raise TimeoutError(form)
        return proc.stdout.readline().strip()

    def ready():
        return sbcl or all(call(f"(egcl-ext:function-tier '{fn})") == ("1" if t1 else "2")
                           for fn in names + ["many-" + name for name in names])

    def sample(key, n):
        start = time.monotonic_ns()
        value = call(f"(many-{key} {n})")
        elapsed = time.monotonic_ns() - start
        assert int(value) == n * 5050, value
        return value, elapsed

    for form in definitions(typed):
        assert call(" ".join(form.split())).upper() == form.split()[1].upper()
    for _ in range(8):
        for key in names:
            sample(key, 3000)
        time.sleep(.1)
    deadline = time.monotonic() + 30
    while not ready():
        if time.monotonic() > deadline:
            raise TimeoutError("tier check")
        time.sleep(.01)
    return proc, ready, sample


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    parser.add_argument("--pairs", type=int, default=15)
    parser.add_argument("--iterations", type=int, default=1_600_000)
    parser.add_argument("--t1", action="store_true")
    parser.add_argument("--typed", action="store_true", help="declare bounds on the input, index and accumulator")
    args = parser.parse_args()
    rng = random.Random(771)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["pair", "version", "function", "iterations", "result", "wall_ns"])
    ratios = []
    with ExitStack() as stack:
        runs = {key: prepare(stack, binary, args.t1, args.typed)
                for key, binary in [("baseline", args.baseline), ("candidate", args.candidate)]}
        for i in range(args.pairs):
            jobs = [(key, fn) for key in runs for fn in names]
            rng.shuffle(jobs)
            times = {}
            for key, fn in jobs:
                _, ready, sample = runs[key]
                assert ready()
                value, ns = sample(fn, args.iterations)
                assert ready() and ns >= 200_000_000, (fn, ns)
                out.writerow([i, key, fn, args.iterations, value, ns])
                sys.stdout.flush()
                times[key, fn] = ns
            ratios.append(times["candidate", "sum-down"] / times["baseline", "sum-down"])
        for proc, _, _ in runs.values():
            proc.communicate(timeout=15)
            assert proc.returncode == 0
    dist = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(10000))
    print(f"sum-down wall ratio {median(ratios):.4f} 95% [{dist[250]:.4f}, {dist[9750]:.4f}]",
          file=sys.stderr)


if __name__ == "__main__":
    main()
