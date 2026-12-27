# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the resident T2 builder and verifier against the whole saved unit."""
from pathlib import Path
import argparse
import platform
import re
import struct
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--ranges", action="store_true", help="run loop and range analysis")
mode.add_argument("--select", action="store_true", help="select both targets and emit native code")
mode.add_argument("--assign", action="store_true", help="assign and verify all native bodies")
args = parser.parse_args()
here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl"
with binary.open("rb") as f:
    f.seek(-16, 2)
    start, magic = struct.unpack("<Q8s", f.read(16))
    assert magic == b"EGCLREP1"
    f.seek(start)
    magic, _, _, _, _, definitions = struct.unpack("<8s4QI", f.read(44))
    assert magic == b"EGUNIT02"

source = ("assign.lisp" if args.assign else "select.lisp" if args.select else
          "ranges.lisp" if args.ranges else "ssa.lisp")
with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input=(here / source).read_text(),
                       capture_output=True, timeout=1800 if args.assign else 600, check=True)
fields = 5 if args.assign else 4
result = re.fullmatch(r"\(" + " ".join([r"(\d+)"] * fields) + r"\)\n", p.stdout)
assert result, (p.stdout, p.stderr[:500])
count, a, b, c, *extra = map(int, result.groups())
assert count == definitions and count > 0
passes = ["COMPUTE-LIVENESS", "PLACE-PHIS", "RENAME-CFG", "VERIFY-CFG-SSA"]
if args.ranges or args.select or args.assign:
    passes += ["BUILD-ANALYZED-SSA", "BUILD-LOOP-SSA", "DISCOVER-LOOPS", "ANALYZE-RANGES"]
target = "aarch64" if platform.machine() in ("aarch64", "arm64") else "x64"
if args.assign:
    wide, registers, size = a, b, c
    assert wide > 0 and registers > 0 and size > count
    passes += ["COMPUTE-LIVE-PLAN", "ASSIGN-FRAGMENTS", f"EMIT-ASSIGNED-{target.upper()}"]
    declined, = extra
    assert 0 <= declined < count
    summary = (f"{count - declined} verified {target} bodies, {declined} frame-limit declines, "
               f"{wide} wide frames, {registers} register fragments, {size} object bytes")
elif args.select:
    x64, arm64, size = a, b, c
    assert x64 > 0 and arm64 > 0 and size > count
    passes.append("EMIT-SELECTED-STACK-AARCH64" if target == "aarch64" else "EMIT-SELECTED-STACK")
    assert f'\tentry\t{2 * count}\t"EGCL.XC::SELECT-MACHINE-FUNCTION"\n' in p.stderr
    summary = f"{x64} x64 and {arm64} arm64 selected sites, {size} verified {target} object bytes"
elif args.ranges:
    loops, safe, constants = a, b, c
    assert loops > 0 and safe > 0 and 0 <= constants <= safe
    summary = f"{loops} loops, {safe} safe arithmetic sites and {constants} constants"
else:
    blocks, wide, widest = a, b, c
    assert blocks >= count and wide > 0 and widest > 62
    passes += ["BUILD-PRUNED-SSA", "COMPUTE-DOMINANCE"]
    summary = f"{blocks} blocks, {wide} wide functions and up to {widest} homes"
# assign.lisp also builds one oversized body, which the native emitter declines.
entries = count + 1 if args.assign else count
for name in passes:
    assert f'\tentry\t{entries}\t"EGCL.XC::{name}"\n' in p.stderr, name
print(f"Verified {count} resident SSA graphs with {summary}.")
