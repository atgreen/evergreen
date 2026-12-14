# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run alternating allocator measurements or summarize a saved set."""
import argparse
import csv
import random
import statistics
import subprocess
from pathlib import Path

FIELDS = "pair revision kernel target count cpu_ns allocated_bytes spills".split()


def measure(args):
    with args.csv.open("x", newline="") as output:
        writer = csv.writer(output, lineterminator="\n")
        writer.writerow(FIELDS)
        for pair in range(12):
            builds = [("base", args.base), ("current", args.current)]
            if pair % 2:
                builds.reverse()
            for revision, root in builds:
                command = ["sbcl", "--script", "bench/allocator/measure.lisp", args.abi, root]
                if args.chain:
                    command.append("chain")
                elif args.reuse:
                    command.append("reuse")
                lines = subprocess.check_output(command, text=True).splitlines()
                assert len(lines) == 4
                for line in lines:
                    writer.writerow([pair, revision, *line.split(",")])
                output.flush()


def summarize(path):
    groups = {}
    with path.open(newline="") as f:
        for row in csv.DictReader(f):
            key = row["kernel"], row["target"]
            pair = groups.setdefault(key, {}).setdefault(row["pair"], {})
            assert row["revision"] not in pair
            pair[row["revision"]] = int(row["cpu_ns"]) / int(row["count"])
    assert len(groups) == 4
    rng = random.Random(366)
    median = statistics.median
    for (kernel, target), pairs in groups.items():
        assert len(pairs) == 12
        base, current = zip(*[(p["base"], p["current"]) for p in pairs.values()])
        ratios = [b / a for a, b in zip(base, current)]
        dist = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(10000))
        print(f"{kernel} {target} {median(base):.0f} -> {median(current):.0f} ns "
              f"{median(ratios):.4f} [{dist[249]:.4f}, {dist[9749]:.4f}]")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--base", help="compiler tree for the previous revision")
    parser.add_argument("--current", default=".", help="candidate compiler tree")
    case = parser.add_mutually_exclusive_group()
    case.add_argument("--reuse", action="store_true", help="measure repeated single-float inputs")
    case.add_argument("--chain", action="store_true", help="measure long and short integer graphs")
    parser.add_argument("--abi", help="generated abi.lisp")
    options = parser.parse_args()
    if options.base:
        if not options.abi:
            parser.error("--base requires --abi")
        measure(options)
    summarize(options.csv)
