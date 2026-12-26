#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare workload time with and without process recording in fresh EGCLs."""
import os
from pathlib import Path
import re
import statistics
import subprocess

binary = os.environ.get("EGCL", Path(__file__).resolve().parents[1] / "target/release/egcl")
env = {k: v for k, v in os.environ.items() if not k.startswith("EGCL_")}


def measure(body, enabled):
    form = f"""(time
      (egcl-fiber:finish-fibers
        (egcl-fiber:start-fibers
          (list (egcl-fiber:make-fiber (lambda () {body}))) :carrier-count 1)))"""
    data = subprocess.check_output(
        [binary, "--no-init", "--eval", form, "--eval", "(egcl-ext:exit)"],
        env=dict(env, EGCL_FLIGHT=enabled), stderr=subprocess.STDOUT,
        text=True, timeout=60)
    match = re.search(r"(\d+) us elapsed", data)
    if not match:
        raise RuntimeError(data)
    return int(match[1])


for label, body in [
    ("50k yields", "(dotimes (i 50000) (egcl-fiber:fiber-yield))"),
    ("10M additions", "(let ((n 0)) (dotimes (i 10000000) (incf n i)) n)"),
]:
    samples = {"0": [], "1": []}
    for setting in "0110011001":
        samples[setting].append(measure(body, setting))
    off, on = (statistics.median(values) for values in samples.values())
    print(f"{label}   median of five   off {off} us   on {on} us   {(on/off-1):+.1%}")
