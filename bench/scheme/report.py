#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Display every case. Compute suite ratios only from complete samples."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import random
from statistics import median, geometric_mean

from run import SPEC, ENGINES


def read(path, launch=None):
    with path.open() as src:
        info = json.loads(next(src))
        if info["suite"] != SPEC["commit"]:
            raise ValueError("different upstream benchmark revision")
        if info.get("protocol") == "script-v1":
            if launch not in ("first", "repeat"):
                raise ValueError("select --launch first or --launch repeat for script timings")
        elif launch is not None:
            raise ValueError("expected a fixed-work script run")
        groups = defaultdict(dict)
        for line in src:
            row = json.loads(line)
            key = row["case"], row["engine"]
            trial = row["trial"]
            if trial in groups[key] or key[0] not in SPEC["cases"] or key[1] not in ENGINES:
                raise ValueError(f"invalid or duplicate sample: {key}, {trial}")
            groups[key][trial] = row

    def values(case, engine):
        if engine in info.get("invalid_engines", {}):
            return []
        samples = groups[case, engine]
        if set(samples) != set(range(len(samples))) or any("error" in r for r in samples.values()):
            return []
        if launch:
            if len(samples) != info["samples"] or any(
                    phase not in row for row in samples.values() for phase in ("first", "repeat")):
                return []
            times = [r[launch]["process_ms"] for r in samples.values()]
        else:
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


def comparisons(values, cases, seed):
    for tier in ("auto", "t2"):
        for engine in ENGINES:
            if engine == tier or engine == "auto":
                continue
            pairs = [(values(c, engine), values(c, tier)) for c in cases]
            sizes = {len(xs) for pair in pairs for xs in pair}
            if len(sizes) != 1 or min(sizes) < 10:
                yield engine, tier, None
                continue
            ratios = [median(x) / median(y) for x, y in pairs]
            wins = sum(r > 1 for r in ratios)
            losses = sum(r < 1 for r in ratios)
            lo, hi = interval(pairs, seed)
            yield engine, tier, (geometric_mean(ratios), lo, hi, wins, losses)


def report(path, by_case=False, launch=None):
    info, values = read(path, launch)
    if launch:
        print(f"## {info['revision'][:12]}, {launch} script launch")
        print("Median start-to-exit ms for one input (median absolute deviation in parentheses).")
    else:
        print(f"## {info['revision'][:12]}, input multiplier {info['scale']}")
        print("Median milliseconds per input batch (median absolute deviation in parentheses).")
    engines = info.get("engines", ENGINES)
    invalid = info.get("invalid_engines", {})
    for engine, reason in invalid.items():
        print(f"\n**Invalid {engine} comparison.** {reason}")
    print()
    print("| Program |", " | ".join(engines), "|")
    print("| --- |" + " ---: |" * len(engines))
    for case in SPEC["cases"]:
        row = []
        for engine in engines:
            if engine in invalid:
                row.append("invalid")
                continue
            times = values(case, engine)
            if not times:
                row.append("missing/failed")
                continue
            mid = median(times)
            mad = median(abs(x - mid) for x in times)
            row.append(f"{mid:.5g} ({mad:.2g})")
        print("|", case, "|", " | ".join(row), "|")
    print("\nRatios above 1 favor the denominator. Wins and losses count median times.")
    print("\n| Scope | Ratio | Geometric mean | 95% bootstrap interval | Wins | Losses |")
    print("| --- | --- | ---: | ---: | ---: | ---: |")
    scopes = {"All 20": list(SPEC["cases"])}
    if by_case:
        scopes.update({case: [case] for case in SPEC["cases"]})
    for label, cases in scopes.items():
        for engine, tier, result in comparisons(values, cases, info["seed"]):
            if tier not in engines or engine not in engines:
                continue
            if result is None:
                if len(cases) > 1:
                    print(f"| {label} | {engine}/{tier} | insufficient complete samples | | | |")
                continue
            mean, lo, hi, wins, losses = result
            print(f"| {label} | {engine}/{tier} | {mean:.4g} | {lo:.4g}–{hi:.4g} | {wins} | {losses} |")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--by-case", action="store_true", help="include individual confidence intervals")
    parser.add_argument("--launch", choices=("first", "repeat"),
                        help="report fixed-work script latency instead of calibrated throughput")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    for path in args.files:
        report(path, args.by_case, args.launch)
