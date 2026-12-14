# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure first and subsequent Babel conversions in the disposable lazy build."""
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from babel import ROOT, request, trial

exe = Path(sys.argv[1]).resolve()
registry = ROOT / "build/babel-ports/ocicl"
form = """(let ((v (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
  (and (equal (coerce v 'list) '(72 195 169 206 187 240 159 140 178))
       (string= (babel:octets-to-string v :encoding :utf-8) "Héλ🌲")))"""
counts = "(list (symbol-value 'egcl.xc::*forced-count*) (symbol-value 'egcl.xc::*deferred-count*))"


def cache(home):
    return {p: p.stat().st_mtime_ns for p in home.rglob("*.fasl")}


with tempfile.TemporaryDirectory() as directory:
    home = Path(directory)
    trial(exe, home)
    files = cache(home)
    assert len(files) == 51
    env = dict(HOME=directory, PATH="/nonexistent", LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    for _ in range(3):
        with subprocess.Popen([exe], cwd=home, env=env, stdin=-1, stdout=-1,
                              stderr=-1, bufsize=0) as p:
            def count():
                p.stdin.write((counts + "\n").encode())
                line = p.stdout.readline().decode().strip()
                assert line.startswith("(") and line.endswith(")"), line
                forced, deferred = map(int, line[1:-1].split())
                assert 0 <= forced <= deferred
                return forced, deferred

            try:
                request(p, "(asdf:load-system :babel)", "T")
                loaded = count()
                first = request(p, form, "T")
                used = count()
                repeat = statistics.median(request(p, form, "T") for _ in range(9))
                assert count() == used
                print(loaded, first, used, repeat)
            finally:
                p.stdin.close()
        assert p.returncode == 0 and files == cache(home)
