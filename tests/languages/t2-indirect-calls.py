# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compile indirect calls with T2 from loaded Core and run them.

A language executable such as egpy compiles its runtime this way when it
is built, so a fault here breaks every program it runs.
"""
from pathlib import Path
import platform
import subprocess

root = Path(__file__).resolve().parents[2]
if platform.machine() not in ("x86_64", "AMD64"):
    print("t2 indirect calls: skipped, not x86-64")
    raise SystemExit(0)
p = subprocess.run([root / "target/release/egcl", "--no-init", "--load",
                    root / "tests/languages/t2-indirect-calls.lisp"],
                   capture_output=True, text=True, timeout=600)
lines = [line for line in p.stdout.splitlines() if line.startswith(("ok ", "FAIL ", "  "))]
failed = [line for line in lines if not line.startswith("ok ")]
assert p.returncode == 0 and len(lines) == 9 and not failed, (p.returncode, p.stdout[-2000:], p.stderr[-2000:])
print(f"t2 indirect calls: {len(lines)} functions compiled from loaded Core gave the results T1 gives")
