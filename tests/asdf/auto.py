# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise threshold-driven publication in a --bundle --profile REPL."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl"


def run(source, auto=True):
    env = dict(PATH="/nonexistent", HOME=str(work),
               CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)")
    if auto:
        env["EGCL_AUTO_T2"] = "1"
    p = subprocess.run([binary], cwd=work, env=env, input=source, text=True,
                       capture_output=True, timeout=120)
    assert p.returncode == 0, (p.stdout[-500:], p.stderr[:500])
    promoted = {}
    for line in p.stderr.splitlines():
        if line.startswith("T1\t"):
            continue
        assert line.startswith("T2\t"), line
        _, slot, revision, mode, hits, raw = line.split("\t")
        name = json.loads(raw)
        assert revision == "1" and int(slot) > 0 and name not in promoted
        assert int(hits) >= {"auto-entry": 1024, "auto-backedge": 16384}[mode]
        promoted[name] = int(hits)
    return p.stdout.splitlines(), promoted


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    forms = """(defparameter *original* #'asdf:asdf-version)
(egcl-ext:function-tier *original*)
(loop repeat 1023 do (asdf:asdf-version))
(egcl-ext:function-tier *original*)
(asdf:asdf-version)
(egcl-ext:function-tier *original*)
(list (funcall *original*) (asdf:asdf-version))
(defun asdf:asdf-version () "new version")
(list (funcall *original*) (asdf:asdf-version))
(+ 1
  2)
(+ * 4)
(defpackage :step-test (:use :cl))
(in-package :step-test)
(package-name *package*)
(+ 4 5) (+ * 1)
:quit
(error "unreachable")
"""
    for auto in (False, True):
        out, promoted = run(forms, auto)
        assert out == ["*ORIGINAL*", "1", "NIL", "1", '"3.3.7"', "2" if auto else "1",
                       '("3.3.7" "3.3.7")', "ASDF/UPGRADE::ASDF-VERSION",
                       '("3.3.7" "new version")', "3", "7", "NIL", '"STEP-TEST"',
                       '"STEP-TEST"', "9", "10"], out
        assert promoted == ({"ASDF/UPGRADE::ASDF-VERSION": 1024} if auto else {}), promoted

    # One invocation can also become hot via a loop. The next invocation
    # must run the installed T2 body and produce the same quoted string.
    out, promoted = run(r"""(length (with-output-to-string (s)
  (uiop/launch-program::escape-sh-token-within-double-quotes
    (make-string 17000 :initial-element #\a) s)))
(egcl-ext:function-tier 'uiop/launch-program::escape-sh-token-within-double-quotes)
(length (with-output-to-string (s)
  (uiop/launch-program::escape-sh-token-within-double-quotes "a" s)))
(egcl-ext:function-invoke-count 'uiop/launch-program::escape-sh-token-within-double-quotes)
""")
    assert out == ["17002", "2", "3", "1"], out
    assert promoted["UIOP/LAUNCH-PROGRAM::ESCAPE-SH-TOKEN-WITHIN-DOUBLE-QUOTES"] >= 16384

    for name in ("egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"):
        shutil.copyfile(here / name, work / name)
    forms = ('(asdf:load-asd (truename "egcl-asdf-probe.asd"))\n'
             + '(asdf:load-system "egcl-asdf-probe")\n' * 6
             + "(list (egcl-ext:function-tier 'asdf:find-component) "
               "(egcl-ext:function-tier 'asdf/session::session-cache))\n"
             + "(defparameter *before* (egcl-ext:function-invoke-count 'asdf:find-component))\n"
             + '(asdf:load-system "egcl-asdf-probe")\n'
             + "(= *before* (egcl-ext:function-invoke-count 'asdf:find-component))\n"
             + '(uiop:symbol-call :egcl-asdf-probe :answer)\n')
    for phase in ("cold", "warm"):
        out, promoted = run(forms)
        assert out[-5:] == ["(2 2)", "*BEFORE*", "T", "T", "42"], out
        assert (work / "compiled.log").read_text() == "package\nconsumer\n"
        assert {"ASDF/COMPONENT::FIND-COMPONENT", "ASDF/SESSION::SESSION-CACHE"} <= promoted.keys(), promoted
        print(phase, promoted)
