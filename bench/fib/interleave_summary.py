# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize interleave.py CSV files, weighting each process equally."""
from collections import defaultdict
import csv
from itertools import product
from statistics import median
import sys


def report(path, clock):
    groups = defaultdict(lambda: defaultdict(list))
    with open(path) as stream:
        for row in csv.DictReader(stream):
            pair, count = int(row["pair"]), int(row["count"])
            assert int(row["offset"]) == [0, 16, 32, 48, 48, 32, 16, 0][pair]
            groups[row["mode"], count][pair].append(int(row[clock]) / count / 1e6)
    control = "copy" if ("copy", 64) in groups else "stack"
    expected = {(mode, n) for mode in (control, "register") for n in (1, 64)}
    if control == "stack":
        expected.update((mode, 64) for mode in ("sbcl", "fixnum", "bounded"))
    assert groups.keys() == expected
    print(path, clock, "ms per call")
    for mode, n in sorted(groups):
        samples = groups[mode, n]
        assert set(samples) == set(range(8)) and all(len(v) == 8 for v in samples.values())
        values = [median(samples[i]) for i in range(8)]
        print(f"{mode:9} {n:2} {median(values):.4f}", end="")
        if mode != "register":
            ratios = [median(groups["register", n][i]) / v for i, v in enumerate(values)]
            # Keep reverse-order runs together. Enumerate all 4^4 resamples.
            clusters = list(zip(ratios[:4], ratios[::-1][:4]))
            dist = sorted(median(x for cluster in draw for x in cluster)
                          for draw in product(clusters, repeat=4))
            print(f"   register/{mode} {median(ratios):.4f} [{dist[6]:.4f}, {dist[-7]:.4f}]", end="")
        print()


for filename in sys.argv[1:]:
    for field in ("cpu_ns", "wall_ns"):
        report(filename, field)
