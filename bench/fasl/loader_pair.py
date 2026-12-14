"""Compare fresh-process EGCL loads, randomizing paired builds on one CPU."""
import csv
import random
from pathlib import Path
import sys
import tempfile

from alexandria import trial

binaries = [Path(p).resolve() for p in sys.argv[1:]]
if len(binaries) != 2:
    sys.exit("usage: loader_pair.py BEFORE AFTER")
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow("sample build phase ready_ms total_ms compile_ms load_ms check_ms bytes".split())
with tempfile.TemporaryDirectory() as directory:
    for i in range(2):
        (Path(directory) / str(i)).mkdir()
    rng = random.Random(2026)
    for sample in range(22):
        for i in rng.sample([0, 1], k=2):
            home = Path(directory) / str(i)
            phase = "compile" if sample == 0 else "load"
            before = {f: f.stat().st_mtime_ns for f in home.glob("*.fasl")}
            result = trial("egcl", home, phase, binaries[i])
            assert all(f.stat().st_mtime_ns == m for f, m in before.items())
            writer.writerow([sample, ("before", "after")[i], phase, *result])
            sys.stdout.flush()
