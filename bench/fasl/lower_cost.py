# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Report exclusive --lower CPU and cons bytes for a fresh EGCL request."""
import argparse
import csv
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from alexandria import ROOT, request
from compiler_cost import MEASURE
from phases import CHECK, cache


def profile(binary, home, source):
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(HOME=str(home), PATH="/nonexistent", LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    with tempfile.TemporaryFile() as log, subprocess.Popen(
            [binary], cwd=home, env=env, stdin=-1, stdout=-1, stderr=log, bufsize=0) as p:
        try:
            if source == "babel":
                request(p, "(find-package :babel)", "NIL")
                request(p, "(asdf:load-system :babel)", "T")
                request(p, CHECK, "T")
                if len(cache(home)) != 51:
                    raise ValueError("Expected 51 FASLs")
            else:
                (home / "sample.lisp").write_text("".join(
                    f"(defun probe-{i} (x) (+ x {i + 1}))\n" for i in range(source)))
                request(p, MEASURE.replace("\n", " "), "MEASURE-FILE")
                request(p, "(measure-file 10)", "T")
                request(p, '(load "out.fasl")', "T")
            for _ in range(3):
                request(p, "nil", "NIL")
            p.stdin.close()
            if p.wait(timeout=30):
                raise RuntimeError(p.returncode)
        except BaseException:
            p.kill()
            log.seek(0)
            print(log.read().decode()[-1200:], file=sys.stderr)
            raise
        log.seek(0)
        times, cons = {}, {}
        for line in log.read().decode().splitlines():
            if line.startswith("request."):
                phase, ns, calls = line.split()
                times[phase[8:]] = int(ns), int(calls)
            elif line.startswith("cons request."):
                _, phase, size = line.split()
                cons[phase[8:]] = int(size)
            elif not line.removeprefix("cons ").startswith(("startup.", "ready.", "check.", "shutdown.")):
                raise ValueError(line)
        if not {"expand", "lower", "core_push"} <= times.keys() or not cons:
            raise ValueError("Expected --request --cpu --compiler --lower --allocations")
        for name in sorted(times.keys() | cons.keys()):
            yield name, *times.get(name, (0, 0)), cons.get(name, 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["source", "phase", "ns", "calls", "cons_bytes"])
    for source in (1, 20, 100, "babel"):
        with tempfile.TemporaryDirectory() as tmp:
            for row in profile(args.binary.resolve(), Path(tmp), source):
                writer.writerow([source, *row])
            sys.stdout.flush()
