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

    def evaluate(rows):
        with data.open("w") as f:
            print(json.dumps({"suite": SPEC["commit"]}), file=f)
            for row in rows:
                print(json.dumps(row), file=f)
        _, values = read(data)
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


with tempfile.TemporaryDirectory() as tmp:
    check(Path(tmp))
print("Checked complete comparisons and eight invalid or incomplete inputs")
