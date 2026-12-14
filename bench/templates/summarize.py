# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize per-block template timings using the paired study protocol."""
import csv
from pathlib import Path
from statistics import median
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from report import confidence


def read(path):
    samples = {"old": {}, "direct": {}}
    digests = {}
    cpus = set()
    with path.open() as src:
        for row in csv.DictReader(src):
            policy = row.pop("policy")
            digest = row.pop("sha256")
            if digests.setdefault(policy, digest) != digest:
                raise ValueError("Emitter changed during study")
            r = {k: int(v) for k, v in row.items()}
            cpus.add(r["cpu"])
            block = r["block"]
            if block in samples[policy] or r["runs"] < 1 or r["wall_ns"] < 200_000_000:
                raise ValueError("Duplicate or short sample")
            if r["checksum"] != 1350205000 or min(r["cpu_ns"], r["allocated"], r["text"],
                                                  r["metadata"], r["rss_kib"]) <= 0:
                raise ValueError("Bad sample")
            for phase in ("emit", "verify", "install", "first"):
                a, b, c = [r[f"{phase}_p{i}_ns"] for i in (50, 95, 99)]
                if not 0 < a <= b <= c:
                    raise ValueError("Invalid percentiles")
            samples[policy][block] = r
    old, direct = samples.values()
    if len(cpus) != 1 or len(old) < 21 or set(old) != set(range(len(old))) or old.keys() != direct.keys():
        raise ValueError("Need 21 or more complete pairs on one CPU")
    for i, r in old.items():
        if {r["order"], direct[i]["order"]} != {0, 1} or any(
                r[k] != direct[i][k] for k in ("text", "metadata")):
            raise ValueError("Mismatched pair")
    return samples


def summarize(samples):
    for policy, data in samples.items():
        rows = data.values()
        print(policy, "ops/s", round(median(320000*r["runs"]*1e9/r["wall_ns"] for r in rows)))
        print("allocated/op", median(r["allocated"]/r["runs"]/320000 for r in rows),
              "RSS KiB", median(r["rss_kib"] for r in rows))
        for phase in ("emit", "verify", "install", "first"):
            print(phase, *(median(r[f"{phase}_p{i}_ns"] for r in rows) for i in (50, 95, 99)))
    old, direct = samples.values()
    for field in ("wall_ns", "cpu_ns"):
        print(field, confidence([r[field]*old[i]["runs"]/(old[i][field]*r["runs"])
                                 for i, r in direct.items()]))


if __name__ == "__main__":
    summarize(read(Path(sys.argv[1])))
