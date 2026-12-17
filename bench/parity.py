# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Evaluate the placement-specific preview retirement criteria in docs/validation.md."""
import argparse
import csv
from hashlib import sha256
from pathlib import Path
from statistics import median
import sys

from adaptive import CONTROLS, INLINE_CONTROLS, KERNELS, OFFSETS, disassemble, loop_pc
from pairs import EVENTS
from report import BATCH, confidence, read_rows

NATIVE = ("SPEC", "AUTO")
PLACEMENTS = tuple((t, off) for t in NATIVE for off in OFFSETS)
TIERS = {k: CONTROLS + PLACEMENTS for k in KERNELS}
INLINE_TIERS = {"NAMED": INLINE_CONTROLS + tuple(("AUTO", off) for off in OFFSETS)}
SBCL_TIERS = set(CONTROLS + INLINE_CONTROLS)
PROMOTION = ("site", "heat", "t1_calls", "warm_ns", "publication_ns", "t2_compile_ns")
EXECUTION = ("entry_pc", "loop_pc", "timed_calls", "steady_exits", "recovery_exits")


def normalize(row):
    if None in row or None in row.values():
        raise ValueError("Malformed sample")
    tier = row["tier"]
    decision = row.pop("decision")
    if tier != "AUTO" and (decision or any(row[k] for k in PROMOTION)):
        raise ValueError("Unexpected promotion")
    if tier in SBCL_TIERS:
        if row["offset"] or any(row[k] for k in EXECUTION):
            raise ValueError("Unexpected native placement")
    elif tier in NATIVE:
        row["tier"] = (tier, int(row["offset"]))
        if tier == "AUTO" and decision not in ("GROUPED", "ASSIGNED", "INLINE"):
            raise ValueError("Missing successful promotion")
    else:
        raise ValueError("Unexpected tier")
    return {k: v if v != "" else "NA" for k, v in row.items()}


def validate(kernel, tier, r):
    if any(r[e] is None or r[e] < 0 for e in EVENTS) or not r["cycles"] or not r["instructions"]:
        raise ValueError("Incomplete PMU sample")
    if tier in SBCL_TIERS:
        return
    name, offset = tier
    auto = name == "AUTO"
    if any(r[k] is None for k in (*EXECUTION, "text", "metadata")):
        raise ValueError("Missing execution evidence")
    entry = r["entry_pc"]
    if entry <= 0 or entry % 4096 != offset or not entry < r["loop_pc"] < entry + r["text"]:
        raise ValueError("Incorrect entry or loop placement")
    if r["timed_calls"] * BATCH != r["ops"] or r["steady_exits"] != 0:
        raise ValueError("Incomplete T2 execution")
    expected = 1 if kernel == "ARITHMETIC" else (3 if auto else 2)
    if r["recovery_exits"] != expected:
        raise ValueError("Missing recovery probe")
    if auto:
        if (any(not r[k] or r[k] < 0 for k in PROMOTION) or
                (r["heat"], r["t1_calls"]) != (16384, 2) or
                r["publication_ns"] < r["t2_compile_ns"]):
            raise ValueError("Invalid training or publication")
        # Publication includes the compiler round trip. Charge it only once.
        r["compile"] += r["warm_ns"] + r["publication_ns"]
        r["first"] = r["compile"] + r["first_ns"]


def read(path, inline_study=False):
    def sample(row):
        if inline_study and row["tier"] == "AUTO" and row["decision"] != "INLINE":
            raise ValueError("Expected guarded inlining")
        return normalize(row)

    with path.open() as file:
        data = read_rows(map(sample, csv.DictReader(file)), INLINE_TIERS if inline_study else TIERS)
    for kernel, groups in data.items():
        for tier, rows in groups.items():
            for r in rows:
                validate(kernel, tier, r)
    return data


def crossover(a, b):
    """Additional elements after the first batch to recover startup cost."""
    saving = b["wall"] - a["wall"]
    if saving == 0 and a["first"] <= b["first"]:
        return 0
    if saving <= 0:
        return float("inf")
    return max(0, a["first"] - b["first"]) / saving


def interval(rows, other, field):
    return confidence([(a[field] / a["ops"]) / (b[field] / b["ops"])
                       for a, b in zip(rows, other, strict=True)])


