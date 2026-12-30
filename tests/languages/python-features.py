# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run each program in tests/languages/python under CPython and egpy.

CPython is the oracle. egpy must produce the same stdout and exit code in
T1, T2 and automatic tiering. Name files on the command line to run a subset.
"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
egpy = root / "target/release/egpy"
programs = sorted(Path(__file__).with_name("python").glob("*.py"))
if sys.argv[1:]:
    programs = [p for p in programs if p.stem in sys.argv[1:]]
failures = 0
for program in programs:
    expected = subprocess.run([sys.executable, "-I", program.name], cwd=program.parent,
                              capture_output=True, text=True, timeout=120)
    for tier in ("t1", "t2", "auto"):
        actual = subprocess.run([egpy, "--tier", tier, program.name], cwd=program.parent,
                                capture_output=True, text=True, timeout=120)
        if (actual.returncode, actual.stdout) != (expected.returncode, expected.stdout):
            failures += 1
            print(f"FAIL {program.name} {tier}: exit {actual.returncode}, expected {expected.returncode}")
            want, got = expected.stdout.splitlines(), actual.stdout.splitlines()
            for i in range(max(len(want), len(got))):
                w = want[i] if i < len(want) else "<missing>"
                g = got[i] if i < len(got) else "<missing>"
                if w != g:
                    print(f"  line {i + 1}: expected {w!r}")
                    print(f"  line {i + 1}:      got {g!r}")
                    break
            if actual.stderr:
                print("  stderr:", actual.stderr.strip()[:400])
            break
    else:
        print(f"ok   {program.name}")
sys.exit(1 if failures else 0)
