# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Factorial placement control for the general T2 named-call loop."""
import argparse
import csv
from itertools import product
import os
from pathlib import Path
import random
from statistics import median
import subprocess as sp
import tempfile

import pairs
import report

# Keep both offsets ABI-aligned. Move one entry at a time and both together.
LAYOUTS = tuple(product((0, 16), repeat=2))
POLICIES = tuple(product(("TOP", "BOTTOM"), ("T1", "T2"), (False, True)))


def label(policy, layout):
    loop, leaf, ties = policy
    return f"{loop}-{leaf}-{'ties' if ties else 'stock'}-{layout[0]}-{layout[1]}"


def prepare(root):
    jobs = {}
    objects = {}
    for policy in POLICIES:
        loop, leaf, ties = policy
        directory = root / ("ties" if ties else "stock")
        if not directory.exists():
            directory.mkdir()
            sp.run(["sbcl", "--script", "abi/generate.lisp", directory], check=True)
        tier = loop + ("-T2" if leaf == "T2" else "")
        output = sp.check_output(["sbcl", "--script", "../bench/driver.lisp",
                                  directory / "abi.lisp", str(directory) + "/",
                                  "NAMED", tier, "15" if ties else "7"],
                                 cwd="runtime", text=True)
        key, elapsed = output.split()
        assert key == "COMPILE"
        # Leaf choice must leave the caller identical. Caller policy must
        # leave both leaves and the T1 recovery target identical.
        files = {"BENCH-NAMED-" + tier: (loop, ties), "BENCH-INC-BASE": "T1",
                 "BENCH-NAMED-BASE": "base", "REPLACEMENT-BASE": "replacement"}
        if leaf == "T2":
            files["BENCH-INC-HOT"] = "T2"
        for name, identity in files.items():
            data = (directory / name).read_bytes()
            assert objects.setdefault(identity, data) == data
        jobs[policy] = directory, tier, int(elapsed)
    assert len(set(objects.values())) == len(objects)
    return jobs


def run(path):
    os.chdir(pairs.ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "thesis"], check=True)
    os.sched_setaffinity(0, [0])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp:
        jobs = prepare(Path(tmp))
        with path.open("x") as stream:
            writer = csv.writer(stream, lineterminator="\n")
            writer.writerow(pairs.COLUMNS)
            for block in range(21):
                trials = list(product(POLICIES, LAYOUTS))
                rng.shuffle(trials)
                for order, (policy, layout) in enumerate(trials):
                    directory, tier, elapsed = jobs[policy]
                    cmd = ["target/release/examples/thesis", directory, "NAMED", tier,
                           *map(str, layout)]
                    row = pairs.timed_process(directory, cmd, True, compile_ns=elapsed)
                    assert int(row[4]) == 0 and all(int(v) >= 0 for v in row[10:])
                    writer.writerow([block, order, "NAMED", label(policy, layout), *row])
                    stream.flush()
                print("verified block", block + 1, flush=True)


TIERS = {"NAMED": tuple(label(p, l) for p, l in product(POLICIES, LAYOUTS))}


def validate(data):
    groups = data["NAMED"]
    sizes = {}
    for policy, layout in product(POLICIES, LAYOUTS):
        loop, _, ties = policy
        for row in groups[label(policy, layout)]:
            if row["allocated"] != 0 or not row["cycles"] or not row["instructions"]:
                raise ValueError("Missing PMU evidence or timed allocation")
            size = row["text"], row["metadata"]
            if not all(size) or sizes.setdefault((loop, ties), size) != size:
                raise ValueError("Caller changed with leaf choice or placement")
    return groups


def ratios(groups, changes, metric):
    # Pair within each block and layout. Resample whole blocks so a
    # common frequency excursion cannot count as independent evidence.
    cells = []
    for before, after in changes:
        old, new = groups[before], groups[after]
        cells.append([(b[metric] / b["ops"]) / (a[metric] / a["ops"])
                      for a, b in zip(old, new, strict=True)])
    return report.confidence([median(block) for block in zip(*cells, strict=True)])


def comparisons(leaf):
    for ties in (False, True):
        for loop in ("TOP", "BOTTOM"):
            policy = loop, leaf, ties
            if loop == "TOP":
                yield ("rotation", "ties" if ties else "stock"), [
                    (label(policy, l), label(("BOTTOM", leaf, ties), l)) for l in LAYOUTS]
            if not ties:
                yield ("ties", loop), [
                    (label(policy, l), label((loop, leaf, True), l)) for l in LAYOUTS]
    policies = [p for p in POLICIES if p[1] == leaf]
    for i, name in enumerate(("caller", "leaf")):
        yield (name, "+16"), [
            (label(p, a), label(p, b)) for p in policies
            for a, b in product(LAYOUTS, repeat=2)
            if a[i] < b[i] and a[1-i] == b[1-i]]


def summarize(path):
    groups = validate(report.read(path, TIERS))
    for policy in POLICIES:
        cells = [groups[label(policy, layout)] for layout in LAYOUTS]
        counts = [median(r["cycles"] / r["ops"] for r in cell) for cell in cells]
        insns = median(r["instructions"] / r["ops"] for cell in cells for r in cell)
        print(label(policy, (0, 0))[:-4], cells[0][0]["text"], f"{insns:.2f} instructions",
              *(f"{c:.3f}" for c in counts))
    def compare(name, cells):
        print(name, end="")
        for metric in ("cycles", "wall_ns"):
            mid, low, high = ratios(groups, cells, metric)
            print(f"  {metric} {mid:.4f} [{low:.4f}, {high:.4f}]", end="")
        print()

    for leaf in ("T1", "T2"):
        for change, cells in comparisons(leaf):
            compare(" ".join((leaf, *change)), cells)
    compare("T1/T2 leaf", [
        (label((loop, "T2", ties), l), label((loop, "T1", ties), l))
        for loop, leaf, ties in POLICIES if leaf == "T1" for l in LAYOUTS])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("path", type=Path)
    parser.add_argument("--report", action="store_true")
    args = parser.parse_args()
    if args.report:
        summarize(args.path)
    else:
        run(args.path.resolve())
