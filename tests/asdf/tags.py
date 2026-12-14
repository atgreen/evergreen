# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Replay the same saved UIOP addition with stable and mixed inputs."""
import json
from pathlib import Path
import re
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
name = "UIOP/LAUNCH-PROGRAM::%SIGNAL-TO-EXIT-CODE"


def sample(mixed):
    second = "1.5" if mixed else "7"
    forms = f"""(loop repeat 8192 do ({name} 7))
(loop repeat 8192 do ({name} {second}))
({name} {second})
"""
    with tempfile.TemporaryDirectory() as work:
        env = dict(PATH="/nonexistent", HOME=work, EGCL_PROFILE_TAGS=name)
        p = subprocess.run([binary], input=forms, cwd=work, env=env,
                           capture_output=True, text=True, timeout=60, check=True)
    assert p.stdout.splitlines() == ["NIL", "NIL", "129.5" if mixed else "135"], p.stdout
    lines = p.stderr.splitlines()
    [entry] = [line for line in lines if line.startswith("T1\t") and line.endswith(json.dumps(name))
               and "\tentry\t" in line]
    _, definition, rev, _, _, heat, _ = entry.split("\t")
    assert (rev, heat) == ("1", "16385"), entry
    [tags] = [line for line in lines if line.startswith("T1-tags\t")]
    _, target, batch = tags.split("\t")
    assert json.loads(target) == name
    # Kind 15 records 1 + (left tag << 4) + right tag. Fixnums use
    # zero regardless of the low nibble, single floats use eleven.
    match = re.fullmatch(rf"\(:egcl-profile 1 \({definition} 1 \d+ 15 {heat} 0"
                         r"((?: \(\d+ \d+\))+)\)\)", batch)
    assert match, batch
    bins = {int(k): int(n) for k, n in re.findall(r"\((\d+) (\d+)\)", match[1])}
    assert set(bins) == ({1, 12} if mixed else {1}), bins
    assert min(bins.values()) >= 128 and sum(bins.values()) >= 256, bins
    print(name, "mixed" if mixed else "stable", bins)


sample(False)
sample(True)
