# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare fresh-process EGCL loads, randomizing paired builds on one CPU."""
import argparse
import csv
import random
from pathlib import Path
import sys
import tempfile

from alexandria import trial
from babel import trial as babel_trial

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--babel", action="store_true", help="measure ASDF LOAD-SYSTEM and UTF-8 checks")
parser.add_argument("--pairs", type=int, default=21, help="cached pairs after the initial cache builds")
parser.add_argument("binary", nargs=2, type=Path)
args = parser.parse_args()
if args.pairs < 21:
    parser.error("loader_report.py requires at least 21 pairs")
binaries = [p.resolve() for p in args.binary]
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow("sample build phase ready_ms total_ms compile_ms load_ms check_ms bytes".split())
with tempfile.TemporaryDirectory() as directory:
    for i in range(2):
        (Path(directory) / str(i)).mkdir()
    rng = random.Random(2026)
    for sample in range(args.pairs + 1):
        for i in rng.sample([0, 1], k=2):
            home = Path(directory) / str(i)
            phase = "compile" if sample == 0 else "load"
            before = {f: f.stat().st_mtime_ns for f in home.rglob("*.fasl")}
            if args.babel:
                ready, elapsed, check = babel_trial(binaries[i], home)
                files = list(home.rglob("*.fasl"))
                if len(files) != 51:
                    raise RuntimeError("Unexpected Babel FASL count", files)
                # ASDF's cold request combines compilation and dependency loads.
                result = [ready, elapsed, "", elapsed if sample else "", check,
                          sum(f.stat().st_size for f in files)]
            else:
                result = trial("egcl", home, phase, binaries[i])
            if sample and before != {f: f.stat().st_mtime_ns for f in home.rglob("*.fasl")}:
                raise RuntimeError("Changed FASL cache")
            writer.writerow([sample, ("before", "after")[i], phase, *result])
            sys.stdout.flush()
