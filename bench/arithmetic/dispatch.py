# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare warmed CLOS, SVREF or FUNCALL loops and check promoted tiers."""
import argparse
from contextlib import ExitStack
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

from local import process_clock


def prepare(stack, binary, expected, iterations, alternate, designator,
            vector=False, declared=False, siblings=False, pairs=False, width=None, fixed_reader=False,
            warm_batches=0, first_present=False, default_promotion=False, primary=False, named=False,
            sbcl_inline=False, two_values=False, wrapper=False, repeated=False, twice=False):
    alternate = alternate or siblings or pairs
    sbcl = binary == "sbcl"
    work = stack.enter_context(tempfile.TemporaryDirectory())
    command = (["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger",
                "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))", "--script", "/dev/stdin"]
               if sbcl else [str(Path(binary).resolve())])
    promotion = "0" if expected in ("(1 1 1)", "(1 1)") else "background"
    env = None if sbcl else dict(HOME=work, PATH="/nonexistent", EGCL_AUTO_T2=promotion)
    if default_promotion and env is not None and promotion != "0":
        del env["EGCL_AUTO_T2"]
    log = None if sbcl else stack.enter_context(tempfile.TemporaryFile())
    proc = stack.enter_context(subprocess.Popen(
        command, cwd=work, env=env, text=True, stdin=-1, stdout=-1,
        stderr=log))

    def call(form):
        if sbcl:
            form = f'(progn (format t "~A~%" {form}) (finish-output))'
        print(form, file=proc.stdin, flush=True)
        if not select.select([proc.stdout], [], [], 30)[0]:
            raise TimeoutError(form)
        result = proc.stdout.readline().strip()
        assert result, form
        return result

    names = ["bench-method", "bench-add"]
    if designator == "two-symbols":
        names.append("bench-other")
    if first_present:
        names.append("bench-first")
    elif not (designator or vector or primary or named):
        names.append("bench-delta")
    query = "(list " + " ".join(f"(egcl-ext:function-tier '{name})" for name in names) + ")"

    def ready():
        return sbcl or call(query) == expected

    clock = process_clock(proc.pid)

    def sample(n):
        before = time.clock_gettime_ns(clock)
        args = "*op* *other*" if alternate or designator == "two-symbols" else "*op*"
        if width:
            args = "*receiver* *objects*"
        elif pairs:
            args = "*receiver* " + args
        value = call(f"(bench-method {n} {args})")
        elapsed = time.clock_gettime_ns(clock) - before
        if width:
            cycles, tail = divmod(n, width)
            bonus = cycles * sum(range(width)) + sum(range(tail))
        else:
            bonus = n // 2 if alternate else 0
        expected_value = 7 * n if designator == "two-symbols" else 3 * n + bonus
        if twice:
            expected_value = 4096 * n
        if named:
            expected_value = n * n if two_values else n * (n - 1) // 2
            if wrapper:
                expected_value += n
            if repeated:
                expected_value = n * (3 * n - 1)
        assert int(value) == expected_value, value
        return elapsed

    if named:
        if two_values:
            typed = sbcl and sbcl_inline
            if typed:
                call("(declaim (inline bench-add))")
            params = "(declare (fixnum x i))" if typed else ""
            results = "(values (the fixnum (+ i 1)) (the fixnum (+ x i)))" if typed else "(values (+ i 1) (+ x i))"
            call(f"(defun bench-add (x i) {params} {results})")
            bounds = "(declare (fixnum n x))" if typed else ""
            call(f"(defun bench-method (n x) {bounds} (dotimes (i n x) "
                 "(multiple-value-bind (a b) (bench-add x i) (setf x (+ a b)))))")
        elif repeated:
            typed = sbcl and sbcl_inline
            if typed:
                call("(declaim (inline bench-add))")
            params = "(declare (fixnum n i))" if typed else ""
            bounds = "(declare (fixnum n x))" if typed else ""
            result = "(the fixnum (+ a (the fixnum (+ i n))))" if typed else "(+ a (+ i n))"
            first = "(the fixnum (+ n i))" if typed else "(+ n i)"
            call(f"(defun bench-add (n i) {params} (let ((a {first})) {result}))")
            call(f"(defun bench-method (n x) {bounds} (dotimes (i n x) (setf x (+ x (bench-add n i)))))")
        elif wrapper:
            typed = sbcl and sbcl_inline
            if typed:
                call("(declaim (inline bench-inner bench-add))")
            params = "(declare (fixnum x i))" if typed else ""
            bounds = "(declare (fixnum n x))" if typed else ""
            inner = "(the fixnum (+ x i))" if typed else "(+ x i)"
            outer = "(the fixnum (+ 1 (bench-inner x i)))" if typed else "(+ 1 (bench-inner x i))"
            call(f"(defun bench-inner (x i) {params} {inner})")
            call(f"(defun bench-add (x i) {params} {outer})")
            call(f"(defun bench-method (n x) {bounds} (dotimes (i n x) (setf x (bench-add x i))))")
        elif sbcl and sbcl_inline:
            call("(declaim (inline bench-add))")
            call("(defun bench-add (x i) (declare (fixnum x i)) (the fixnum (+ x i)))")
            call("(defun bench-method (n x) (declare (fixnum n x)) "
                 "(dotimes (i n x) (setf x (bench-add x i))))")
        else:
            call("(defun bench-add (x i) (+ x i))")
            call("(defun bench-method (n x) (dotimes (i n x) (setf x (bench-add x i))))")
        call("(defparameter *op* 0)")
    elif primary:
        call("(defclass bench-adder () ())")
        call("(defmethod bench-add ((op bench-adder) x) (+ x 3))")
        call("(defun bench-method (n op) (let ((x 0)) "
             "(dotimes (i n x) (setf x (bench-add op x)))))")
        call("(defparameter *op* (make-instance 'bench-adder))")
    elif pairs or width:
        call("(defclass bench-base () ((delta :initarg :delta :reader bench-delta)))")
        call("(defclass bench-receiver (bench-base) ())" if fixed_reader else
             "(defclass bench-receiver () ())")
        call("(defgeneric bench-add (receiver op))")
        init = " :delta 3" if fixed_reader else ""
        call(f"(defparameter *receiver* (make-instance 'bench-receiver{init}))")
        if width:
            source = "r" if fixed_reader else "op"
            for i in range(width):
                call(f"(defclass bench-{i} (bench-base) ())")
                call(f"(defmethod bench-add ((r bench-receiver) (op bench-{i})) (+ {i} (bench-delta {source})))")
            call("(defun bench-method (n receiver ops) (let ((x 0)) "
                 f"(dotimes (i n x) (incf x (bench-add receiver (svref ops (logand i {width-1})))))))")
            call("(defparameter *objects* (vector " + " ".join(
                f"(make-instance 'bench-{i} :delta 3)" for i in range(width)) + "))")
        else:
            call("(defclass bench-left (bench-base) ())")
            call("(defclass bench-right (bench-base) ())")
            call("(defmethod bench-add ((r bench-receiver) (op bench-left)) (bench-delta op))")
            call("(defmethod bench-add ((r bench-receiver) (op bench-right)) (1+ (bench-delta op)))")
            call("(defun bench-method (n receiver op other) (let ((x 0)) "
                 "(dotimes (i n x) (incf x (bench-add receiver (if (evenp i) op other))))))")
            call("(defparameter *op* (make-instance 'bench-left :delta 3))")
            call("(defparameter *other* (make-instance 'bench-right :delta 3))")
    elif first_present:
        # Keep V live across one opaque call, then read the remaining
        # slots directly. The final non-NIL value exercises every read.
        reads = " ".join(f"(svref v {i})" for i in range(1, 16))
        call("(defun bench-first (v) (svref v 0))")
        call(f"(defun bench-add (v) (declare (notinline bench-first)) (or (bench-first v) {reads}))")
        call("(defun bench-method (n v) (declare (notinline bench-add)) "
             "(let ((x 0)) (dotimes (i n x) (incf x (bench-add v)))))")
        call("(defparameter *op* (vector " + "nil " * 15 + "3))")
    elif twice:
        body = "(let ((a (svref v i))) (incf x (+ a (svref v i))))"
        if declared:
            body = ("(let ((a (the fixnum (svref v i)))) "
                    "(incf x (the fixnum (+ a (the fixnum (svref v i))))))")
        types = "(declare (type simple-vector v) (fixnum x))" if declared else ""
        call(f"(defun bench-add (v x) {types} (dotimes (i 1024 x) {body}))")
        call("(defun bench-method (n v) (declare (notinline bench-add)) "
             "(let ((x 0)) (dotimes (i n x) (setf x (bench-add v x)))))")
        call("(defparameter *op* (make-array 1024 :initial-element 2))")
    elif vector:
        reads = [f"(svref v {i})" for i in (3, 0, 1, 2)]
        declarations = ""
        if declared:
            declarations = "(declare (type simple-vector v) (type (signed-byte 40) x))"
            reads = [f"(the (signed-byte 8) {read})" for read in reads]
        call(f"(defun bench-add (v x) {declarations} (+ x {' '.join(reads)}))")
        call("(defun bench-method (n v) (declare (notinline bench-add)) "
             "(let ((x 0)) (dotimes (i n x) (setf x (bench-add v x)))))")
        call("(defparameter *op* (vector 1 -2 3 1))")
    elif designator == "two-symbols":
        call("(defun bench-add (x) (+ x 3))")
        call("(defun bench-other (x) (+ x 4))")
        call("(defun bench-method (n op other) (let ((x 0)) "
             "(dotimes (i n x) (setf x (funcall other (funcall op x))))))")
        call("(defparameter *op* 'bench-add)")
        call("(defparameter *other* 'bench-other)")
    elif designator:
        call("(defun bench-add (x) (+ x 3))")
        call("(defun bench-method (n op) (let ((x 0)) "
             "(dotimes (i n x) (setf x (funcall op x)))))")
        target = "#'bench-add" if designator == "function" else "'bench-add"
        call(f"(defparameter *op* {target})")
    else:
        text = Path(__file__).resolve().parents[1].joinpath("thesis.lisp").read_text()
        block = text[text.index("(defclass bench-adder"):text.index("(defun bench-closure")]
        if alternate:
            block = block[:block.index("(defun bench-method")]
            if siblings:
                # Share the reader, but require a different primary for each class.
                block = block.replace("(defclass bench-adder", "(defclass bench-base").replace(
                    "(defgeneric", "(defclass bench-adder (bench-base) ())\n(defgeneric")
                block += ("(defclass bench-child (bench-base) ())\n"
                          "(defmethod bench-add ((op bench-child) x) (+ x 1 (bench-delta op)))\n")
            else:
                block += "(defclass bench-child (bench-adder) ())\n"
            block += (
                "(defun bench-method (n op other) (let ((x 0)) "
                "(dotimes (i n x) (setf x (bench-add (if (evenp i) op other) x)))))")
        for form in block.strip().replace("\n  ", " ").splitlines():
            call(form)
        call("(defparameter *op* (make-instance 'bench-adder :delta 3))")
        if alternate:
            call(f"(defparameter *other* (make-instance 'bench-child :delta {3 if siblings else 4}))")
    start = time.monotonic()
    while True:
        sample(20000 if named else 5000)
        if ready():
            break
        assert time.monotonic() - start < 30, (binary, expected)
        time.sleep(.02)
    if warm_batches:
        before = time.clock_gettime_ns(clock)
        for _ in range(warm_batches):
            sample(50000)
        cpu = time.clock_gettime_ns(clock) - before
        assert ready()
        # Read the child's promotion log without moving its file offset.
        if log:
            fd = log.fileno()
            rows = os.pread(fd, os.fstat(fd).st_size, 0).decode(errors="replace").splitlines()
            promoted = [row.split("::")[-1].strip('"') for row in rows
                        if row.startswith("T2\t") and '"EGCL-CLOS::' in row]
            print(binary, "MOP", promoted, file=sys.stderr)
        print(binary, "warm batches CPU ns", cpu, file=sys.stderr)
    print(binary, "warmup", round(time.monotonic() - start, 4), file=sys.stderr)
    if primary and not sbcl:
        call("(defparameter *primary* (loop for v across (aref (nth-value 1 "
             "(egcl.xc::loaded-core #'bench-add)) 3) when (and (simple-vector-p v) "
             "(= (length v) 16)) return (svref (svref v 11) 1)))")
        count = "(egcl-ext:function-invoke-count *primary*)"
        before = int(call(count))
        sample(1000)
        print(binary, "primary entries per 1000", int(call(count)) - before, file=sys.stderr)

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
    parser.add_argument("--baseline-iterations", type=int, help="iterations for a slower EGCL baseline")
    parser.add_argument("--sbcl-iterations", type=int, default=80000000)
    parser.add_argument("--default-promotion", action="store_true",
                        help="use the ordinary bundle's automatic policy for T2 runs")
    promotion = parser.add_mutually_exclusive_group()
    promotion.add_argument("--baseline-t1-generics", action="store_true")
    promotion.add_argument("--t1", action="store_true", help="keep both EGCL workloads in T1")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--funcall", choices=["function", "symbol", "two-symbols"],
                      help="two-symbols makes two alternating calls per iteration")
    parser.add_argument("--declared", action="store_true", help="declare vector and integer ranges")
    mode.add_argument("--first-present", action="store_true", help="search 16 slots across a call")
    mode.add_argument("--vector", action="store_true", help="four constant-index reads per named call")
    parser.add_argument("--twice", action="store_true", help="--vector reads each of 1024 slots twice per iteration")
    parser.add_argument("--fixed-reader", action="store_true", help="read the fixed first receiver")
    mode.add_argument("--second-classes", type=int, choices=(1, 2, 4, 8, 16, 32),
                      help="cycle through a vector of second-argument classes")
    mode.add_argument("--class-pairs", action="store_true", help="alternate second argument classes")
    mode.add_argument("--siblings", action="store_true", help="alternate disjoint primary methods")
    mode.add_argument("--alternate", action="store_true", help="alternate parent and child receivers")
    mode.add_argument("--primary", action="store_true", help="a single arithmetic primary without slot reads")
    mode.add_argument("--named", action="store_true", help="call an undeclared redefinable function")
    shape = parser.add_mutually_exclusive_group()
    shape.add_argument("--two-values", action="store_true", help="bind both results of --named")
    shape.add_argument("--wrapper", action="store_true", help="follow two --named calls")
    shape.add_argument("--repeated", action="store_true", help="reuse a reversed sum inside --named")
    parser.add_argument("--sbcl-inline", action="store_true",
                        help="give SBCL fixnum declarations and explicit INLINE for --named")
    parser.add_argument("--warm-batches", type=int, default=0,
                        help="run additional 50000-iteration batches to warm saved helpers")
    parser.add_argument("--pairs", type=int, default=15)
    args = parser.parse_args()
    if (args.two_values or args.wrapper or args.repeated) and not args.named:
        parser.error("--two-values, --wrapper and --repeated require --named")
    if args.sbcl_inline and not (args.named and "sbcl" in (args.baseline, args.candidate)):
        parser.error("--sbcl-inline requires --named with SBCL")
    if args.warm_batches < 0:
        parser.error("--warm-batches must be nonnegative")
    if args.fixed_reader and not args.second_classes:
        parser.error("--fixed-reader requires --second-classes")
    if (args.declared or args.twice) and not args.vector:
        parser.error("--declared and --twice require --vector")
    if args.t1 and "sbcl" in (args.baseline, args.candidate):
        parser.error("--t1 requires two EGCL workloads")
    if (args.funcall or args.vector or args.first_present or args.primary or args.named) and args.baseline_t1_generics:
        parser.error("--baseline-t1-generics requires CLOS")
    rng = random.Random(771)
    ratios = []
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["pair", "binary", "iterations", "cpu_ns"])
    with ExitStack() as stack:
        runs = []
        for i, binary in enumerate((args.baseline, args.candidate)):
            tiers = "(2 1 1)" if i == 0 and args.baseline_t1_generics else "(2 2 2)"
            if (args.funcall and args.funcall != "two-symbols") or args.vector or args.primary or args.named:
                tiers = "(1 1)" if args.t1 else "(2 2)"
            elif args.t1:
                tiers = "(1 1 1)"
            n = args.sbcl_iterations if binary == "sbcl" else args.iterations
            if i == 0 and binary != "sbcl" and args.baseline_iterations:
                n = args.baseline_iterations
            proc, measure = prepare(stack, binary, tiers, n, args.alternate, args.funcall,
                                    args.vector, args.declared, args.siblings, args.class_pairs,
                                    args.second_classes, args.fixed_reader, args.warm_batches,
                                    args.first_present, args.default_promotion, args.primary, args.named,
                                    args.sbcl_inline, args.two_values, args.wrapper, args.repeated, args.twice)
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
