# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time two automatically promoted FIB bodies in the same process on Linux."""
import argparse
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
source = here.parents[1] / "tests/preview/real-fib.lisp"
batch = here / "batch.lisp"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cpu", type=int)
parser.add_argument("--identical", action="store_true", help="install default code twice")
args = parser.parse_args()
os.sched_setaffinity(0, {args.cpu})
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow("pair offset cpu mode order sample count cpu_ns wall_ns train_cpu_ns compile_ns bytes".split())


def egcl(path, pair, offset):
    first = "AB" if pair % 2 == 0 else "BA"
    # Warm both bodies, then balance both positions within each batch size.
    requests = [(arm, "27", 1) for arm in first]
    for repeat in range(4):
        for count in ((1, 64) if repeat % 2 == 0 else (64, 1)):
            requests.extend((arm, "27", count) for arm in first + first[::-1])
    requests.extend((arm, n, 1) for n in ("6.0", "16") for arm in first)
    order = "".join(a for a, _, _ in requests)
    env = {k: v for k, v in os.environ.items() if not k.startswith("EGCL_")}
    env.update(EGCL_T2_PAIR=order, EGCL_DUMP_PROMOTIONS="1", EGCL_T2_OFFSET=str(offset),
               EGCL_STORE_CALL_RESULTS="0" if args.identical else "1")
    command = [os.environ.get("EGCL", "target/release/egcl"), "--tier", "auto", "--trace",
               "--entry", "bench-fib", "--script", str(path), "20", "1"]
    for _, n, count in requests:
        command.extend(["--next", n, str(count)])
    p = subprocess.run(command, text=True, capture_output=True, env=env, timeout=240)
    if p.returncode:
        raise RuntimeError(p.stderr[-1000:])
    expected = {"20": 6765, "27": 196418, "6.0": 8.0, "16": 987}
    assert p.stdout.splitlines() == ["6765"] + [str(expected[n] * count) for _, n, count in requests]
    assert re.findall(r"^selected=(.)$", p.stderr, re.M) == list(order)
    assert re.findall(r"deoptimizations=(\d+)", p.stderr) == ["0"] * 35 + ["12", "12", "0", "0"]
    sections = p.stderr.split("paired=")[1:]
    assert [s[0] for s in sections] == list(first)
    info = {}
    for section in sections:
        arm = section[0]
        size, compile_ns, actual = re.match(
            r". name=FIB heat=21891 exits=4 text=(\d+) compile-ns=(\d+) offset=(\d+)", section
        ).groups()
        assert int(actual) == offset
        assert section.count("-> +0006") == 2 and section.count("  jo ") == 1
        assert re.findall(r"return roots=(0x[0-9a-f]+)", section) == ["0x1", "0x10"]
        register = arm == "B" or args.identical
        assert ("resume AfterCall 10, primary=RBX" in section) == register
        assert ("  mov [rbp-40h],rax" in section) != register
        info[arm] = (compile_ns, size)
    times = re.findall(r"invoke-ns=(\d+) invoke-cpu-ns=(\d+)", p.stderr)
    assert len(times) == len(requests) + 1
    for index, ((arm, _, count), (wall, cpu)) in enumerate(zip(requests[2:-4], times[3:-4], strict=True)):
        mode = ("copy" if args.identical else "stack") if arm == "A" else "register"
        writer.writerow([pair, offset, args.cpu, mode, first, index, count, cpu, wall, times[0][1], *info[arm]])
    sys.stdout.flush()


def sbcl(path, mode, pair, offset):
    form = """(progn
      (assert (= (bench-fib 27 1) 196418))
      (dotimes (i 8)
        (let* ((start (get-internal-real-time)) (cpu (get-internal-run-time))
               (sum (bench-fib 27 64))
               (used (- (get-internal-run-time) cpu)) (end (get-internal-real-time)))
          (assert (= sum (* 64 196418)))
          (format t "~D ~D~%" (round (* 1000000000 used) internal-time-units-per-second)
                  (round (* 1000000000 (- end start)) internal-time-units-per-second)))))"""
    out = subprocess.check_output(["sbcl", "--noinform", "--no-userinit", "--no-sysinit",
                                   "--non-interactive", "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))",
                                   "--load", str(path), "--load", str(batch), "--eval", form], text=True)
    assert len(out.splitlines()) == 8
    for index, row in enumerate(out.splitlines()):
        cpu, wall = map(int, row.split())
        writer.writerow([pair, offset, args.cpu, mode, "", index, 64, cpu, wall, "", "", ""])


with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "fib.lisp"
    path.write_text(source.read_text() + "\n" + batch.read_text())
    for pair, offset in enumerate([0, 16, 32, 48, 48, 32, 16, 0]):
        jobs = [(source, "sbcl"), (here / "fib.lisp", "fixnum"), (here / "bounded.lisp", "bounded")]
        if pair % 2 == 0:
            egcl(path, pair, offset)
        if not args.identical:
            for item in (reversed(jobs) if pair % 2 else jobs):
                sbcl(*item, pair, offset)
        if pair % 2:
            egcl(path, pair, offset)
