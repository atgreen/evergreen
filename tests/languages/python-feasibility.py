# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare one hand-lowered Core function with the host Python implementation."""
from pathlib import Path
import platform
import subprocess


def make_choice(fallback):
    return lambda x: x or fallback


def reference():
    class Probe:
        pass

    x, fallback = Probe(), object()
    choose = make_choice(fallback)
    calls = 0
    rows = []
    for value in (False, True, 1, False):
        def truth(self):
            nonlocal calls
            assert self is x
            calls += 1
            return value

        Probe.__bool__ = truth
        try:
            result = choose(x)
        except TypeError:
            assert value is not True and value is not False
            label = "invalid"
        else:
            assert result is x or result is fallback
            label = "input" if result is x else "fallback"
        rows.append(f"{label} {calls}")
    return rows


root = Path(__file__).resolve().parents[2]
rows = reference()
assert rows == ["fallback 1", "input 2", "invalid 3", "fallback 4"], rows
p = subprocess.run(["target/release/egcl", "--no-init", "--load",
                    "tests/languages/python-feasibility.lisp"], cwd=root, text=True,
                   capture_output=True, timeout=60)
want = [f"{tier} {row}" for tier in ("T1", "T2") for row in rows]
assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, want, ""), p
print(platform.python_implementation(), platform.python_version(), rows)
print("Native Core T1 and assigned T2 matched all four outcomes after GC.")
