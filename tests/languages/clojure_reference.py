# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Replay portable programs on the optional reference and each native tier."""
import os
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"


def compare(program, expected, title):
    reference = os.environ.get("CLOJURE_REFERENCE")
    if reference:
        p = subprocess.run(["java", "-cp", reference, "clojure.main", "-"],
                           input=program + "\n(shutdown-agents)\n", text=True, capture_output=True, timeout=60)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        print(f"Reference Clojure agreed on {title}")

    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                           input=program.replace(";;gc", "(collect-garbage)"),
                           capture_output=True, timeout=60)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        print(f"{tier}: {title} passed")
