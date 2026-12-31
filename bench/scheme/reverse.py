# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Interleave list traversal probes from two builds of egscm."""
import argparse
import json
import random
import re
import statistics
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("before", type=Path)
parser.add_argument("after", type=Path)
parser.add_argument("--probe", choices=("pairs", "helpers"), default="pairs")
parser.add_argument("--out", required=True, type=Path)
args = parser.parse_args()
rng = random.Random(714)
times = {}
with args.out.open("x") as out:
    for trial in range(10):
        pairs = [(binary, tier) for binary in (args.before, args.after)
                 for tier in ("t1", "t2", "auto")]
        rng.shuffle(pairs)
        for binary, tier in pairs:
            p = subprocess.run([binary, "--tier", tier, f"bench/scheme/{args.probe}.scm"],
                               input="100000\n", capture_output=True, text=True,
                               timeout=30, check=True)
            assert not p.stderr, p
            if args.probe == "pairs":
                first, result, last = p.stdout.splitlines()
                expected = 100000
            else:
                first = last = None
                result, = p.stdout.splitlines()
                expected = 5000150000
            values = re.fullmatch(rf"\({expected} (\d+) (\d+) \((\d+) (\d+) (\d+)\)\)", result)
            assert values, p
            ticks, hz, allocated, gc, pause = map(int, values.groups())
            ms = ticks * 1000 / hz
            times.setdefault((str(binary), tier), []).append(ms)
            print(json.dumps(dict(probe=args.probe, engine=str(binary), tier=tier, trial=trial, ms=ms,
                                  allocated=allocated, gc=gc, pause_us=pause,
                                  first=first, last=last)), file=out, flush=True)
for key, samples in times.items():
    print(*key, statistics.median(samples))
