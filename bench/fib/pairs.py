"""Summarize auto.py --pairs CSV. One process contributes one median."""
from collections import defaultdict
import csv
import itertools
import math
import statistics
import sys


def summarize(rows, metric):
    runs = defaultdict(lambda: defaultdict(dict))
    for row in rows:
        key = int(row["pair"]), int(row["offset"])
        samples = runs[key][row["mode"]]
        index = int(row["sample"])
        assert index not in samples
        samples[index] = int(row[metric])
    assert sorted(runs) == list(enumerate([0, 16, 32, 48, 48, 32, 16, 0]))
    by_offset = defaultdict(list)
    times = defaultdict(list)
    for (pair, offset), modes in sorted(runs.items()):
        expected = ["direct", "indirect"] if pair % 2 else ["indirect", "direct"]
        assert list(modes) == expected + ["sbcl"]
        assert all(set(v) == set(range(9)) for v in modes.values())
        med = {k: statistics.median(v.values()) for k, v in modes.items()}
        for mode, value in med.items():
            times[mode].append(value)
        by_offset[offset].append(med["direct"] / med["indirect"])

    print(metric, "median of process medians (ms)")
    for mode, values in times.items():
        print(mode, round(statistics.median(values) / 1e6, 4))
    # Resample placements as units, keeping both run orders together.
    # With four placements the full bootstrap distribution is tiny.
    ratios = [statistics.geometric_mean(pair) for pair in by_offset.values()]
    print("direct / indirect at offsets 0,16,32,48", [round(r, 4) for r in ratios])
    individual = list(itertools.chain.from_iterable(by_offset.values()))
    print("median paired ratio", round(statistics.median(individual), 4),
          "direct faster in", sum(r < 1 for r in individual), "of", len(individual))
    boot = sorted(statistics.geometric_mean(group)
                  for group in itertools.product(ratios, repeat=len(ratios)))
    print("geometric mean and descriptive 95% bootstrap interval",
          *(round(x, 4) for x in (statistics.geometric_mean(ratios),
                                  boot[math.floor(.025 * len(boot))],
                                  boot[math.ceil(.975 * len(boot)) - 1])))
    print("direct / SBCL", round(statistics.geometric_mean(
        a / b for a, b in zip(times["direct"], times["sbcl"])), 4))


with open(sys.argv[1], newline="") as stream:
    data = list(csv.DictReader(stream))
assert len({row["cpu"] for row in data}) == 1
for field in ["fib27_cpu_ns", "fib27_wall_ns"]:
    summarize(data, field)
