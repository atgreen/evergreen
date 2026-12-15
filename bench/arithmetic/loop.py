# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare two loop-worker profile images, or use sbcl as the baseline."""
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

root = Path(__file__).resolve().parents[2]
source = root / "tests/asdf/loop-worker.lisp"


def sample(binary, n, signal, t1=False):
    name = "loop-worker::signal-loop" if signal else "loop-worker::accumulate-step"
    args_lisp = "7" if signal else "1 2"

    def expected(count):
        return 128 * count + 7 if signal else 2 * count + 1

    sbcl = binary == "sbcl"
    args = (["sbcl", "--noinform", "--no-sysinit", "--no-userinit", "--disable-debugger",
             "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))",
             "--load", str(root / "lisp/asdf.lisp"), "--load", str(source),
             "--script", "/dev/stdin"]
            if sbcl else [str(Path(binary).resolve())])
    with tempfile.TemporaryDirectory() as work:
        env = dict(os.environ) if sbcl else dict(PATH="/nonexistent", HOME=work,
                                                EGCL_PERF_JITDUMP="profile.dump")
        if not sbcl and not t1:
            env["EGCL_AUTO_T2"] = "background"
        with subprocess.Popen(args, cwd=work, env=env, text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=None if sbcl else subprocess.DEVNULL) as proc:
            def call(form):
                if sbcl:
                    form = f'(progn (format t "~D~%" {form}) (finish-output))'
                print(form, file=proc.stdin, flush=True)
                if not select.select([proc.stdout], [], [], 30)[0]:
                    raise TimeoutError(form)
                return int(proc.stdout.readline())

            def cpu():
                fields = Path(f"/proc/{proc.pid}/stat").read_text().rsplit(")", 1)[1].split()
                return int(fields[11]) + int(fields[12])

            try:
                assert call(f"({name} 20000 {args_lisp})") == expected(20000)
                tier = f"(egcl-ext:function-tier '{name})"
                if signal:
                    combine = "max" if t1 else "min"
                    tier = f"({combine} {tier} (egcl-ext:function-tier 'uiop/launch-program::%signal-to-exit-code))"
                if not sbcl and t1:
                    assert call(tier) == 1
                elif not sbcl:
                    deadline = time.monotonic() + 30
                    while call(tier) != 2:
                        if time.monotonic() > deadline:
                            raise TimeoutError("T2 promotion")
                        time.sleep(.01)
                assert call(f"({name} 10000000 {args_lisp})") == expected(10000000)
                ticks = cpu()
                start = time.monotonic_ns()
                result = call(f"({name} {n} {args_lisp})")
                elapsed = time.monotonic_ns() - start
                cpu_ms = (cpu() - ticks) * 1000 / os.sysconf("SC_CLK_TCK")
                assert result == expected(n)
                if elapsed < 200_000_000:
                    raise ValueError("increase --iterations to measure at least 200 ms")
                offset = size = ""
                if not sbcl and t1:
                    assert call(tier) == 1
                elif not sbcl:
                    assert call(tier) == 2
                    dump = Path(work, "profile.dump").read_bytes()
                    pos = dump.index(b"T2:" + name.upper().encode() + b"\0")
                    offset = int.from_bytes(dump[pos-24:pos-16], "little") % 64
                    size = int.from_bytes(dump[pos-16:pos-8], "little")
                measurement = result, elapsed, cpu_ms, offset, size
            finally:
                if proc.poll() is None:
                    proc.communicate("" if sbcl else ":quit\n", timeout=15)
            assert proc.returncode == 0
            return measurement


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    parser.add_argument("--pairs", type=int, default=21)
    parser.add_argument("--signal", action="store_true", help="measure the linked UIOP call loop")
    parser.add_argument("--iterations", type=int)
    parser.add_argument("--t1", action="store_true", help="disable promotion and verify T1 on EGCL")
    args = parser.parse_args()
    if args.iterations is None:
        args.iterations = 300_000_000 if args.signal else 1_250_000_000
    rng = random.Random(771)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["pair", "version", "iterations", "result", "wall_ns", "cpu_ms",
                  "entry_mod64", "code_bytes"])
    ratios = []
    for pair in range(args.pairs):
        order = [("baseline", args.baseline), ("candidate", args.candidate)]
        rng.shuffle(order)
        times = {}
        for label, binary in order:
            row = sample(binary, args.iterations, args.signal, args.t1)
            times[label] = row[1]
            out.writerow([pair, label, args.iterations, *row])
            sys.stdout.flush()
        ratios.append(times["candidate"] / times["baseline"])
    dist = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(10000))
    print(f"wall ratio {median(ratios):.4f} 95% [{dist[250]:.4f}, {dist[9750]:.4f}]",
          file=sys.stderr)


if __name__ == "__main__":
    main()
