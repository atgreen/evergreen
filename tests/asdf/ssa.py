"""Check the resident T2 builder and verifier against the whole saved unit."""
from pathlib import Path
import re
import struct
import subprocess
import tempfile

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl-asdf-profile"
with binary.open("rb") as f:
    f.seek(-16, 2)
    start, magic = struct.unpack("<Q8s", f.read(16))
    assert magic == b"EGCLAPP1"
    f.seek(start)
    magic, _, _, _, _, definitions = struct.unpack("<8s4QI", f.read(44))
    assert magic == b"EGUNIT02"

with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input=(here / "ssa.lisp").read_text(),
                       capture_output=True, timeout=300, check=True)
result = re.fullmatch(r"\((\d+) (\d+) (\d+) (\d+)\)\n", p.stdout)
assert result, (p.stdout, p.stderr[:500])
count, blocks, wide, widest = map(int, result.groups())
assert count == definitions and blocks >= count and wide > 0 and widest > 62
for name in ["BUILD-PRUNED-SSA", "COMPUTE-DOMINANCE", "COMPUTE-LIVENESS",
             "PLACE-PHIS", "RENAME-CFG", "VERIFY-CFG-SSA"]:
    assert f'\tentry\t{count}\t"EGCL.XC::{name}"\n' in p.stderr, name
print(f"Verified {count} resident SSA graphs with {blocks} blocks, "
      f"{wide} wide functions and up to {widest} homes.")
