#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise report failure modes without treating a CI runner as a timing lab."""
import json
from pathlib import Path
import tempfile

from report import comparisons, read
from run import SPEC


def check(directory):
    data = directory / "fixture.jsonl"
    cases = list(SPEC["cases"])

    def evaluate(rows, launch=None):
        info = {"suite": SPEC["commit"]}
        if launch:
            info.update(protocol="script-v1", samples=10)
        with data.open("w") as f:
            print(json.dumps(info), file=f)
            for row in rows:
                print(json.dumps(row), file=f)
        _, values = read(data, launch)
        return next(comparisons(values, cases, 1))

    samples = [dict(engine=e, case=c, trial=t, ms=ms)
               for e, ms in [("t1", 2), ("auto", 1)]
               for c in cases for t in range(10)]
    assert evaluate(samples) == ("t1", "auto", (2, 2, 2, len(cases), 0))
    for partial in (samples[:-1], samples[1:], samples[:-10],
                    [*samples[:-1], dict(samples[-1], error="timeout")],
                    [*samples, dict(samples[-1], trial=10)]):
        assert evaluate(partial) == ("t1", "auto", None)
    for invalid in (samples + samples[:1], [*samples[:-1], dict(samples[-1], ms=0)],
                    [*samples[:-1], dict(samples[-1], ms=float("nan"))]):
        try:
            evaluate(invalid)
        except ValueError:
            continue
        raise AssertionError("accepted duplicate or invalid measurement")

    paired = [dict(row, first={"process_ms": row["ms"]},
                   repeat={"process_ms": 1}) for row in samples]
    assert evaluate(paired, "first") == ("t1", "auto", (2, 2, 2, len(cases), 0))
    assert evaluate(paired, "repeat") == ("t1", "auto", (1, 1, 1, 0, 0))
    try:
        read(data)
    except ValueError:
        pass
    else:
        raise AssertionError("treated a script launch as a warmed timing")
    lines = data.read_text().splitlines()
    header = json.loads(lines[0])
    header["invalid_engines"] = {"t1": "library changed"}
    lines[0] = json.dumps(header)
    data.write_text("\n".join(lines) + "\n")
    _, values = read(data, "first")
    assert next(comparisons(values, cases, 1)) == ("t1", "auto", None)
    del paired[0]["repeat"]
    assert evaluate(paired, "first") == ("t1", "auto", None)


with tempfile.TemporaryDirectory() as tmp:
    check(Path(tmp))
print("Checked warmed and fixed-work comparisons and rejected incomplete or invalid inputs")
