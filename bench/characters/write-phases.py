# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Count work on the application thread between Lisp synchronization points."""

import argparse
import csv
from pathlib import Path
import signal
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "apps"))
from run import receive

EVENTS = ["cycles", "instructions", "branches", "branch-misses"]
CHARACTERS = 4096 * 256


def sample(command, prefix, writer, group, label):
    def step(form):
        child.stdin.write(form + b"\n")
        child.stdin.flush()
        receive(child, log, [b"STEP-DONE"], time.monotonic() + 30, "write phase")

    with prefix.with_suffix(".log").open("xb") as log, subprocess.Popen(
            command, stdin=-1, stdout=-1, stderr=-2) as child:
        try:
            step((HERE / "write-phases.lisp").read_bytes())
            for phase in ("empty", "append", "drain"):
                path = prefix.with_suffix(f".{phase}.csv")
                events = ",".join(f"cpu_core/{event}/u" for event in EVENTS)
                with subprocess.Popen(["perf", "stat", "-x,", "-o", str(path), "-e",
                                       events, "-t", str(child.pid)]) as counter:
                    try:
                        time.sleep(.12)
                        if counter.poll() is not None:
                            raise RuntimeError(f"Cannot attach perf to {child.pid}")
                        step(b":go")
                    finally:
                        counter.send_signal(signal.SIGINT)
                counts = [int(line.split(",")[0]) for line in path.read_text().splitlines()
                          if line and line[0].isdigit()]
                if len(counts) != len(EVENTS) or not all(counts[:3]):
                    raise ValueError(path)
                writer.writerow([group, label, phase, *(round(n / CHARACTERS, 4) for n in counts)])
            step(b":go")
            child.communicate(timeout=5)
            log.flush()
            if child.returncode or b"TEXTS-PASSED" not in prefix.with_suffix(".log").read_bytes().splitlines():
                raise ValueError(prefix)
        finally:
            if child.poll() is None:
                child.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--egcl", default="target/release/egcl")
    args = parser.parse_args()
    args.output.mkdir(parents=True)
    commands = [("egcl", [args.egcl]),
                ("sbcl", ["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger"])]
    with (args.output / "results.csv").open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["group", "build", "phase", *EVENTS])
        for group in range(1, 5):
            for label, command in commands:
                sample(command, args.output / f"{group}-{label}", writer, group, label)
            commands.reverse()


if __name__ == "__main__":
    main()
