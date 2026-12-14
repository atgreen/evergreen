# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Audit SBCL ASDF builds from source with an empty HOME and GNU time."""
import argparse
from collections import Counter
import csv
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from alexandria import ROOT, SBCL

registry = ROOT / "build/babel-ports/ocicl"
counts = {"alexandria": 22, "babel": 28, "trivial-features": 1}
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("system", choices=["babel", "alexandria"])
parser.add_argument("--samples", type=int, default=5)
args = parser.parse_args()
expected = counts if args.system == "babel" else {"alexandria": 22}
check = """(let ((v (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
            (assert (equal (coerce v 'list) '(72 195 169 206 187 240 159 140 178)))
            (assert (string= "Héλ🌲" (babel:octets-to-string v :encoding :utf-8))))"""
base = Path(tempfile.mkdtemp(prefix="sbcl-audit.", dir=ROOT / "build"))
print(f"Logs and FASLs in {base}", file=sys.stderr)
writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow("system sample wall_s user_s sys_s asdf_s sources fasls bytes".split())
for sample in range(args.samples):
    home = base / str(sample)
    home.mkdir()
    env = dict(PATH="/usr/bin", HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    cmd = ["/usr/bin/time", "-o", "time", "-f", "%e %U %S", *SBCL,
           "--eval", "(require :asdf)",
           "--eval", "(assert (notany #'find-package '(:alexandria :babel :trivial-features)))",
           "--eval", f"(time (asdf:load-system :{args.system} :force :all :verbose t))",
           "--eval", "(assert (= 720 (alexandria:factorial 6)))",
           "--eval", "(assert (= 15 (alexandria:binomial-coefficient 6 2)))"]
    if args.system == "babel":
        cmd.extend(["--eval", check])
    with (home / "log").open("w") as log:
        subprocess.run([*cmd, "--quit"], cwd=home, env=env, stdout=log,
                       stderr=subprocess.STDOUT, check=True, timeout=60)
    text = (home / "log").read_text()
    sources = [Path(s).relative_to(registry) for s in re.findall(r'^; compiling file "([^"]+)"', text, re.M)]
    files = list(home.rglob("*.fasl"))
    actual = Counter(p.parts[0].rsplit("-", 1)[0] for p in sources)
    if actual != expected or len(files) != len(sources) or len(set(sources)) != len(files):
        raise RuntimeError(actual, len(files))
    outputs = {f.parts[-3:] for f in files}
    if outputs != {p.with_suffix(".fasl").parts for p in sources}:
        raise RuntimeError("Missing matching output for compiled source")
    seconds, = re.findall(r"([0-9.]+) seconds of real time", text)
    writer.writerow([args.system, sample, *(home / "time").read_text().split(),
                     seconds, len(sources), len(files), sum(f.stat().st_size for f in files)])
    sys.stdout.flush()
