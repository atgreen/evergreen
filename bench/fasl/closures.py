# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare creation and invocation of short-lived closures in two REPLs."""
import argparse
import csv
import json
import random
import subprocess
import sys

from alexandria import DRIVER, SBCL, request


def trial(binary, record):
    cmd = [*SBCL, "--eval", DRIVER, "--quit"] if binary == "sbcl" else [binary]
    with subprocess.Popen(cmd, stdin=-1, stdout=-1, bufsize=0) as process:
        def events(action):
            process.stdin.write(f"(egcl-ext:events-{action})\n".encode())
            result = process.stdout.readline()
            if not result:
                raise RuntimeError("missing event response")
            return result

        try:
            request(process, "(defun maker (x) (lambda () x))", "MAKER")
            request(process, "(defun probe (n) (let ((v 0)) (dotimes (i n v) "
                    "(setf v (funcall (maker i))))))", "PROBE")
            request(process, "(probe 1000)", "999")
            for n in (100_000, 1_000_000, 1_000_000):
                if record:
                    events("reset")
                    events("start")
                ms = request(process, f"(probe {n})", str(n - 1))
                if record:
                    events("stop")
                    log = json.loads(json.loads(events("json nil")))
                    if log["dropped"]:
                        raise RuntimeError("incomplete event data")
                    gc = [e for e in log["events"] if e["kind"] == "gc-moved"]
                    yield n, ms, len(gc), sum(e["duration_ns"] for e in gc) / 1e6
                else:
                    yield n, ms, "", ""
        finally:
            process.stdin.close()
        if process.wait(timeout=30):
            raise RuntimeError(process.returncode)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before")
    parser.add_argument("after")
    parser.add_argument("--pairs", type=int, default=21)
    parser.add_argument("--record", action="store_true")
    args = parser.parse_args()
    if args.record and "sbcl" in (args.before, args.after):
        parser.error("--record needs two EGCL binaries")
    order = random.Random(2026)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["pair", "binary", "run", "calls", "ms", "collections", "gc_ms"])
    for pair in range(args.pairs):
        for name in order.sample(["before", "after"], 2):
            for run, row in enumerate(trial(getattr(args, name), args.record)):
                writer.writerow([pair, name, run, *row])
            sys.stdout.flush()
