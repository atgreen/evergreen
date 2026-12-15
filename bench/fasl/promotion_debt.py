# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Track collection work during a clean Babel request and continued allocation."""
import argparse
import csv
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from alexandria import ROOT, request
from phases import CHECK

# Retain one pair at a time. Allocate more than three 4 MiB semispaces.
PRESSURE = """(let ((x (cons 0 0)))
  (dotimes (i 1000000) (setq x (cons i (car x))))
  (+ (car x) (cdr x)))"""


def trial(binary, pressure):
    registry = ROOT / "build/babel-ports/ocicl"
    with tempfile.TemporaryDirectory() as home:
        env = dict(HOME=home, PATH="/nonexistent", LANG="C.UTF-8",
                   CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
        with subprocess.Popen([binary], cwd=home, env=env, stdin=-1, stdout=-1, bufsize=0) as p:
            def events(action):
                p.stdin.write(f"(egcl-ext:events-{action})\n".encode())
                result = p.stdout.readline()
                if not result:
                    raise RuntimeError("missing event response")
                return result

            try:
                request(p, "(find-package :babel)", "NIL")
                events("reset")
                events("start")
                ms = request(p, "(asdf:load-system :babel)", "T")
                if pressure:
                    ms += request(p, PRESSURE, "1999997")
                events("stop")
                log = json.loads(json.loads(events("json nil")))
                if log["dropped"]:
                    raise RuntimeError("incomplete event data")
                gc = [e for e in log["events"] if e["kind"] == "gc-moved"]
                request(p, CHECK, "T")
                if len(list(Path(home).rglob("*.fasl"))) != 51:
                    raise RuntimeError("incomplete cache")
            finally:
                p.stdin.close()
            if p.wait(timeout=30):
                raise RuntimeError(p.returncode)
            durations = [e["duration_ns"] / 1e6 for e in gc]
            return ms, len(gc), sum(durations), max(durations), sum(e["value"] for e in gc)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    rng = random.Random(2026)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow("pair pressure binary ms collections gc_ms longest_ms moved".split())
    for pair in range(args.pairs):
        for pressure in rng.sample([0, 1], 2):
            for name in rng.sample(["before", "after"], 2):
                out.writerow([pair, pressure, name, *trial(getattr(args, name).resolve(), pressure)])
                sys.stdout.flush()


if __name__ == "__main__":
    main()
