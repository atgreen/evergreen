#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare recording and idle reporters in fresh EGCLs. No dump is requested.

Set EGCL_BASELINE to a matching pre-diagnostics build to measure the cost
of having diagnostics compiled in but disabled at runtime.
"""
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys

binary = os.environ.get("EGCL", Path(__file__).resolve().parents[1] / "target/release/egcl")
env = {k: v for k, v in os.environ.items() if not k.startswith("EGCL_")}


def measure(executable, body, settings):
    form = f"""(time
      (egcl-fiber:finish-fibers
        (egcl-fiber:start-fibers
          (list (egcl-fiber:make-fiber (lambda () {body}))) :carrier-count 1)))"""
    data = subprocess.check_output(
        [executable, "--no-init", "--eval", form, "--eval", "(egcl-ext:exit)"],
        env=dict(env, **settings), stderr=subprocess.STDOUT,
        text=True, timeout=60)
    match = re.search(r"(\d+) us elapsed", data)
    if not match or "watchdog expired" in data:
        raise RuntimeError(data)
    return int(match[1])


modes = {
    "off": {},
    "flight": {"EGCL_FLIGHT": "1"},
    "watchdog": {"EGCL_WATCHDOG_MS": "60000"},
    "SIGQUIT": {"EGCL_SIGQUIT": "1"},
}
if sys.platform.startswith("linux"):
    modes["live"] = {"EGCL_DIAGNOSTICS": "1"}


baseline = os.environ.get("EGCL_BASELINE")
if baseline:
    modes["baseline"] = {}

for label, body in [
    ("50k yields", "(dotimes (i 50000) (egcl-fiber:fiber-yield))"),
    ("10M additions", "(let ((n 0)) (dotimes (i 10000000) (incf n i)) n)"),
]:
    samples = {mode: [] for mode in modes}
    order = list(modes)
    for _ in modes:
        for mode in order:
            executable = baseline if mode == "baseline" else binary
            samples[mode].append(measure(executable, body, modes[mode]))
        order = order[1:] + order[:1]
    medians = {mode: statistics.median(times) for mode, times in samples.items()}
    print(f"{label}   medians of {len(modes)}")
    for mode, elapsed in medians.items():
        # The watchdog enables event recording even when it never expires.
        reference = "flight" if mode == "watchdog" else "off"
        if mode == "baseline":
            print(f"  {mode:10} {elapsed:8} us")
            continue
        if mode == "off" and baseline:
            reference = "baseline"
        change = elapsed / medians[reference] - 1
        print(f"  {mode:10} {elapsed:8} us   {change:+.1%} vs {reference}")
