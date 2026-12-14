# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Summarize per-collection observations from profile.py --collections."""
from collections import defaultdict
import csv
from math import ceil
from pathlib import Path
import sys

out = csv.writer(sys.stdout, lineterminator="\n")
totals = ("major cons_bytes object_bytes roots copied promoted cards sweep_ns setup_ns "
          "roots_ns cards_ns trace_ns hash_ns finish_ns total_ns").split()
# Cleanup intervals are nested in finish_ns. Earlier captures lack them.
cleanup = "fresh_count survivor_count fresh_ns survivor_ns".split()
out.writerow(["build", "mode", "sample", "collections", *totals, "p50_ns", "p95_ns", "max_ns",
              *cleanup])
for arg in sys.argv[1:]:
    label, filename = arg.split("=", 1)
    runs = defaultdict(list)
    with Path(filename).open() as stream:
        for row in csv.DictReader(stream):
            key = row.pop("mode"), row.pop("sample")
            values = {k: int(v) for k, v in row.items()}
            if sum(values[k] for k in totals if k.endswith("_ns") and k != "total_ns") != values["total_ns"]:
                raise ValueError(row)
            if "fresh_ns" in values and values["fresh_ns"] + values["survivor_ns"] > values["finish_ns"]:
                raise ValueError(row)
            runs[key].append(values)
    if not runs:
        raise ValueError(f"No collection data in {filename}")
    for key, rows in runs.items():
        times = sorted(r["total_ns"] for r in rows)
        quantiles = [times[ceil(q * len(times)) - 1] for q in (0.50, 0.95, 1)]
        out.writerow([label, *key, len(rows), *(sum(r[k] for r in rows) for k in totals), *quantiles,
                      *(sum(r[k] for r in rows) if k in rows[0] else "" for k in cleanup)])
