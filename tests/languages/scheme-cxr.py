# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Embed a unique answer on each path through nested pairs."""
from itertools import product
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = ["(import (scheme base) (scheme cxr) (scheme write))"]
expected = []
for depth in (2, 3, 4):
    for path in product("ad", repeat=depth):
        name = "c" + "".join(path) + "r"
        value = str(len(expected) + 1)
        expected.append(value)
        # Innermost pairs are visited last, hence constructed first.
        for step in path:
            value = f"({value} . #f)" if step == "a" else f"(#f . {value})"
        program.append(f"(write ({name} '{value})) (newline)")

for invalid in ["(caar '())", "(cadr '(one))", "(caadr '(0 1))", "(cddddr '(1 2 3))"]:
    program.append(f"(write (guard (e (else (error-object? e))) {invalid})) (newline)")
    expected.append("#t")

for tier in ("t1", "t2", "auto"):
    def run(source):
        return subprocess.run([binary, "--tier", tier, "-"], text=True,
                              input=source, capture_output=True, timeout=30)

    p = run("\n".join(program))
    assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, expected, ""), p
    p = run("(import (scheme base)) (caddr '(1 2 3))")
    assert p.returncode == 1 and "unbound variable caddr" in p.stderr, p
    p = run("(import (scheme base) (scheme write) (prefix (scheme cxr) p:))"
            "(write (p:caddr '(0 1 42)))")
    assert (p.returncode, p.stdout, p.stderr) == (0, "42", ""), p
    print(f"{tier}: 28 nested pair operations, error handling and library scope passed")
