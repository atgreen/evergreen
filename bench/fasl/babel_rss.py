# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Pair clean and cached Babel loads under GNU time on Linux."""
import argparse
import csv
from pathlib import Path
import random
import shlex
import sys
import tempfile

from babel import trial


def measure(binary, home):
    wrapper = home / "timed"
    wrapper.write_text("#!/bin/sh\nexec /usr/bin/time -f %M -o peak "
                       + shlex.quote(str(binary.resolve())) + "\n")
    wrapper.chmod(0o700)
    for sample in range(2):
        times = trial(wrapper, home)
        files = {path: path.stat().st_mtime_ns for path in home.rglob("*.fasl")}
        if len(files) != 51 or (sample and files != cached):
            raise RuntimeError("Missing or changed Babel cache", files)
        cached = files
        yield [sample, *times, len(files), int((home / "peak").read_text())]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs=2, type=Path)
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    rng = random.Random(2026)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("pair build sample ready_ms request_ms check_ms files peak_kib".split())
    builds = list(zip(["before", "after"], args.binary))
    for pair in range(args.pairs):
        for name, binary in rng.sample(builds, 2):
            with tempfile.TemporaryDirectory() as directory:
                for row in measure(binary, Path(directory)):
                    writer.writerow([pair, name, *row])
                    sys.stdout.flush()


if __name__ == "__main__":
    main()
