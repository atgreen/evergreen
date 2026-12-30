# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare the standalone library catalogue to the public names in R7RS Appendix A."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
# https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-10.html
groups = Path(__file__).with_name("r7rs-exports.txt").read_text().strip().split("\n\n")
exports = dict(group.split("\n", 1) for group in groups)
total = sum(len(words.split()) for words in exports.values())
assert (len(exports), total) == (16, 557)
# Exercise import resolution too. All shared R5RS and R7RS names must agree.
imports = "\n".join(f"(only (scheme {name}) {words})" for name, words in exports.items())
checks = "\n".join(f"(write (library-export-names '(scheme {name}))) (newline)"
                   for name in exports)
program = f"(import (evergreen diagnostics) {imports})\n{checks}"
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=program,
                       text=True, capture_output=True, timeout=30)
    assert (p.returncode, p.stderr) == (0, ""), p
    lines = p.stdout.splitlines()
    assert len(lines) == len(exports), p
    for (name, words), line in zip(exports.items(), lines):
        expected = words.split()
        actual = line.removeprefix("(").removesuffix(")").split()
        assert sorted(actual) == sorted(expected), (
            name, "missing", set(expected) - set(actual), "extra", set(actual) - set(expected),
            "counts", len(actual), len(expected))
    print(f"{tier}: {len(exports)} libraries and {total} exports match R7RS Appendix A")
