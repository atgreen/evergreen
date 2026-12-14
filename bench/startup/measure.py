# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run balanced blocks of ordinary and instrumented EGCL processes."""
import csv
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
from time import perf_counter_ns


def sample(name):
    command = [lab / name / "target/release/egcl-bootstrap", "--repl", image, lab / (name + ".core")]
    start = perf_counter_ns()
    process = subprocess.Popen(command, env={"PATH": "/nonexistent"}, stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    process.stdin.write(b"(+ 2 3)\n")
    process.stdin.close()
    output = process.stdout.readline()
    result = perf_counter_ns()
    extra = process.stdout.read()
    report = process.stderr.read().decode()
    status = process.wait()
    exit_time = perf_counter_ns()
    assert (status, output, extra) == (0, b"5\n", b""), (command, status, output, extra, report)
    row = {"result": result - start, "wall": exit_time - start, "tail": exit_time - result}
    if name.endswith("-probe"):
        for line in report.splitlines():
            phase, elapsed, count = line.split()
            assert phase not in row
            row[phase] = int(elapsed)
            if phase == "startup.verify_maps":
                assert int(count) > 0
        for stage in ("startup", "input", "shutdown"):
            row[stage] = sum(v for k, v in row.items() if k.startswith(stage + "."))
        assert row["startup.allocate_heap"] and row["startup.verify_maps"] and row["input.compile"]
        row["outside"] = row["wall"] - row["startup"] - row["input"] - row["shutdown"]
        assert row["outside"] >= 0
    else:
        assert not report, report
    return row


if "EGCL_BENCH_CPU" in os.environ:
    os.sched_setaffinity(0, {int(os.environ["EGCL_BENCH_CPU"])})
lab, image = map(Path, sys.argv[1:3])
n = int(sys.argv[3])
assert n >= 4 and n % 4 == 0
variants = ["before", "after", "before-probe", "after-probe"]
samples = {v: [] for v in variants}
for variant in variants:
    sample(variant)
for index in range(n):
    for delta in range(4):
        variant = variants[(index + delta) % 4]
        samples[variant].append(sample(variant))
columns = list(samples["before-probe"][0])
writer = csv.DictWriter(sys.stdout, ["block", "variant", *columns], lineterminator="\n")
writer.writeheader()
for variant, rows in samples.items():
    for block, row in enumerate(rows):
        writer.writerow(dict(block=block, variant=variant, **row))
print("CPU affinity", sorted(os.sched_getaffinity(0)), file=sys.stderr)
print("Median ms", *variants, file=sys.stderr)
for col in columns:
    print(col, *(f"{median(r[col] for r in rows)/1e6:.3f}" if col in rows[0] else "-"
                 for rows in samples.values()), file=sys.stderr)
