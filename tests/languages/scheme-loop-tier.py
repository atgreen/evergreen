# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Test hot loop promotion and bounded allocation without timing a CI worker."""
import os
import json
import re
import subprocess

for trips, calls, hot in [(10000, 1, False), (1000000000, 1, True), (10000, 30000, True)]:
    p = subprocess.run([os.environ.get("EGSCM", "target/release/egscm"), "--tier", "auto", "bench/scheme/loops.scm"],
                       input=f"{trips} {calls}\n", capture_output=True, text=True, timeout=90)
    assert p.returncode == 0 and not p.stderr, p
    first, value, memory, last, events = p.stdout.splitlines()
    assert int(value) == trips * (trips + 1) // 2, p
    assert re.fullmatch(r'\(\("bench/scheme/loops.scm:\d+:\d+" 1\)\)', first), p
    assert last == (first[:-3] + "2))" if hot else first), p
    allocated, collections, pause = map(int, memory.strip("()").split())
    assert 0 <= allocated < 1024 * 1024 + 1024 * calls and min(collections, pause) >= 0, p
    log = json.loads(events)
    assert log["dropped"] == log["deopts_at_return"] == 0, p
    transitions = [e["kind"] for e in log["events"] if e["kind"] in ("promotion", "osr")]
    assert transitions == (["promotion", "osr"] if hot else []), p
    print(f"{calls} calls of {trips} steps, {value} verified, {allocated} bytes, transitions {transitions}")
