# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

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
comparisons = {"--pairs": ("indirect", "direct"), "--frames": ("framed", "frameless"),
               "--reuse": ("repeat", "reuse"), "--literal": ("store", "defer"),
               "--roots": ("dense", "sparse"), "--offsets": ("separate", "lea"),
               "--results": ("stack", "register")}
if len(sys.argv) > 3 or (len(sys.argv) == 3 and sys.argv[2] not in comparisons):
    raise SystemExit("usage: auto.py [CPU [" + " | ".join(comparisons) + "]]")
paired = len(sys.argv) == 3
modes = comparisons[sys.argv[2]] if paired else ("auto-generic", "auto")
writer.writerow((["pair", "offset"] if paired else []) +
                ["mode", "cpu", "training_cpu_ns", "compile_wall_ns", "bytes", "guards",
                 "sample", "fib27_cpu_ns", "fib27_wall_ns"])


def measure(mode, prefix):
    # Alternate inputs without restarting the process or replaying definitions.
    args = [binary, "--tier", "auto" if paired else mode, "--trace", "--entry", "fib", "--script",
            str(source), "20"] + ["--next", "27"] * 9 + ["--next", "6.0", "--next", "16"]
    env = os.environ.copy()
    if paired:
        lea = mode in ("lea", "stack", "register")
        sparse = lea or mode in ("sparse", "separate")
        defer = sparse or mode in ("dense", "defer")
        reuse = defer or mode in ("store", "reuse")
        env.update(EGCL_DUMP_PROMOTIONS="1", EGCL_T2_OFFSET=str(prefix[1]),
                   EGCL_DISABLE_DIRECT_SELF_CALLS=str(int(mode == "indirect")),
                   EGCL_DISABLE_FRAMELESS_RETURNS=str(int(mode == "framed")),
                   EGCL_DISABLE_ENTRY_REUSE=str(int(not reuse)),
                   EGCL_KEEP_ENTRY_LITERAL=str(int(not defer)),
                   EGCL_DENSE_RETURNS=str(int(not sparse)),
                   EGCL_DISABLE_ARGUMENT_OFFSETS=str(int(not lea)),
                   EGCL_STORE_CALL_RESULTS=str(int(mode != "register")))
    result = subprocess.run(args, capture_output=True, text=True, check=True, timeout=240, env=env)
    assert result.stdout.splitlines() == ["6765"] + ["196418"] * 9 + ["8.0", "987"]
    (guards, size, compile_ns), = re.findall(
        r"promoted=FIB heat=21891 exits=(\d+) text=(\d+) compile-ns=(\d+)", result.stderr)
    stops = list(map(int, re.findall(r"deoptimizations=(\d+)", result.stderr)))
    assert stops == [0] * 10 + [0 if mode == "auto-generic" else 12, 0]
    if paired:
        assert result.stderr.count("  jo ") == 1
        if lea or mode == "separate":
            assert result.stderr.count("  lea rdi,[") == (2 if lea else 0)
            assert result.stderr.count("  mov rdi,rax") == (0 if lea else 2)
        if mode in ("stack", "register"):
            assert ("resume AfterCall 10, primary=RBX" in result.stderr) == (mode == "register")
            assert ("  mov [rbp-40h],rax" in result.stderr) == (mode == "stack")
        if sparse or mode == "dense":
            masks = re.findall(r"return roots=(0x[0-9a-f]+)", result.stderr)
            assert masks == (["0x1", "0x10"] if sparse else [])
            entry, body = result.stderr.split("resume Before 1,", 1)
            assert ("  movups " in entry) == (mode == "dense")
            if sparse:
                assert "  movups " in body and "  movlps " in body
        if mode in ("repeat", "reuse", "store", "defer"):
            assert ("  cmp rsi,rdx" in result.stderr) == (mode == "repeat")
            assert ("resume Before 1, resume Before 2" in result.stderr) == (mode == "defer")
        target = "+0000" if mode == "framed" else "+0006"
        assert result.stderr.count("-> " + target) == (0 if mode == "indirect" else 2)
        assert result.stderr.count("call qword [rax+5]") == (2 if mode == "indirect" else 0)
        if mode in ("framed", "frameless"):
            early = result.stderr.split("; FIB T2 ")[1].split("ret\n")[0]
            assert ("push rbp" in early) == (mode == "framed")
            assert early.count("  +") == (14 if mode == "framed" else 9)
    samples = re.findall(r"invoke-ns=(\d+) invoke-cpu-ns=(\d+)", result.stderr)
    assert len(samples) == 12
    for i, (wall, used) in enumerate(samples[1:10]):
        writer.writerow(prefix + [mode, cpu, samples[0][1], compile_ns, size, guards, i, used, wall])
    sys.stdout.flush()


# Same undeclared definition. Batch to amortize SBCL's elapsed-time resolution.
form = """(dotimes (i 9)
           (let* ((start (get-internal-real-time)) (cpu (get-internal-run-time))
                  (sum (loop repeat 64 sum (fib 27)))
                  (used (- (get-internal-run-time) cpu)) (end (get-internal-real-time)))
             (assert (= sum (* 64 196418)))
             (dolist (ticks (list used (- end start)))
               (format t "~D " (round (* 1000000000 ticks) (* 64 internal-time-units-per-second))))
             (terpri)))"""
for index, offset in enumerate([0, 16, 32, 48, 48, 32, 16, 0] if paired else [0]):
    prefix = [index, offset] if paired else []
    for tier in reversed(modes) if index % 2 else modes:
        measure(tier, prefix)
    out = subprocess.check_output(["sbcl", "--noinform", "--no-userinit", "--no-sysinit",
                                   "--non-interactive", "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))",
                                   "--load", str(source), "--eval", form], text=True)
    assert len(out.splitlines()) == 9
    for i, row in enumerate(out.splitlines()):
        writer.writerow(prefix + ["sbcl", cpu, "", "", "", "", i, *row.split()])
    sys.stdout.flush()
