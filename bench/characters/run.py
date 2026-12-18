# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare identical character loops in EGCL and SBCL. Run from the repo root."""

import argparse
import os
from pathlib import Path
import statistics
import subprocess

NAMES = "direct call special outer bind read peek skip handler funcall".split()
FUNCTIONS = ["scan-" + n for n in NAMES] + ["fetch-character", "count-character", "read-char", "peek-char"]
SHAPES = [(64, 4096), (1024, 4096), (1024, 256)]
OUT = Path("build/characters")


def run(mode, inspect, egcl):
    env = os.environ.copy()
    env.pop("EGCL_AUTO_T2", None)
    env.pop("EGCL_PERF_JITDUMP", None)
    command = [egcl]
    forms = ['(load "bench/characters/loops.lisp")']
    if mode == "sbcl":
        command = ["sbcl", "--noinform", "--no-sysinit", "--no-userinit",
                   "--disable-debugger", "--script", "/dev/stdin"]
        forms.insert(0, "(declaim (optimize (speed 3) (safety 1)))")
    else:
        if mode == "t1":
            env["EGCL_AUTO_T2"] = "0"
        if inspect:
            env["EGCL_PERF_JITDUMP"] = str((OUT / (mode + ".dump")).resolve())
    for size, calls in SHAPES:
        forms.append(f"(measure-scans {size} {calls} 5)")
        if mode != "sbcl":
            for name in FUNCTIONS:
                forms.append(f'''(format t "~&TIER {name} ~A~%"
                                  (egcl-ext:function-tier '{name}))''')
    if mode == "sbcl" and inspect:
        forms.extend(f"(disassemble '{name})" for name in FUNCTIONS)
    forms.append('(write-line "SCANS-PASSED")')
    log = OUT / (mode + (".inspect" if inspect else ".log"))
    with log.open("w") as stream:
        subprocess.run(command, input="\n".join(forms) + "\n", text=True, env=env,
                       stdout=stream, stderr=subprocess.STDOUT, timeout=240, check=True)
    lines = log.read_text().splitlines()
    if "SCANS-PASSED" not in lines:
        raise ValueError(log)
    rows = iter(line.split() for line in lines if line.startswith("SCAN "))
    for size, calls in SHAPES:
        for name in NAMES:
            times = []
            for _ in range(5):
                _, label, length, count, total, ticks, hz = next(rows)
                expected = sum(map(ord, "aλ水Z")) * (size // 4) * calls
                if (label.lower(), int(length), int(count), int(total)) != (
                        "scan-" + name, size, calls, expected):
                    raise ValueError(log)
                times.append(1e9 * int(ticks) / int(hz) / size / calls)
            if not inspect:
                print(mode, size, calls, name, round(statistics.median(times), 3))
    if next(rows, None):
        raise ValueError(log)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--inspect", action="store_true", help="collect code separately")
    parser.add_argument("--egcl", default="target/release/egcl", help="EGCL executable")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    for implementation in ("auto", "t1", "sbcl"):
        run(implementation, args.inspect, args.egcl)
