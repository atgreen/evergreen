"""Check the resident T2 builder and verifier against the whole saved unit."""
from pathlib import Path
import argparse
import re
import struct
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--ranges", action="store_true", help="run loop and range analysis")
ranges = parser.parse_args().ranges
here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl-asdf-profile"
with binary.open("rb") as f:
    f.seek(-16, 2)
    start, magic = struct.unpack("<Q8s", f.read(16))
    assert magic == b"EGCLAPP1"
    f.seek(start)
    magic, _, _, _, _, definitions = struct.unpack("<8s4QI", f.read(44))
    assert magic == b"EGUNIT02"

source = "ranges.lisp" if ranges else "ssa.lisp"
with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input=(here / source).read_text(),
                       capture_output=True, timeout=600, check=True)
result = re.fullmatch(r"\((\d+) (\d+) (\d+) (\d+)\)\n", p.stdout)
assert result, (p.stdout, p.stderr[:500])
count, a, b, c = map(int, result.groups())
assert count == definitions and count > 0
passes = ["COMPUTE-LIVENESS", "PLACE-PHIS", "RENAME-CFG", "VERIFY-CFG-SSA"]
if ranges:
    loops, safe, constants = a, b, c
    assert loops > 0 and safe > 0 and 0 <= constants <= safe
    passes += ["BUILD-ANALYZED-SSA", "BUILD-LOOP-SSA", "DISCOVER-LOOPS", "ANALYZE-RANGES"]
    summary = f"{loops} loops, {safe} safe arithmetic sites and {constants} constants"
else:
    blocks, wide, widest = a, b, c
    assert blocks >= count and wide > 0 and widest > 62
    passes += ["BUILD-PRUNED-SSA", "COMPUTE-DOMINANCE"]
    summary = f"{blocks} blocks, {wide} wide functions and up to {widest} homes"
for name in passes:
    assert f'\tentry\t{count}\t"EGCL.XC::{name}"\n' in p.stderr, name
print(f"Verified {count} resident SSA graphs with {summary}.")
