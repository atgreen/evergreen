# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Randomized cached LOAD-SYSTEM probes in fresh ASDF-ready processes."""
import argparse
import csv
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import time

from alexandria import DRIVER, ROOT, SBCL, request

CHECK = """(let ((v (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
  (and (equal (coerce v 'list) '(72 195 169 206 187 240 159 140 178))
       (string= (babel:octets-to-string v :encoding :utf-8) "Héλ🌲")))""".replace("\n", " ")


def trial(tree, home, engine, mode, cpu):
    sbcl = engine == "sbcl"
    timed = mode != "native"
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(HOME=str(home), LANG="C.UTF-8", PATH=os.environ["PATH"] if sbcl else "/nonexistent",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    cmd = [tree / mode / "target/release/egcl"]
    if sbcl:
        cmd = [*SBCL, "--eval", "(require :asdf)"]
        if timed:
            cmd += ["--load", Path(__file__).with_name("sbcl-phases.lisp").resolve(),
                    "--eval", f"(setup-phases {'t' if mode == 'detail' else 'nil'} {3 if cpu else 1})"]
        cmd += ["--eval", DRIVER, "--quit"]
    with tempfile.TemporaryFile() as err:
        with subprocess.Popen(cmd, env=env, cwd=home, stdin=-1, stdout=-1,
                              stderr=err, bufsize=0) as p:
            try:
                request(p, "(find-package :babel)", "NIL")
                # Linux dynamic process clock, including any helper threads.
                clock = (~p.pid << 3) | 2
                start = time.clock_gettime_ns(clock)
                ms = request(p, "(timed-babel)" if sbcl and timed else "(asdf:load-system :babel)", "T")
                elapsed = time.clock_gettime_ns(clock) - start
                request(p, CHECK, "T")
                for _ in range(3):  # EGCL's probe expects six one-line forms.
                    request(p, "nil", "NIL")
                p.stdin.close()
                if p.wait(timeout=30):
                    raise RuntimeError(p.returncode)
            except BaseException:
                p.kill()
                err.seek(0)
                print(err.read().decode()[-3000:], file=sys.stderr)
                raise
        err.seek(0)
        rows = {"wall": (round(ms * 1e6), 1), "process": (elapsed, 1)}
        for line in err.read().decode().splitlines():
            if line.startswith("request."):
                phase, ns, calls = line.split()
                rows[phase[8:]] = int(ns), int(calls)
            elif not sbcl and not line.startswith(("startup.", "ready.", "check.", "shutdown.")):
                raise RuntimeError(line)
        if timed and rows["load"][1] != 51:
            raise RuntimeError(rows)
        return rows


def cache(home):
    return {f: (f.stat().st_size, f.stat().st_mtime_ns) for f in home.rglob("*.fasl")}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    parser.add_argument("--samples", type=int, default=21)
    parser.add_argument("--cpu", action="store_true", help="use with instrument.py --cpu")
    args = parser.parse_args()
    tree = args.tree.resolve()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("sample engine mode phase ns calls".split())
    rng = random.Random(2026)
    with tempfile.TemporaryDirectory() as directory:
        caches = {}
        for engine in ("sbcl", "egcl"):
            for mode in ("native", "light", "detail"):
                home = Path(directory) / engine / mode
                home.mkdir(parents=True)
                trial(tree, home, engine, mode, args.cpu)
                caches[engine, mode] = home, cache(home)
                assert len(caches[engine, mode][1]) == 51
        for i in range(args.samples):
            for key in rng.sample(list(caches), len(caches)):
                home, files = caches[key]
                rows = trial(tree, home, *key, args.cpu)
                assert cache(home) == files
                for phase, (ns, calls) in rows.items():
                    writer.writerow([i, *key, phase, ns, calls])
                sys.stdout.flush()


if __name__ == "__main__":
    main()
