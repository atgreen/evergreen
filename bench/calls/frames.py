# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare entry cost at fixed frame sizes using two x86-64 T1 emitters."""
import argparse
import csv
import random
import subprocess
import sys
import tempfile
from pathlib import Path

from run import instrument, timed_process

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("roots", nargs=2, type=Path, metavar="checkout")
parser.add_argument("--sizes", type=int, nargs="+", default=[32, 64, 128, 256, 512, 1023])
args = parser.parse_args()
roots = [p.resolve() for p in args.roots]
sizes = args.sizes
probe = Path(__file__).resolve().with_name("emit.lisp")
rng = random.Random(2026)
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow(["block", "locals", "build", "ops", "cpu_ns", "text"])
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    for root, name in zip(roots, ["before", "after"]):
        path = base / name
        path.mkdir()
        subprocess.run(["sbcl", "--script", "abi/generate.lisp", path], cwd=root, check=True)
        offset = next(int(s.split()[2]) for s in (path/"abi.h").read_text().splitlines()
                      if s.startswith("#define EGCL_EXEC_DEOPTS "))
        for n in sizes:
            d = path / str(n)
            d.mkdir()
            subprocess.run(["sbcl", "--script", probe, path/"abi.lisp", str(d)+"/", str(n + 1)],
                           cwd=root, check=True)
            instrument(d/"T-step1", offset)
    for block in range(7):
        for n in rng.sample(sizes, len(sizes)):
            for name in rng.sample(["before", "after"], 2):
                path = base/name/str(n)
                row = timed_process(path, [roots[1]/"target/release/examples/calls", path, "one", "TT"],
                                    False, compile_ns="NA")
                writer.writerow([block, n, name, row[0], row[3], row[5]])
                sys.stdout.flush()
