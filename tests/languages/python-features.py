# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run each program in tests/languages/python under CPython and egpy.

CPython is the oracle. egpy must match its output and exit code in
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
    # CPython 3.14 unified these messages. Keep checking the exact new
    # spelling from egpy even when the reference interpreter is older.
    output = expected.stdout
    if program.name == "exceptions.py" and sys.version_info < (3, 14):
        for old in ("integer division or modulo", "integer modulo", "float division"):
            output = output.replace(f"ZeroDivisionError: {old} by zero\n",
                                    "ZeroDivisionError: division by zero\n")
    if program.name == "generator_handlers.py" and sys.version_info < (3, 14):
        output = output.replace("zero: integer division or modulo by zero",
                                "zero: division by zero")
    for tier in ("t1", "t2", "auto"):
        actual = subprocess.run([egpy, "--tier", tier, program.name], cwd=program.parent,
                                capture_output=True, text=True, timeout=120)
        if (actual.returncode, actual.stdout) != (expected.returncode, output):
            failures += 1
            print(f"FAIL {program.name} {tier}: exit {actual.returncode}, expected {expected.returncode}")
            want, got = output.splitlines(), actual.stdout.splitlines()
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
