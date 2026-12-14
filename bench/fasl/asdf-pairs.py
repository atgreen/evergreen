# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare two ordinary bundled EGCL binaries on a cold and cached ASDF load."""
import argparse
import csv
from pathlib import Path
import random
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

fixture = Path(__file__).resolve().parents[2] / "tests/asdf"
forms = """(asdf:load-asd (truename "egcl-asdf-probe.asd"))
(asdf:load-system "egcl-asdf-probe")
(uiop:symbol-call :egcl-asdf-probe :answer)
"""


def child_cpu_ms():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def trial(binary):
    with tempfile.TemporaryDirectory() as home:
        work = Path(home)
        for name in ("egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"):
            shutil.copyfile(fixture / name, work / name)
        env = dict(HOME=home, PATH="/nonexistent",
                   CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)")
        times = []
        for _ in range(2):
            cpu = child_cpu_ms()
            start = time.monotonic_ns()
            p = subprocess.run([binary], input=forms, cwd=work, env=env,
                               text=True, capture_output=True, timeout=60, check=True)
            times.append((time.monotonic_ns() - start) / 1e6)
            times.append(child_cpu_ms() - cpu)
            assert not p.stderr and p.stdout.splitlines()[-1:] == ["42"], p
            assert (work / "compiled.log").read_text() == "package\nconsumer\n"
        return times


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("before", type=Path)
parser.add_argument("after", type=Path)
parser.add_argument("--pairs", type=int, default=40)
args = parser.parse_args()
if args.pairs < 2 or args.pairs % 2:
    parser.error("use a positive even number of pairs")
binaries = [args.before.resolve(), args.after.resolve()]
for path in binaries:
    trial(path)
writer = csv.writer(sys.stdout, lineterminator="\n")
fields = ("cold_wall", "cold_cpu", "warm_wall", "warm_cpu")
writer.writerow(["pair", "first", "answer"] +
                [f"{label}_{field}_ms" for label in ("before", "after") for field in fields])
rows = []
rng = random.Random(1)
order = [0, 1] * (args.pairs // 2)
rng.shuffle(order)
for i, first in enumerate(order):
    # Aggregate three independent cold/warm process pairs per build.
    block = []
    for _ in range(3):
        samples = {k: trial(binaries[k]) for k in (first, 1 - first)}
        row = samples[0] + samples[1]
        block.append(row)
        writer.writerow([i, "after" if first else "before", 42, *row])
    rows.append([statistics.mean(col) for col in zip(*block)])
    sys.stdout.flush()

median = statistics.median
for i, phase in enumerate(fields):
    before = [r[i] for r in rows]
    after = [r[i + len(fields)] for r in rows]
    ratios = [b / a for a, b in zip(before, after)]
    boots = sorted(median(rng.choices(ratios, k=len(rows))) for _ in range(10000))
    print(f"{phase} {median(before):.2f} -> {median(after):.2f} ms, paired median "
          f"{median(ratios):.3f} [{boots[250]:.3f}, {boots[9749]:.3f}]", file=sys.stderr)
