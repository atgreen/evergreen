# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time ASDF Babel builds and cached loads with the pinned EGCL ports."""
import argparse
import csv
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from alexandria import DRIVER, ROOT, SBCL, request


def trial(binary, home, evergreen=False, sbcl_profile=False):
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(PATH=os.environ["PATH"] if binary == "sbcl" else "/nonexistent",
               HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    if evergreen:
        cmd = [Path(binary).resolve(), "--no-init", "--eval", f"(progn (require :asdf) {DRIVER})"]
    elif binary == "sbcl":
        cmd = [*SBCL, "--eval", "(require :asdf)"]
        if sbcl_profile:
            cmd.extend(["--load", Path(__file__).resolve().with_name("sbcl-load.lisp")])
        cmd.extend(["--eval", DRIVER, "--quit"])
    else:
        cmd = [Path(binary).resolve()]
    start = time.perf_counter_ns()
    with subprocess.Popen(cmd, cwd=home, env=env, stdin=-1, stdout=-1,
                          stderr=None if binary == "sbcl" else -1, bufsize=0) as p:
        try:
            request(p, "(find-package :babel)", "NIL")
            ready = (time.perf_counter_ns() - start) / 1e6
            elapsed = request(p, "(measure-babel)" if sbcl_profile else "(asdf:load-system :babel)", "T")
            check = request(p, """(let ((v (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
              (and (equal (coerce v 'list) '(72 195 169 206 187 240 159 140 178))
                   (string= (babel:octets-to-string v :encoding :utf-8) "Héλ🌲")))""", "T")
        except BaseException:
            p.kill()
            raise
        finally:
            p.stdin.close()
        if evergreen:
            # --eval prints the final LOOP result after the driver sees EOF.
            out, err = p.stdout.read(), p.stderr.read()
            if out.strip() != b"NIL" or err.strip():
                raise RuntimeError((out, err))
    if p.returncode:
        raise RuntimeError(p.returncode)
    return [round(x, 3) for x in (ready, elapsed, check)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", help="egcl executable or sbcl")
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--evergreen", action="store_true", help="use the older bytecode image")
    options.add_argument("--layout", action="store_true", help="report EGCL native cache bytes on stderr")
    options.add_argument("--sbcl-profile", action="store_true", help="trace SBCL FASL and GC time on stderr")
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if args.binary == "sbcl" and (args.layout or args.evergreen):
        parser.error("SBCL uses its own driver and file format")
    if args.sbcl_profile and args.binary != "sbcl":
        parser.error("--sbcl-profile requires sbcl")
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("sample phase ready_ms asdf_ms check_ms files bytes".split())
    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp)
        for sample in range(args.samples + 1):
            result = trial(args.binary, home, args.evergreen, args.sbcl_profile)
            files = {f: f.stat().st_mtime_ns for f in home.rglob("*.fasl")}
            if len(files) != 51 or (sample and files != cached):
                raise RuntimeError("Missing or changed cache", files)
            cached = files
            writer.writerow([sample, "warm" if sample else "cold", *result, len(files),
                             sum(f.stat().st_size for f in files)])
            sys.stdout.flush()
        if args.layout:
            from layout import layout
            from collections import Counter
            ir = Counter()
            for section, size in layout(cached, ir).most_common():
                print(section, size, file=sys.stderr)
            for key, value in sorted(ir.items()):
                print("ir." + key, value, file=sys.stderr)


if __name__ == "__main__":
    main()
