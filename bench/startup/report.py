# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize the exclusive startup counters emitted by measure.py."""
import csv
from math import ceil
from statistics import median
import sys

groups = {
    "Read and decode": "read decode",
    "Executable fingerprint": "fingerprint",
    "Stack-map verification": "verify_maps",
    "Other verification": "verify verify_checkpoints",
    "Allocation": "allocate_window allocate_user allocate_helpers allocate_heap",
    "Link and install": "link install literal_graph",
    "Publish native code": "publish",
    "Map and check core": "map_check",
    "Relocate and index": "relocate",
    "Other startup": "restore other",
}

samples = {v: {} for v in ("before", "after", "before-probe", "after-probe")}
for row in csv.DictReader(sys.stdin):
    variant = row.pop("variant")
    block = int(row.pop("block"))
    assert block not in samples[variant]
    data = {k: int(v) for k, v in row.items() if v}
    assert data["result"] + data["tail"] == data["wall"]
    if variant.endswith("-probe"):
        for group, keys in groups.items():
            data[group] = sum(data["startup." + k] for k in keys.split())
        assert sum(data[k] for k in groups) == data["startup"]
        assert sum(data[k] for k in ("startup", "input", "shutdown", "outside")) == data["wall"]
    samples[variant][block] = data

blocks = samples["before"].keys()
assert blocks and all(rows.keys() == blocks for rows in samples.values())
print("| Time in ms | Before | After |")
print("|---|---:|---:|")
for suffix, metrics in [("", ["result", "tail", "wall", "p95 wall"]),
                        ("-probe", [*groups, "startup", "input", "shutdown", "outside", "wall"])]:
    for metric in metrics:
        values = []
        for name in ("before", "after"):
            rows = samples[name + suffix].values()
            if metric == "p95 wall":
                ns = sorted(r["wall"] for r in rows)[ceil(0.95 * len(rows)) - 1]
            else:
                ns = median(r[metric] for r in rows)
            values.append(f"{ns / 1e6:.2f}")
        print(f"| {metric}{' (probe)' if suffix else ''} | {' | '.join(values)} |")
