"""Check the full matrix before computing paired CPU-time intervals."""
import csv
from pathlib import Path
from statistics import median
import sys

from run import CHAINS
from report import confidence

BATCH = 1 << 22


def read(path):
    positions = set()
    data = {(k, t): {} for k, tiers in CHAINS.items() for t in tiers}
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
    passed = True
    for (kind, tier), rows in data.items():
        def per(field):
            if any(r[field] is None for r in rows.values()):
                return float("nan")
            return median(r[field]/r["ops"] for r in rows.values())
        print(f"{kind:8} {tier:4} {per('cpu_ns'):.4f} CPU ns  {per('instructions'):.1f} insn", end="")
        if tier != "SBCL" and len(set(tier)) == 2:
            homogeneous = tier[0]*len(tier)
            mid, low, high = ratio(rows, data[kind, homogeneous])
            print(f"  / {homogeneous} {mid:.4f} [{low:.4f}, {high:.4f}]", end="")
            passed &= high <= 1.05
        print()
    print("TT / SBCL", ratio(data["one", "TT"], data["one", "SBCL"]))
    return passed


if __name__ == "__main__":
    sys.exit(0 if summarize(read(Path(sys.argv[1]))) else 1)
