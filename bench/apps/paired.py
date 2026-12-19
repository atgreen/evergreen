# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare two EGCL builds and SBCL on the standard CL-JSON round trip."""

import argparse
import csv
import hashlib
import os
from pathlib import Path
import platform
import random
from statistics import median

import run


def summarize(blocks):
    original, candidate, sbcl = map(median, zip(*blocks))
    print(f"Median seconds: original {original:.4f}, candidate {candidate:.4f}, SBCL {sbcl:.4f}")
    print(f"Elapsed reduction {1 - candidate / original:.2%}, candidate/SBCL {candidate / sbcl:.2f}x")
    if original > sbcl:
        print(f"Gap closed {(original - candidate) / (original - sbcl):.2%}")
    ratios = [b / a for a, b, _ in blocks]
    if len(ratios) >= 2:
        rng = random.Random(5066)
        samples = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(10000))
        print(f"Median paired candidate/original {median(ratios):.4f}, "
              f"bootstrap 95% interval [{samples[249]:.4f}, {samples[9749]:.4f}]")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("output", type=Path, help="new directory for samples, logs and caches")
    parser.add_argument("--runs", type=int, default=21)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("at least one block required")
    for key in ("EGCL_AUTO_T2", "EGCL_PERF_MAP", "EGCL_PERF_JITDUMP"):
        os.environ.pop(key, None)
    commands = {
        "original": run.benchmark_command("egcl", args.original.resolve(strict=True)),
        "candidate": run.benchmark_command("egcl", args.candidate.resolve(strict=True)),
        "sbcl": run.benchmark_command("sbcl", "sbcl"),
    }
    out = args.output.resolve()
    out.mkdir(parents=True)
    deps = run.install_deps()
    with (out / "environment.txt").open("x") as info:
        print(platform.platform(), sorted(os.sched_getaffinity(0)), file=info)
        print("CPU ticks per second", os.sysconf("SC_CLK_TCK"), file=info)
        for label, command in commands.items():
            (out / label).mkdir()
            print(label, command, run.version(command), file=info)
            if label != "sbcl":
                print(hashlib.sha256(Path(command[0]).read_bytes()).hexdigest(), file=info)

    rng = random.Random(5066)
    blocks = []
    with (out / "samples.csv").open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["group", "position", "build", "elapsed_seconds", "cpu_seconds",
                         "peak_kib", "idle_kib"])
        for group in range(1, args.runs + 1):
            order = list(commands)
            rng.shuffle(order)
            times = {}
            for position, label in enumerate(order, 1):
                lisp = "sbcl" if label == "sbcl" else "egcl"
                with (out / f"{group}-{label}.log").open("xb") as log:
                    elapsed, peak, idle, _, cpu = run.sample(
                        lisp, commands[label], "json", deps, out / label, log, 300)
                writer.writerow([group, position, label, elapsed, cpu, peak, idle])
                stream.flush()
                print(group, label, f"{elapsed:.4f} s elapsed, {cpu:.3f} s CPU", flush=True)
                times[label] = elapsed
            blocks.append(tuple(times[label] for label in commands))
    summarize(blocks)


if __name__ == "__main__":
    main()
