# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Validate paired measurements and apply the predeclared two-kernel gate."""
import csv
from pathlib import Path
import random
from statistics import median
import sys

BATCH = 8_388_608
TIERS = {"NAMED": ("SBCL", "BASE", "SSA", "REG", "SPEC"),
         "ARITHMETIC": ("SBCL", "BASE", "SSA", "SPEC")}


def checksum():
    total, seed = 0, 42
    for _ in range(8192):
        seed = (1664525 * seed + 1013904223) & 0xffffffff
        total += seed >> 24
    return total * (BATCH // 8192)


def read(path, tiers=TIERS):
    with path.open() as f:
        return read_rows(csv.DictReader(f), tiers)


def read_rows(rows, tiers):
    expected = checksum()
    samples = {}
    positions = set()
    for row in rows:
        kernel, tier = row.pop("kernel"), row.pop("tier")
        if kernel not in tiers or tier not in tiers[kernel]:
            raise ValueError("Unexpected cohort")
        r = {k: int(v) if v != "NA" else None for k, v in row.items()}
        key = kernel, tier, r["block"]
        position = r["block"], r["order"]
        if key in samples or position in positions:
            raise ValueError("Duplicate sample")
        runs, rest = divmod(r["ops"], BATCH)
        if runs < 1 or rest or runs * expected != r["sum"]:
            raise ValueError(f"Bad checksum or batch size at {key}")
        if r["wall_ns"] < 200_000_000 or r["cpu_ns"] <= 0:
            raise ValueError(f"Invalid timing at {key}")
        if r["first_ns"] <= 0 or r["compile_ns"] <= 0 or r["install_ns"] < 0:
            raise ValueError(f"Missing compile or first invocation at {key}")
        r["wall"] = r["wall_ns"] / r["ops"]
        r["compile"] = r["compile_ns"] + r["install_ns"]
        r["first"] = r["first_ns"] + r["compile"]
        samples[key] = r
        positions.add(position)
    blocks = len({i for i, _ in positions})
    width = sum(map(len, tiers.values()))
    if blocks < 21 or positions != {(i, j) for i in range(blocks) for j in range(width)}:
        raise ValueError("Need at least 21 complete blocks")
    return {k: {t: [samples[k, t, i] for i in range(blocks)] for t in tiers[k]} for k in tiers}


def confidence(values):
    rng = random.Random(771)
    medians = sorted(median(rng.choices(values, k=len(values))) for _ in range(10000))
    return median(values), medians[249], medians[9749]


def summarize(data):
    print("Restricted kernels only. BASE and SBCL are not comparable for full Lisp semantics "
          "(numeric overflow, array layouts, conditions). Only SPEC controls this experiment.")
    passed = True
    for kernel, groups in data.items():
        print(kernel)
        for tier, rows in groups.items():
            ratio, low, high = confidence([r["wall"]/s["wall"] for r, s in zip(rows, groups["SBCL"])])
            if tier == "SPEC":
                passed &= high < 1.0
            per = lambda k: median(r[k] / r["ops"] for r in rows) if all(
                r[k] is not None for r in rows) else float("nan")
            comparison = ("not comparable to SBCL" if tier == "BASE" else
                          f"{ratio:.4f} [{low:.4f}, {high:.4f}]")
            print(f'{tier:5} {per("wall_ns"):.4f} ns/op  {comparison}'
                  f'  {per("cycles"):.3f} cycles  {per("instructions"):.2f} insn'
                  f'  {median(r["compile"] for r in rows)/1000:.1f} us compile+install'
                  f'  {median(r["first"] for r in rows)/1e6:.3f} ms through first batch')
        for reference in ("BASE", "SBCL", "REG"):
            if reference not in groups:
                continue
            pairs = list(zip(groups["SPEC"], groups[reference]))
            ratios = confidence([s["wall"]/r["wall"] for s, r in pairs])
            # Include negative or zero savings as infinite payback.
            payback = median(max(0, s["compile"] - r["compile"])/(r["wall"]-s["wall"])
                             if r["wall"] > s["wall"] else float("inf") for s, r in pairs)
            print(f'SPEC/{reference} {ratios[0]:.4f} [{ratios[1]:.4f}, {ratios[2]:.4f}]'
                  f' median estimated break-even {payback:.0f} elements')
    return passed


def policies(data, candidate="SPEC", reference=None):
    for kernel, groups in data.items():
        print(kernel)
        for name, rows in groups.items():
            elapsed = median(r["wall"] for r in rows)
            a, b = (name, reference) if reference else (candidate, name)
            if reference == "TOP" and name.endswith("-T2"):
                b = "TOP-T2"
            if reference == "PGO" and "ENTRY4" in groups and name.endswith("4"):
                b = "PGO4"
            ratio, lo, hi = confidence([s["wall"]/r["wall"] for s, r in zip(groups[a], groups[b])])
            counters = []
            for key in ("instructions", "branches", "cycles", "branch-misses"):
                if all(r[key] is not None for r in rows):
                    per = median(r[key] / r["ops"] for r in rows)
                    counters.append(f"{per:.4g} {key}/op")
            print(f"{name:11} {elapsed:.4f} ns/op  {a}/{b} {ratio:.4f} [{lo:.4f}, {hi:.4f}]",
                  *counters)
        if "PHI4" in groups or "BOUNDS4" in groups:
            latest = next(t for t in ("MATCH4", "TIES4", "BOUNDS4", "PHI4") if t in groups)
            old, new = groups[reference], groups[latest]
            ratio, lo, hi = confidence([p["compile"]/r["compile"] for p, r in zip(new, old)])
            before, after = (median(row["compile"] for row in rows)/1000 for rows in (old, new))
            print(f"Compile + install  {before:.1f} to {after:.1f} us  "
                  f"ratio {ratio:.4f} [{lo:.4f}, {hi:.4f}]")
            for control in (reference, "SPEED", "TYPED"):
                if control not in groups:
                    continue
                baseline = groups[control]
                if control != reference:
                    ratio, lo, hi = confidence([p["wall"]/t["wall"] for p, t in zip(new, baseline)])
                    print(f"SBCL control  {latest}/{control} {ratio:.4f} [{lo:.4f}, {hi:.4f}]")
                if all(r["cycles"] for r in new + baseline):
                    ratio, lo, hi = confidence([(p["cycles"]/p["ops"])/(t["cycles"]/t["ops"])
                                                for p, t in zip(new, baseline)])
                    print(f"Cycles per element  {latest}/{control} {ratio:.4f} [{lo:.4f}, {hi:.4f}]")
        if "POLL4" in groups and "TEST4" in groups:
            ratio, lo, hi = confidence([p["wall"]/t["wall"]
                                        for p, t in zip(groups["POLL4"], groups["TEST4"])])
            print(f"Conditional saves  POLL4/TEST4 {ratio:.4f} [{lo:.4f}, {hi:.4f}]")


if __name__ == "__main__":
    if sys.argv[1].startswith("--"):
        from pairs import STUDIES
        study = sys.argv[1][2:]
        references = {"matched": "BOUNDS4", "ties": "BOUNDS4", "bounds": "PHI4", "phis": "RANGE4", "ranges": "POLL4", "polls": "DIRECT4", "direct": "ENTRY4", "entry": "PGO", "moves": "HOMES", "trained": "PGO", "grouping": "TOP", "rotation": "TOP", "loops": "ORIGINAL", "alignments": "ALIGN1", "unroll": "SBCL3", "groups": "SBCL3"}
        policies(read(Path(sys.argv[2]), STUDIES[study]),
                 "EGCL" if study == "declared" else "SPEC", references.get(study))
    elif not summarize(read(Path(sys.argv[1]))):
        sys.exit("The early performance gate did not pass")
