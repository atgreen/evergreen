# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Randomize two EGCL builds and SBCL across clean and cached Babel requests."""
import argparse
import csv
from pathlib import Path
import random
import sys
import tempfile

from babel import trial
from phases import cache


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before")
    parser.add_argument("after")
    parser.add_argument("--samples", type=int, default=11)
    args = parser.parse_args()
    binaries = dict(before=args.before, after=args.after, sbcl="sbcl")
    rng = random.Random(713)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow("block order binary phase ready_ms request_ms utf8_ms files bytes".split())
    for block in range(args.samples):
        for order, name in enumerate(rng.sample(list(binaries), len(binaries))):
            with tempfile.TemporaryDirectory() as temp:
                home = Path(temp)
                original = None
                for phase in ("clean", "cached"):
                    times = trial(binaries[name], home)
                    files = cache(home)
                    if len(files) != 51 or (original is not None and original != files):
                        raise RuntimeError("Missing or changed cache", name, phase)
                    original = files
                    out.writerow([block, order, name, phase, *times, len(files),
                                  sum(size for size, _ in files.values())])
                    sys.stdout.flush()


if __name__ == "__main__":
    main()
