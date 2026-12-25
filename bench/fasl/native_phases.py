# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure exclusive native LOAD phases against an uninstrumented EGCL control."""
import argparse
import csv
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from run import prepare


def counters(stderr, files, elapsed):
    phases = {}
    for line in stderr.splitlines():
        if line.startswith("native."):
            name, ns, calls = line[7:].split()
            if name in phases or int(ns) < 0 or int(calls) < 0:
                raise ValueError(line)
            phases[name] = int(ns), int(calls)
    for name in ("load", "read_native", "read", "checksum"):
        if name not in phases or phases[name][1] != files:
            raise ValueError(f"expected {files} {name} calls, got {phases.get(name)}")
    # The release clock truncates start and end to microseconds.
    if sum(ns for ns, _ in phases.values()) > elapsed + 1000:
        raise ValueError("native phases exceeded LOAD time")
    return phases


def sample(command, fixture, probe):
    paths, driver = fixture
    directory = paths[0].parent
    (directory / "driver.lisp").write_text(driver)
    size = sum(len(path.read_bytes()) for path in paths)
    result = subprocess.run([*command, "driver.lisp"], cwd=directory, text=True,
                            capture_output=True, timeout=180)
    if result.returncode:
        raise RuntimeError(result.stderr)
    [line] = [s for s in result.stdout.splitlines() if s.startswith("RESULT ")]
    elapsed, first, answer, _ = map(int, line.split()[1:])
    if elapsed <= 0 or first < 0 or "READY" not in result.stdout.splitlines():
        raise ValueError(result.stdout)
    row = dict(bytes=size, elapsed_ns=elapsed, first_ns=first, result=answer)
    if probe:
        for name, (ns, calls) in counters(result.stderr, len(paths), elapsed).items():
            row[name + "_ns"] = ns
            row[name + "_calls"] = calls
    elif "native." in result.stderr:
        raise ValueError("expected an uninstrumented control")
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("control", type=Path)
    parser.add_argument("probe", type=Path, help="release with instrument.py --native")
    parser.add_argument("--ppcre", required=True, type=Path)
    parser.add_argument("--samples", type=int, default=21)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("expected positive samples")
    commands = {name: [str(path.resolve(strict=True)), "--no-init", "--load"]
                for name, path in (("control", args.control), ("probe", args.probe))}
    rng = random.Random(2026)
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for label, size in (("tiny", 1), ("medium", 128), ("large", 4096), ("cl-ppcre", 0)):
            fixtures = {name: prepare(cmd, Path(tmp) / label / name, size, args.ppcre)
                        for name, cmd in commands.items()}
            for i in range(args.samples):
                for name in rng.sample(list(commands), 2):
                    row = sample(commands[name], fixtures[name], name == "probe")
                    rows.append(dict(workload=label, sample=i, build=name, **row))
    base = 'workload sample build bytes elapsed_ns first_ns result'.split()
    fields = base + sorted(set().union(*rows) - set(base))
    writer = csv.DictWriter(sys.stdout, fields, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


if __name__ == "__main__":
    main()
