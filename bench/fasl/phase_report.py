# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize complete randomized Babel phase measurements."""
import argparse
import csv
import random
from statistics import median


def report(path, cpu):
    overall = "process" if cpu else "wall"
    data = {}
    counts = {}
    with open(path) as stream:
        for r in csv.DictReader(stream):
            key = (r["engine"], r["mode"], int(r["sample"]))
            phases = data.setdefault(key, {})
            name = r["phase"]
            if name in phases:
                raise ValueError((key, name))
            phases[name] = int(r["ns"]) / 1e6
            counts.setdefault(key, {})[name] = int(r["calls"])
    n = len(data) // 6
    if n < 21 or len(data) != 6 * n:
        raise ValueError("Need at least 21 complete rounds")
    rng = random.Random(2026)
    gaps = {}
    for engine in ("egcl", "sbcl"):
        for mode in ("native", "light", "detail"):
            keys = [(engine, mode, i) for i in range(n)]
            rows = [data[k] for k in keys]
            if mode != "native":
                assert all(counts[k]["load"] == 51 for k in keys)
            def series(phase):
                return [r.get(phase, 0) for r in rows]
            print(engine, mode, "wall %.2f process %.2f" %
                  (median(series("wall")), median(series("process"))))
            if mode == "native":
                gaps[engine, "total"] = series(overall)
            if mode == "light":
                if engine == "egcl":
                    assert all(("inside_gc_load" if cpu else "gc_load") in r for r in rows)
                inside = [r["load"] + r.get("inside_gc_load" if cpu else "gc_load", 0) for r in rows]
                gaps[engine, "inside"] = inside
                gaps[engine, "outside"] = [r[overall] - t for r, t in zip(rows, inside)]
            for name in sorted(set().union(*rows) - {"wall", "process"},
                               key=lambda p: (-median(series(p)), p)):
                print("  %-32s %7.3f %5d" %
                      (name, median(series(name)), median(counts[k].get(name, 0) for k in keys)))
    for name in ("total", "inside", "outside"):
        a, b = gaps["egcl", name], gaps["sbcl", name]
        differences = [x-y for x, y in zip(a, b)]
        boot = sorted(median(rng.choices(differences, k=n)) for _ in range(10000))
        print("%s EGCL %.2f SBCL %.2f paired gap %.2f [%.2f, %.2f]" %
              (name, median(a), median(b), median(differences), boot[249], boot[9749]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path")
    parser.add_argument("--cpu", action="store_true")
    args = parser.parse_args()
    report(args.path, args.cpu)
