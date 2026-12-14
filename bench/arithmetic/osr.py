# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure the first long call after worker startup in a profiled loop-worker bundle."""
import argparse
from itertools import permutations
from pathlib import Path
import select
from statistics import median
import subprocess
import tempfile
import time

name = "LOOP-WORKER::ACCUMULATE-STEP"
trips = 100_000_000


def cpu(proc):
    # The worker stays alive until :quit. Keep its CPU separate from
    # the main thread even when the kernel schedules them concurrently.
    tasks = Path(f"/proc/{proc.pid}/task")
    return {int(p.name): int((p / "schedstat").read_text().split()[0]) for p in tasks.iterdir()}


def trial(binary, mode):
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile(mode="w+") as err, \
            subprocess.Popen([binary], cwd=home, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=err, text=True, env=dict(HOME=home, PATH="/nonexistent",
                                                             EGCL_AUTO_T2="" if mode == "t1" else mode)) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            assert select.select([proc.stdout], [], [], 60)[0], form
            value = proc.stdout.readline().strip()
            assert value, form
            return value

        try:
            assert call("(dotimes (i 1024) (asdf:asdf-version))") == "NIL"
            deadline = time.monotonic() + 30
            while mode != "t1" and call("(egcl-ext:function-tier 'asdf:asdf-version)") != "2":
                assert time.monotonic() < deadline
                time.sleep(0.005)
            assert call(f"(egcl-ext:function-tier '{name})") == "1"
            before = cpu(proc)
            start = time.monotonic_ns()
            result = call(f"({name} {trips} 7 3)")
            elapsed = time.monotonic_ns() - start
            after = cpu(proc)
            assert before.keys() == after.keys()
            owner = after[proc.pid] - before[proc.pid]
            other = sum(after.values()) - sum(before.values()) - owner
            assert result == str(3 * trips + 7), result
            proc.communicate(":quit\n", timeout=30)
            assert proc.returncode == 0
        finally:
            if proc.poll() is None:
                proc.kill()
        err.seek(0)
        rows = [line.split("\t") for line in err if name in line]
        [count] = [int(r[5]) for r in rows if r[0] == "T1" and r[4] == "backedge"]
        assert any(r[0] == "OSR" for r in rows) == (mode == "adaptive"), rows
        assert (0 < count < trips) if mode == "adaptive" else (count == trips), rows
        print(mode, "T1 backedges", count, "ns/iteration", round(elapsed / trips, 3), flush=True)
        return elapsed / trips, owner / trips, other / trips


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path, nargs="?",
                    default=Path(__file__).resolve().parents[2] / "target/release/egcl")
args = parser.parse_args()
times = {"adaptive": [], "background": [], "t1": []}
for order in permutations(times):
    for mode in order:
        times[mode].append(trial(args.binary.resolve(), mode))
for mode, rows in times.items():
    print(mode, "median wall, main CPU, other CPU ns/iteration",
          *(round(median(column), 3) for column in zip(*rows)))
