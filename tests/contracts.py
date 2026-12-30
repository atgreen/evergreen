#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Keep Core operation knowledge in compiler/core.lisp.

Each predicate below is a property of *CORE-CONTRACTS*. A quoted list of
operation names elsewhere in compiler/ that names exactly the same set
duplicates the table and drifts when an operation is added. Use the
predicate instead. A list that differs from a property on purpose is
fine; say why next to it.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
core = (root / "compiler" / "core.lisp").read_text()

contracts = {}
for m in re.finditer(r"\(define '\(([^)]*)\)\s+('?\([^)]*\)|nil)\s+:(\S+)\s+:(\S+)"
                     r"((?:\s+:[\w-]+\s+:?[\w-]+)*)\)", core):
    props = dict(re.findall(r":([\w-]+)\s+:?([\w-]+)", m.group(5)))
    for name in m.group(1).split():
        contracts[name] = {"roles": m.group(2), "control": props.get("control", "next"),
                           "landing": props.get("landing")}
if len(contracts) < 100:
    sys.exit(f"parsed only {len(contracts)} Core contracts from core.lisp")

def where(test):
    return frozenset(n for n, c in contracts.items() if test(c))

properties = {
    "CORE-TERMINAL-P": where(lambda c: c["control"] in ("jump", "return", "transfer")),
    "CORE-LEAVES-BODY-P": where(lambda c: c["control"] in ("return", "transfer")),
    "CORE-FAILURE-LINKED-P": where(lambda c: ":failure-slot" in c["roles"]),
    "CORE-LANDING-P": where(lambda c: c["landing"] == "t"),
}

status = 0
for path in sorted((root / "compiler").glob("*.lisp")):
    if path.name == "core.lisp":
        continue
    for number, line in enumerate(path.read_text().splitlines(), 1):
        for m in re.finditer(r"'\((:[^()']*)\)", line):
            names = frozenset(m.group(1).split())
            for predicate, members in properties.items():
                if names == members:
                    print(f"{path.relative_to(root)}:{number}: use EGCL.ABI::{predicate}")
                    status = 1
sys.exit(status)
