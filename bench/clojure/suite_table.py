# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Reproduce the independent Clojure comparison from a paired suite run."""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path
import re

BASELINE = Path(__file__).with_name("results") / "b2078a285-suite.tsv"
TIERS = ("auto", "t1", "t2")
STATES = {"pass", "fail", "error", "skip", "count mismatch", "timeout", "fallback"}


def generate(source, destination):
    with BASELINE.open() as stream:
        header, *baseline = csv.reader(stream, delimiter="\t")
    with source.open() as stream:
        meta = json.loads(next(stream))
        rows = [json.loads(line) for line in stream]
    if (meta.get("suite") != "190712e94e1b5c8d26dc11229817a0e759b97831"
            or meta.get("reference") != "1.12.5" or not meta.get("cljn")
            or not re.fullmatch("[0-9a-f]{64}", meta.get("egclj", ""))):
        raise ValueError("Expected the pinned suite, JVM 1.12.5 and both native hosts")
    if len(rows) != 369 or len(baseline) != 369:
        raise ValueError("Expected all 369 test namespaces")
    groups = Counter()
    totals = {host: Counter() for host in (*TIERS, "cljn")}
    assertions = Counter()
    table = []
    for old, row in zip(baseline, rows, strict=True):
        ns = row["namespace"]
        if old[:3] != [ns, *map(str, row["reference"])]:
            raise ValueError(f"Reference drift or reordered result at {ns}")
        statuses = [row[host]["status"] for host in totals]
        if set(statuses) - STATES:
            raise ValueError(f"Unknown status at {ns}")
        for host, status in zip(totals, statuses, strict=True):
            totals[host][status] += 1
            if status == "pass":
                assertions[host] += row["reference"][1]
        evergreen = all(s == "pass" for s in statuses[:-1])
        cljn = statuses[-1] == "pass"
        groups[evergreen, cljn] += 1
        table.append([*old[:3], *statuses])
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open("w", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(header)
        writer.writerows(table)
    print(meta)
    for host, counts in totals.items():
        print(host, dict(counts), "assertions in passing namespaces", assertions[host])
    print("both", groups[True, True], "Evergreen only", groups[True, False],
          "ClojureNative only", groups[False, True], "neither", groups[False, False])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="JSONL from clojure-suite.py --all --cljn")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    generate(args.source, args.out)
