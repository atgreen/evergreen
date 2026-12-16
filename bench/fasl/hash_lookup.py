# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare GETHASH hits and misses on the same dense fixnum keys."""
import argparse
import csv
import random
import statistics
import tempfile
import subprocess
import sys
from pathlib import Path

from alexandria import DRIVER, SBCL, request


def lookup(p, base):
    expected = "2148007936" if base == 0 else "-1048576"
    return request(p, f"(run-lookups *lookup-table* {base} 1048576)", expected)


def measure(binary, order, adaptive=False, require_t2=()):
    sbcl = str(binary) == "sbcl"
    cmd = SBCL + ["--eval", DRIVER, "--quit"] if sbcl else [binary.resolve()]
    policy = "(declare (optimize (speed 3) (safety 1)))" if adaptive else ""
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile() as log:
        env = None
        if adaptive and not sbcl:
            env = dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="adaptive",
                       EGCL_PERF_MAP=str(Path(home) / "jit.map"))
        with subprocess.Popen(cmd, stdin=-1, stdout=-1, stderr=log, env=env, bufsize=0) as p:
            try:
                request(p, "(defparameter *lookup-table* (make-hash-table :test 'eql :size 4096))",
                        "*LOOKUP-TABLE*")
                request(p, "(dotimes (i 4096) (setf (gethash i *lookup-table*) (1+ i)))", "NIL")
                request(p, f"""(defun run-lookups (table base n) {policy}
                  (let ((sum 0))
                    (dotimes (i n sum)
                      (incf sum (gethash (+ base (logand i 4095)) table -1)))))""", "RUN-LOOKUPS")
                if adaptive:
                    for _ in range(43):
                        lookup(p, 0)
                    if not sbcl:
                        names = {line.split(maxsplit=2)[2] for line in
                                 (Path(home) / "jit.map").read_text().splitlines()}
                        if not ({"T2:EGCL-HASH::%FIND-ENTRY", "T2:EGCL-HASH::%GETHASH-UNLOCKED",
                                 "T2:EGCL-HASH::%GETHASH-SIMPLE"}
                                & names and "T2:COMMON-LISP-USER::RUN-LOOKUPS" in names):
                            raise RuntimeError("missing T2 caller or hash probe after warmup")
                        missing = {f"T2:{name}" for name in require_t2} - names
                        if missing:
                            raise RuntimeError(f"missing after warmup: {sorted(missing)}")
                times = {base: [] for base in order}
                for _ in range(5 if adaptive else 1):
                    for base in order:
                        times[base].append(lookup(p, base))
                p.stdin.close()
                if p.wait(30):
                    raise RuntimeError(p.returncode)
            finally:
                if p.poll() is None:
                    p.kill()
    return {k: statistics.median(v) for k, v in times.items()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs=2)
    parser.add_argument("--adaptive", action="store_true", help="warm profiled EGCL or sbcl at speed 3")
    parser.add_argument("--pairs", type=int, default=21)
    reference = parser.add_mutually_exclusive_group()
    reference.add_argument("--dispatch-triples", action="store_true",
                           help="compare old and specialized probes with optimized SBCL")
    reference.add_argument("--with-sbcl", action="store_true",
                           help="include optimized SBCL in each adaptive round")
    parser.add_argument("--require-t2", action="append", default=[], metavar="NAME",
                        help="require an additional EGCL function in the T2 map after warmup")
    args = parser.parse_args()
    if args.require_t2 and not args.adaptive:
        parser.error("--require-t2 needs --adaptive")
    cases = [("before", args.binary[0], []), ("after", args.binary[1], [])]
    if args.dispatch_triples or args.with_sbcl:
        if not args.adaptive or Path("sbcl") in args.binary:
            parser.error("three-way comparisons need --adaptive and two EGCL binaries")
    if args.with_sbcl:
        cases.append(("sbcl", Path("sbcl"), []))
    if args.dispatch_triples:
        cases = [("before", args.binary[0], ["EGCL-HASH::%GETHASH", "EGCL-HASH::%HASH",
                                           "EGCL-HASH::%GETHASH-UNLOCKED"]),
                 ("after", args.binary[1], ["EGCL-HASH::%GETHASH", "EGCL-HASH::%GETHASH-SIMPLE"]),
                 ("sbcl", Path("sbcl"), [])]
    rng = random.Random(690)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["pair", "order", "binary", "first", "hit_ms", "miss_ms"])
    for pair in range(args.pairs):
        order = [0, 4096] if pair % 2 == 0 else [4096, 0]
        for index, (label, binary, required) in enumerate(rng.sample(cases, len(cases))):
            times = measure(binary, order, args.adaptive, args.require_t2 + required)
            writer.writerow([pair, index, label,
                             "miss" if order[0] else "hit", times[0], times[4096]])
            sys.stdout.flush()