def summarize_inline(groups):
    print("NAMED", len(groups["INLINE"]), "blocks, typed SBCL controls")
    for tier, rows in groups.items():
        insns = median(r["instructions"] / r["ops"] for r in rows)
        print(f"  {tier} {insns:.3f} instructions/element")
    for off in OFFSETS:
        print(f"  entry +{off}")
        for name in INLINE_CONTROLS:
            for field in ("wall_ns", "cpu_ns", "cycles"):
                mid, lo, hi = interval(groups["AUTO", off], groups[name], field)
                print(f"    AUTO/{name} {field} {mid:.5f} [{lo:.5f}, {hi:.5f}]")


def summarize(data):
    passed = True
    for kernel, groups in data.items():
        print(kernel, len(groups["SBCL"]), "blocks")
        for off in OFFSETS:
            auto = groups["AUTO", off]
            spec = groups["SPEC", off]
            print(f"  entry +{off}")
            for name, rows in (("AUTO", auto), ("SPEC", spec)):
                pcs = sorted({r["loop_pc"] % 64 for r in rows})
                insns = median(r["instructions"] / r["ops"] for r in rows)
                print(f"    {name} loop mod 64 {pcs}  {insns:.3f} instructions/element"
                      f"  {sum(r['timed_calls'] for r in rows)} timed T2 calls")
            print(f"    {sum(r['t1_calls'] for r in auto)} training calls, 0 declines")
            for field in ("warm_ns", "t2_compile_ns", "publication_ns", "first"):
                print(f"    AUTO {field} median {median(r[field] for r in auto)/1000:.1f} us")
            for name in ("SPEC", *CONTROLS):
                other = spec if name == "SPEC" else groups[name]
                for field in ("wall_ns", "cpu_ns") if name == "SPEC" else ("wall_ns",):
                    mid, lo, hi = interval(auto, other, field)
                    print(f"    AUTO/{name} {field} {mid:.5f} [{lo:.5f}, {hi:.5f}]")
                    if name == "SPEC":
                        passed &= hi <= 1
                    elif name == "SBCL":
                        passed &= hi < 1
                cost = median(crossover(a, b) for a, b in zip(auto, other, strict=True))
                print(f"    median additional elements to break even against {name} {cost:.0f}")
    print("Timing criteria met" if passed else "Timing criteria unmet")
    return passed


def archive(path, data, output):
    """Reduce repeated native artifacts only after checking every process."""
    artifacts = path.with_suffix(".evidence")
    code, profiles, listings = {}, {}, {}
    for kernel, groups in data.items():
        for tier, rows in groups.items():
            if tier in SBCL_TIERS:
                continue
            name, offset = tier
            for r in rows:
                source = artifacts / f"{r['block']}-{r['order']}"
                path_to_body = source / f"BENCH-{kernel}-{name}.bin"
                binary = path_to_body.read_bytes()
                listing = (source / "disassembly").read_text()
                if (len(binary) != r["text"] or
                        listing != disassemble(path_to_body, r["entry_pc"]) or
                        loop_pc(listing, r["entry_pc"]) != r["loop_pc"]):
                    raise ValueError(f"Mismatched installed body at {source}")
                key = kernel, name, offset
                digest = sha256(binary).hexdigest()
                if code.setdefault(key, digest) != digest:
                    raise ValueError(f"Different bodies at {key}, preserve individual evidence")
                if r["block"] == 0:
                    listings[key] = listing.strip()
                if name == "AUTO":
                    batch = (source / "profile.batch").read_text().strip()
                    if (not batch.startswith("(:egcl-profile 1 ") or
                            profiles.setdefault(kernel, batch) != batch):
                        raise ValueError(f"Missing or varying profiles for {kernel}")
    with output.open("x") as out:
        print("Installed text SHA-256 by kernel, tier and entry offset", file=out)
        for key, digest in sorted(code.items()):
            print(*key, digest, file=out)
        print("\nT1 batches shared by all AUTO placements and blocks", file=out)
        for kernel, batch in profiles.items():
            print(f"({kernel} {batch})", file=out)
        for (kernel, name, offset), listing in sorted(listings.items()):
            print(f"\nBlock 0 {kernel} {name} at entry offset {offset}", file=out)
            print(listing, file=out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--inline-study", action="store_true",
                        help="report typed SBCL controls separately from the retirement gate")
    args = parser.parse_args()
    samples = read(args.samples, args.inline_study)
    if args.archive:
        archive(args.samples, samples, args.archive)
    if args.inline_study:
        summarize_inline(samples["NAMED"])
    else:
        sys.exit(0 if summarize(samples) else 1)
