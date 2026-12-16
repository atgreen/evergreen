# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure symbol lookup through Alexandria CONJOIN using profiled EGCL or SBCL."""
import argparse
from contextlib import ExitStack
import csv
import os
import select
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from local import process_clock


def trial(binary, registry, mode, width, iterations, counts, arguments=1, allow_untracked=False):
    sbcl = str(binary) == "sbcl"
    predicates = ["integerp", "plusp", "oddp", "realp", "numberp"][:width]
    params = " ".join(f"x{i}" for i in range(arguments))
    bodies = [f"(> x0 {i})" if arguments else "t" for i in range(width)]
    defs = [f"(defun check-{i} ({params}) {body})" for i, body in enumerate(bodies)]
    actuals = (" 7" if width <= 7 else " 17") * arguments
    names = [f"check-{i}" for i in range(width)]
    relay = mode in ("relay", "fixed")
    prefix = "#'" if relay or mode == "object" else "'"
    args = " ".join(prefix + key for key in (predicates if mode == "builtin" else names))
    with ExitStack() as stack:
        home = stack.enter_context(tempfile.TemporaryDirectory())
        log = stack.enter_context(tempfile.TemporaryFile())
        env = dict(HOME=home, PATH="/nonexistent", LANG="C.UTF-8",
                   CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)',
                   EGCL_AUTO_T2="0" if counts else "background")
        command = (["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger",
                    "--eval", "(require :asdf)",
                    "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))",
                    "--script", "/dev/stdin"] if sbcl else [binary.resolve()])
        if sbcl:
            env["PATH"] = os.environ["PATH"]
        p = stack.enter_context(subprocess.Popen(
            command, cwd=home, env=env, text=True, stdin=-1, stdout=-1, stderr=log))

        def call(form):
            if sbcl:
                form = f'(progn (format t "~A~%" (let ((*standard-output* *error-output*)) {form})) (finish-output))'
            print(form, file=p.stdin, flush=True)
            if not select.select([p.stdout], [], [], 90)[0]:
                p.kill()
                raise TimeoutError(form)
            value = p.stdout.readline().strip()
            if not value:
                raise RuntimeError((form, os.pread(log.fileno(), 300, 0)))
            return value

        def check(form, expected):
            value = call(form)
            if value != expected:
                raise RuntimeError((form, value, expected))

        check("(asdf:load-system :alexandria)", "T")
        for form in defs:
            call(form)
        call(f"(defparameter *test* (alexandria:conjoin {args}))")
        if mode == "relay":
            call("(defun relay (fn &rest args) (apply fn args))")
        elif mode == "fixed":
            call("(defun relay (fn x) (funcall fn x))")
        operator = "relay" if relay else "funcall"
        call("(defun exercise (fn n) (let ((k 0)) (dotimes (i n k) "
             f"(when ({operator} fn{actuals}) (incf k)))))")
        query = "(egcl-ext:function-tier 'exercise)"
        if relay:
            query = f"(min {query} (egcl-ext:function-tier 'relay))"
        # A width-one CONJOIN returns the designator itself. With
        # several predicates the timed function is a lifted closure.
        closure = ""
        if not sbcl and width > 1:
            closure = call("(egcl-ext:function-tier *test*)")
            if closure == "NIL":
                if not allow_untracked:
                    raise RuntimeError("untracked CONJOIN closure")
            else:
                query = f"(min {query} (egcl-ext:function-tier *test*))"
        clock = process_clock(p.pid)
        start = time.clock_gettime_ns(clock)
        if not counts:
            for _ in range(100):
                check("(exercise *test* 20000)", "20000")
                if sbcl or call(query) == "2":
                    break
                time.sleep(.02)
            if not sbcl:
                check(query, "2")
            check("(exercise *test* 100000)", "100000")
        warm = time.clock_gettime_ns(clock) - start
        start = time.clock_gettime_ns(clock)
        result = call(f"(exercise *test* {iterations})")
        elapsed = time.clock_gettime_ns(clock) - start
        if result != str(iterations):
            raise RuntimeError((result, iterations))
        if not sbcl:
            check(query, "1" if counts else "2")
            if closure:
                closure = call("(egcl-ext:function-tier *test*)")
        p.communicate("" if sbcl else ":quit\n", timeout=30)
        if p.returncode:
            raise RuntimeError(p.returncode)
        if not counts:
            return warm, elapsed, "", closure
        log.seek(0)
        entries = {}
        for line in log:
            fields = line.rstrip().split(b"\t")
            if len(fields) == 7 and fields[0] == b"T1" and fields[4] == b"entry":
                entries[fields[6]] = int(fields[5])
        if b'"EGCL-HASH::%DESIGNATOR-RESOLVER"' not in entries:
            raise RuntimeError("missing entry counters, use a --profile bundle")
        return warm, elapsed, entries.get(b'"EGCL-HASH::%LOOKUP-DESIGNATOR"', 0), closure


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("registry", type=Path)
    parser.add_argument("binaries", type=Path, nargs="+")
    parser.add_argument("--counts", action="store_true", help="disable T2, count whole-process lookups")
    parser.add_argument("--iterations", type=int, default=10000)
    parser.add_argument("--sbcl-iterations", type=int, default=50000000)
    parser.add_argument("--pairs", type=int, default=1)
    parser.add_argument("--widths", type=int, choices=range(1, 14), nargs="+", default=range(1, 6))
    parser.add_argument("--arguments", type=int, choices=(0, 1, 2, 8), default=1,
                        help="arguments per predicate (non-unary trials use function objects only)")
    relays = parser.add_mutually_exclusive_group()
    relays.add_argument("--relay", action="store_true",
                        help="pass one function object through a named &rest/APPLY relay")
    relays.add_argument("--fixed-relay", action="store_true",
                        help="pass one function object through a named unary FUNCALL relay")
    parser.add_argument("--allow-untracked", action="store_true",
                        help="allow older baselines that cannot identify the closure tier")
    args = parser.parse_args()
    if args.counts and Path("sbcl") in args.binaries:
        parser.error("--counts requires profiled EGCL")
    registry = args.registry.resolve(strict=True)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["pair", "binary", "mode", "predicates", "iterations",
                  "warm_cpu_ns", "cpu_ns", "lookups", "closure_tier"])
    modes = ("symbol", "object", "builtin") if args.arguments == 1 else ("object",)
    if args.fixed_relay:
        if args.arguments != 1:
            parser.error("--fixed-relay requires one argument")
        args.widths, modes = (1,), ("fixed",)
    elif args.relay:
        args.widths, modes = (1,), ("relay",)
    for width in args.widths:
        for mode in modes:
            if mode == "builtin" and width > 5:
                continue
            for pair in range(args.pairs):
                for binary in args.binaries[::1 if pair % 2 == 0 else -1]:
                    n = args.sbcl_iterations if str(binary) == "sbcl" else args.iterations
                    row = trial(binary, registry, mode, width, n, args.counts, args.arguments,
                                args.allow_untracked)
                    out.writerow([pair, binary, mode, width, n, *row])
                    sys.stdout.flush()


if __name__ == "__main__":
    main()
