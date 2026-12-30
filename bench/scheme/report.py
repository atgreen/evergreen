#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Display every case. Compute suite ratios only from complete samples."""
from collections import defaultdict
import json
import math
from pathlib import Path
import random
from statistics import median, geometric_mean
import sys

from run import SPEC, ENGINES


def read(path):
    with path.open() as src:
        info = json.loads(next(src))
        if info["suite"] != SPEC["commit"]:
            raise ValueError("different upstream benchmark revision")
        groups = defaultdict(dict)
        for line in src:
            row = json.loads(line)
            key = row["case"], row["engine"]
            trial = row["trial"]
            if trial in groups[key] or key[0] not in SPEC["cases"] or key[1] not in ENGINES:
                raise ValueError(f"invalid or duplicate sample: {key}, {trial}")
            groups[key][trial] = row

    def values(case, engine):
        samples = groups[case, engine]
        if set(samples) != set(range(len(samples))) or any("error" in r for r in samples.values()):
            return []
        times = [r["ms"] for r in samples.values()]
        if not all(math.isfinite(t) and t > 0 for t in times):
            raise ValueError("invalid time")
        return times
    return info, values


def interval(pairs, seed):
    rng = random.Random(seed)

    def resample(xs):
        return median(rng.choices(xs, k=len(xs)))

    distribution = sorted(geometric_mean(resample(x) / resample(y) for x, y in pairs)
                          for _ in range(2000))
    return distribution[49], distribution[1950]


def report(path):
    info, values = read(path)
    print(f"## {info['revision'][:12]}, input multiplier {info['scale']}")
    print("Median milliseconds per input batch (median absolute deviation in parentheses).")
    print("| Program |", " | ".join(ENGINES), "|")
    print("| --- |" + " ---: |" * len(ENGINES))
    for case in SPEC["cases"]:
        row = []
        for engine in ENGINES:
            times = values(case, engine)
            if not times:
                row.append("missing/failed")
                continue
            mid = median(times)
            mad = median(abs(x - mid) for x in times)
            row.append(f"{mid:.5g} ({mad:.2g})")
        print("|", case, "|", " | ".join(row), "|")
    for engine in ENGINES:
        if engine == "auto":
            continue
        pairs = [(values(c, engine), values(c, "auto")) for c in SPEC["cases"]]
        if min(len(xs) for pair in pairs for xs in pair) < 10:
            print(engine, "vs auto: insufficient complete samples")
            continue
        mean = geometric_mean(median(x) / median(y) for x, y in pairs)
        lo, hi = interval(pairs, info["seed"])
        print(f"{engine}/auto {mean:.3f}x (95% bootstrap interval {lo:.3f}–{hi:.3f})")


if __name__ == "__main__":
    for arg in sys.argv[1:]:
        report(Path(arg))
