#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check for a regression by interleaving two builds on one calibrated case."""
import argparse
import json
import os
from pathlib import Path
import random
from statistics import median
import tempfile

from run import SPEC, checkout, sample
from report import interval
from trace import trace


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--case", choices=list(SPEC["cases"]), required=True)
    parser.add_argument("--tier", choices=["auto", "t1", "t2"], required=True)
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--seed", type=int, default=824)
    parser.add_argument("--passes", type=int, default=0,
                        help="diagnostic only, record this many same-process batches")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.samples < 10:
        parser.error("need at least ten processes per build")
    if args.passes < 0:
        parser.error("passes cannot be negative")
    checkout()
    rng = random.Random(args.seed)
    times = {"before": [], "after": []}
    with tempfile.TemporaryDirectory() as tmp, args.out.open("x") as out:
        print(json.dumps(dict(suite=SPEC["commit"], case=args.case, tier=args.tier,
                              seed=args.seed, samples=args.samples, passes=args.passes,
                              before=args.before.name,
                              after=args.after.name)), file=out)
        for trial in range(args.samples):
            order = list(times)
            rng.shuffle(order)
            for build in order:
                os.environ["EGSCM"] = str(getattr(args, build).resolve())
                if args.passes:
                    result = trace(args.case, args.tier, args.passes, Path(tmp))
                    final = result["samples"][-1]
                    result["ms"] = 1000 * final["ticks"] / final["hz"] / final["units"]
                else:
                    result = sample(args.tier, args.case, Path(tmp), 1, 120)
                print(json.dumps(dict(trial=trial, build=build, **result)), file=out, flush=True)
                if "error" in result:
                    raise ValueError(result["error"])
                times[build].append(result["ms"])
    for build, samples in times.items():
        print(build, median(samples))
    print("before/after", median(times["before"]) / median(times["after"]),
          "95% interval", interval([(times["before"], times["after"])], args.seed))


if __name__ == "__main__":
    main()
