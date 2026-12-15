# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Sample saved T1 bodies during a cached Babel load for EGCL_ENTRY_PROFILE."""
import argparse
from bisect import bisect_right
from collections import Counter
from pathlib import Path
import subprocess
import tempfile

from promotion import trial
from request_samples import record
from phases import cache


def stack_counts(mapping, data):
    ranges = sorted((int(a, 16), int(n, 16), name)
                    for row in mapping.splitlines() for a, n, name in [row.split(maxsplit=2)])
    starts = [a for a, _, _ in ranges]
    names = Counter(name for _, _, name in ranges)
    if not ranges or any(a + n > b for (a, n, _), b in zip(ranges, starts[1:])):
        raise ValueError("Missing or overlapping saved ranges")
    exclusive, inclusive = Counter(), Counter()
    raw = subprocess.check_output(["perf", "script", "--no-inline", "-i", data, "-F", "pid,tid,ip"], text=True)
    for sample in raw.strip().split("\n\n"):
        header, *frames = sample.splitlines()
        pid, tid = header.replace("/", " ").split()
        if pid != tid:
            continue
        ancestors = set()
        for depth, frame in enumerate(frames):
            # Caller PCs point just beyond the call. Count recursive frames once.
            ip = int(frame.split()[0], 16) - bool(depth)
            j = bisect_right(starts, ip) - 1
            a, n, name = ranges[j]
            if j >= 0 and ip < a + n and name.startswith("T1:") and names[name] == 1:
                ancestors.add(name[3:])
                if not depth:
                    exclusive[name[3:]] += 1
        inclusive.update(ancestors)
    if not exclusive:
        raise ValueError("No owner samples in named T1 ranges")
    return exclusive, inclusive


def train(binary, home, event, samples):
    calls, own, total = Counter(), Counter(), Counter()
    initial = cache(home)
    if len(initial) != 51 or samples < 1:
        raise ValueError("Expected 51 Babel FASLs and at least one sample")
    for _ in range(samples):
        with tempfile.TemporaryFile(mode="w+") as log:
            mapping, data = record(binary, home, event, training=log)
            if cache(home) != initial:
                raise ValueError("Babel cache changed during training")
            direct, stacks = stack_counts(mapping, data)
            own.update(direct)
            total.update(stacks)
            log.seek(0)
            for line in log:
                row = line.rstrip().split("\t")
                if row[0] == "T1-work":
                    calls[row[1], row[2], row[4].strip('"')] += int(row[3])
    if not calls:
        raise ValueError("No workload counts. Rebuild the profiled REPL.")
    print("EGCL-ENTRY-2")
    for (definition, revision, name), count in sorted(calls.items()):
        if own[name] and count >= samples and "::" in name:
            print(definition, revision, count // samples, own[name], total[name], name, sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--event", default="cycles:u")
    parser.add_argument("--samples", type=int, default=4)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        trial(args.binary.resolve(), home, "t1")
        train(args.binary.resolve(), home, args.event, args.samples)
