# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Report within-round ratios on the three prebuilt image policies."""
import csv
import random
from statistics import median
import sys

rng = random.Random(2026)
rows = {}
with open(sys.argv[1]) as stream:
    for r in csv.DictReader(stream):
        key = (r["phase"], int(r["sample"]), r["mode"])
        if key in rows:
            raise ValueError(key)
        rows[key] = r
modes = ("t1", "all", "hot")
assert len(rows) == 24 * len(modes)
for phase, n in (("clean", 3), ("cached", 21)):
    for metric in ("ready_ms", "asdf_ms", "asdf_cpu_ms", "check_ms", "load_check", "total"):
        def value(r):
            keys = {"load_check": ("asdf_ms", "check_ms"),
                    "total": ("ready_ms", "asdf_ms", "check_ms")}.get(metric, (metric,))
            return sum(float(r[k]) for k in keys)

        groups = [[value(rows[phase, i, mode]) for i in range(n)] for mode in modes]
        print(phase, metric, *(round(median(g), 3) for g in groups))
        if phase == "cached":
            for mode, group in zip(modes[1:], groups[1:]):
                ratios = [x / y for x, y in zip(group, groups[0])]
                boot = sorted(median(rng.choices(ratios, k=n)) for _ in range(10000))
                print(f"  {mode} {median(ratios):.4f} [{boot[249]:.4f}, {boot[9749]:.4f}]")
