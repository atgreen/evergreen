#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Measure a stopped child's executable mappings separately from its Lisp counters."""
import os
from pathlib import Path
import subprocess


def executable_bytes(pid):
    maps = Path(f"/proc/{pid}/maps")
    if not maps.exists():
        return None
    total = 0
    for line in maps.read_text().splitlines():
        address, permissions, *_ = line.split()
        if "x" in permissions:
            lo, hi = address.split("-")
            total += int(hi, 16) - int(lo, 16)
    return total


egcl = os.environ.get("EGCL", "target/release/egcl")
source = Path(__file__).with_suffix(".lisp")
with subprocess.Popen([egcl, "--no-init", "--load", source, "--eval", "(egcl-ext:exit)"],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as child:
    try:
        rows = []
        print("batch bodies text metadata live executable", flush=True)
        for batch in range(7):
            line = child.stdout.readline()
            assert line.startswith("SAMPLE "), line
            row = [int(n) for n in line.split()[1:]]
            assert len(row) == 5 and row[0] == batch, row
            row.append(executable_bytes(child.pid))
            print(*row, flush=True)
            rows.append(row)
            child.stdin.write("x\n")
            child.stdin.flush()
        remaining, _ = child.communicate(timeout=30)
        assert child.returncode == 0 and "PASS saved adders" in remaining, remaining
    finally:
        if child.poll() is None:
            child.kill()
