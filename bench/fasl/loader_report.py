# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize paired direct loads recorded by loader_pair.py."""
import csv
from pathlib import Path
from random import Random
from statistics import median
import sys

samples = {}
with Path(sys.argv[1]).open() as stream:
    for row in csv.DictReader(stream):
        if row["phase"] == "compile":
            continue
        key = int(row["sample"]), row["build"]
        if key in samples or row["phase"] != "load":
            raise ValueError(key)
        samples[key] = float(row["load_ms"]), float(row["check_ms"])
ids = sorted({i for i, _ in samples})
if len(ids) < 21:
    raise ValueError("need 21 complete pairs")
rng = Random(2026)
for first_use in (False, True):
    def times(build):
        return [sum(samples[i, build][:2 if first_use else 1]) for i in ids]

    before, after = times("before"), times("after")
    ratios = [y / x for x, y in zip(before, after)]
    boot = sorted(median(rng.choices(ratios, k=len(ids))) for _ in range(10000))
    print("load + check" if first_use else "load")
    print(f"median ms {median(before):.3f} -> {median(after):.3f}")
    print(f"median ratio {median(ratios):.4f} [{boot[249]:.4f}, {boot[9749]:.4f}]")
