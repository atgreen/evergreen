# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare four ways to add 128 in one profiled process on Linux."""
import argparse
import os
from pathlib import Path
import random
import select
from statistics import median
import subprocess
import tempfile
import time

fn = "uiop/launch-program::%signal-to-exit-code"
variants = {
    "loop-worker::signal-loop": None,
    "named": f"({fn} x)",
    "pointer": "(funcall f x)",
    "local": "(+ 128 x)",
}
iterations = 500_000


def measure(binary, work, background):
    env = dict(HOME=str(work), PATH='/nonexistent')
    if background:
        env['EGCL_AUTO_T2'] = 'background'
    trace = work / "trace"
    with trace.open("w") as err, subprocess.Popen(
            [binary], cwd=work, env=env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, text=True) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            if not select.select([proc.stdout], [], [], 30)[0]:
                raise TimeoutError(form)
            result = proc.stdout.readline().strip()
            if not result:
                raise RuntimeError(trace.read_text()[:500])
            return result

        try:
            for name, body in variants.items():
                if body:
                    result = call(f"(defun {name} (n x f) (dotimes (i n x) (setq x {body})))")
                    assert result == name.upper(), result
            stat = Path(f"/proc/{proc.pid}/schedstat")
            order = list(variants)
            rows = {name: [] for name in order}
            rng = random.Random(13)
            if background:
                for name in order:
                    extra = f" #'{fn}" if variants[name] else ""
                    assert call(f"({name} {iterations} 7{extra})") == str(iterations * 128 + 7)
                tiers = " ".join(f"(egcl-ext:function-tier '{name})" for name in [*order, fn])
                deadline = time.monotonic() + 15
                while call(f"(list {tiers})") != "(2 2 2 2 2)":
                    assert time.monotonic() < deadline, trace.read_text()[:700]
                    time.sleep(0.01)
            for _ in range(8):
                rng.shuffle(order)
                for name in order:
                    extra = f" #'{fn}" if variants[name] else ""
                    start = int(stat.read_text().split()[0])
                    result = call(f"({name} {iterations} 7{extra})")
                    elapsed = int(stat.read_text().split()[0]) - start
                    assert result == str(iterations * 128 + 7), (name, result)
                    rows[name].append(elapsed / iterations)
            # Only the local arithmetic case omits the call.
            if not background:
                assert call(f"(egcl-ext:function-invoke-count '{fn})") == str(3 * 8 * iterations)
            else:
                assert call(f"(list {tiers})") == "(2 2 2 2 2)"
            proc.communicate(":quit\n", timeout=30)
            assert proc.returncode == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    print("T2" if background else "T1", "CPU ns/iteration", {name: median(row[1:]) for name, row in rows.items()})
    for row in trace.read_text().splitlines():
        if row.endswith('"EGCL-PACKAGES::%FDEFINITION"'):
            print("FDEFINITION calls", row.split("\t")[5])


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path, nargs="?",
                    default=Path(__file__).resolve().parents[2] / "target/release/egcl")
parser.add_argument("--background", action="store_true", help="wait for all five functions to reach T2")
args = parser.parse_args()
os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
with tempfile.TemporaryDirectory() as directory:
    measure(args.binary.resolve(), Path(directory), args.background)
