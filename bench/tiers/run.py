# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time each kernel in T1 and after automatic T2 promotion, on this machine.

Compare an architecture with itself: the Tier 1 criterion in S390XGOAL.md
is that s390x T1/T2 is within 25 percent of x86-64 T1/T2 per kernel.
FIRST_MS is the first call with promotion enabled. Much more than T1_MS
means that profiling or loop checkpoints slow code before T2 arrives.
Usage: python3 bench/tiers/run.py [EGCL]
"""
import os
import subprocess
import sys
from pathlib import Path

egcl = sys.argv[1] if len(sys.argv) > 1 else "target/release/egcl"
here = Path(__file__).parent


def run(auto, warm):
    env = dict(os.environ, EGCL_AUTO_T2=auto, TIERS_WARM=warm)
    env.pop("EGCL_AUTO_T2", None) if auto == "" else None
    # Automatic promotion runs in the REPL, so feed the files on stdin.
    program = "".join((here / f).read_text() for f in ("kernels.lisp", "driver.lisp"))
    out = subprocess.run([egcl, "--noinform", "--no-init"], input=program + "\n(uiop:quit)\n",
                         text=True, capture_output=True, check=True, env=env).stdout
    rows = [line.split(",") for line in out.splitlines() if line.count(",") == 2]
    return {name: (int(tier), float(ms)) for name, tier, ms in rows}


t1 = run("off", "0")
t2 = run("", "1")
print("kernel,t1_ms,first_ms,t2_ms,t2_tier,t1_over_t2")
for name, (_, ms1) in t1.items():
    tier, ms2 = t2[name]
    first = t2[name + "-first"][1]
    print(f"{name},{ms1:.1f},{first:.1f},{ms2:.1f},{tier},{ms1 / ms2:.2f}")
