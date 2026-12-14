# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the full matrix before computing paired CPU-time intervals."""
import argparse
import csv
from pathlib import Path
from statistics import median
import sys

from run import CHAINS, REGISTER_CHAINS, PROFILE_CHAINS
from report import confidence

BATCH = 1 << 22


def read(path, matrix=CHAINS):
    positions = set()
    data = {(k, t): {} for k, tiers in matrix.items() for t in tiers}
    with path.open() as f:
        for row in csv.DictReader(f):
            key = row.pop("kernel"), row.pop("tier")
            r = {k: int(v) if v != "NA" else None for k, v in row.items()}
            i = r["block"]
            pos = i, r["order"]
            if key not in data or pos in positions or i in data[key]:
                raise ValueError("Unknown or duplicate sample")
            runs, rest = divmod(r["ops"], BATCH)
            if runs < 1 or rest or r["sum"] != runs*(BATCH+17):
                raise ValueError("Wrong count or checksum")
            if r["wall_ns"] < 200_000_000 or r["cpu_ns"] <= 0 or r["first_ns"] <= 0:
                raise ValueError("Invalid timing")
            if key[1] != "SBCL" and (r["allocated"] != 0 or
                    min(r["text"], r["metadata"], r["install_ns"]) <= 0):
                raise ValueError("Unexpected allocation or missing installation")
            data[key][i] = r
            positions.add(pos)
    blocks = len({i for i, _ in positions})
    if blocks < 21 or positions != {(i, j) for i in range(blocks) for j in range(len(data))}:
        raise ValueError("Need 21 or more complete blocks")
    return data


def ratio(rows, ref):
    return confidence([(r["cpu_ns"]*ref[i]["ops"])/(r["ops"]*ref[i]["cpu_ns"])
                       for i, r in rows.items()])


def summarize(data):
    registers = ("one", "OO") in data
    def label(tier):
        if not registers or tier == "SBCL":
            return tier
        return "/".join({"T": "T1", "O": "T2", "B": "old T2"}[t] for t in tier)

    passed = True
    for (kind, tier), rows in data.items():
        def per(field):
            if any(r[field] is None for r in rows.values()):
                return float("nan")
            return median(r[field]/r["ops"] for r in rows.values())
        print(f"{kind:8} {label(tier):20} {per('cpu_ns'):.4f} CPU ns  {per('instructions'):.1f} insn", end="")
        if tier != "SBCL" and len(set(tier)) == 2:
            homogeneous = tier[0]*len(tier)
            mid, low, high = ratio(rows, data[kind, homogeneous])
            print(f"  / {label(homogeneous)} {mid:.4f} [{low:.4f}, {high:.4f}]", end="")
            # The 1.05 budget applies only to byte-identical probe bodies.
            if not registers:
                passed &= high <= 1.05
        print()
    print("T1/T1 vs SBCL", ratio(data["one", "TT"], data["one", "SBCL"]))
    if registers:
        for kind in REGISTER_CHAINS:
            count = 3 if kind == "forward" else 2
            print(kind, "T2 vs old T2", ratio(data[kind, "O"*count], data[kind, "B"*count]))
        print("T2/T2 vs SBCL", ratio(data["one", "OO"], data["one", "SBCL"]))
    return passed


def summarize_profiles(data):
    reference = data["one", "TT"]
    for label in ("TT", "WW", "SS"):
        rows = data["one", label]
        def per(key):
            return median(r[key] / r["ops"] for r in rows.values())
        cycles = confidence([(r["cycles"] * reference[i]["ops"]) /
                             (reference[i]["cycles"] * r["ops"]) for i, r in rows.items()])
        print(label, f"{per('cycles'):.3f} cycles  {per('instructions'):.2f} insn",
              "ratio %.4f [%.4f, %.4f]" % cycles, "CPU ratio %.4f [%.4f, %.4f]" % ratio(rows, reference))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("path", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--registers", action="store_true")
    mode.add_argument("--profiles", action="store_true")
    args = parser.parse_args()
    if args.profiles:
        summarize_profiles(read(args.path, PROFILE_CHAINS))
        sys.exit(0)
    data = read(args.path, REGISTER_CHAINS if args.registers else CHAINS)
    sys.exit(0 if summarize(data) else 1)
