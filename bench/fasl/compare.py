# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check paired FASL latency. Exit 1 for regression, 2 for incomplete evidence."""
import csv
import random
from statistics import median
import sys

def evaluate(rows):
    samples = {}
    workloads = {"tiny": 7, "medium": 134, "large": 4102, "cl-ppcre": 3}
    cache = None
    for row in rows:
        mode = row.get("cache", "warm")
        if None in row or mode not in ("warm", "cold") or (cache and cache != mode):
            raise ValueError("inconsistent FASL cache conditions")
        if mode == "cold" and row.get("resident_pages") != "0":
            raise ValueError("unverified cold FASL pages")
        cache = mode
        name, engine = row["workload"], row["engine"]
        if name not in workloads or engine not in ("eg2", "sbcl"):
            raise ValueError("unknown workload or engine")
        key = name, int(row["sample"]), engine
        load, first, total = (int(row[k]) for k in ("load_ns", "first_ns", "total_ns"))
        if key in samples or load <= 0 or first < 0 or total != load + first:
            raise ValueError(f"duplicate or invalid timing {key}")
        if int(row["result"]) != workloads[name]:
            raise ValueError(f"incorrect result {key}")
        samples[key] = load, total

    rng = random.Random(2026)
    outcomes = []
    for name in workloads:
        ids = sorted({i for work, i, _ in samples if work == name})
        if len(ids) < 21 or any((name, i, e) not in samples for i in ids for e in ("sbcl", "eg2")):
            raise ValueError(f"{name} needs at least 21 complete pairs")
        for field, label in enumerate(("load", "total")):
            ratios = [samples[name, i, "eg2"][field] / samples[name, i, "sbcl"][field]
                      for i in ids]
            boot = sorted(median(rng.choices(ratios, k=len(ids))) for _ in range(10000))
            low, high = boot[249], boot[9749]
            verdict = "pass" if high <= 1 else "regression" if low > 1 else "inconclusive"
            outcomes.append(verdict)
            print(f"{name} {label}: {median(ratios):.4f} [{low:.4f}, {high:.4f}] {verdict}")
    return 1 if "regression" in outcomes else 2 if "inconclusive" in outcomes else 0

if __name__ == "__main__":
    try:
        with open(sys.argv[1], newline="") as data:
            sys.exit(evaluate(csv.DictReader(data)))
    except (IndexError, KeyError, ValueError, OSError) as error:
        print(f"Invalid sample set: {error}", file=sys.stderr)
        sys.exit(2)
