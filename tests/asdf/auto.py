# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise threshold-driven publication in a --bundle --profile REPL."""
import json
from pathlib import Path
import select
import shutil
import time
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
                       '("3.3.7" "3.3.7")', "ASDF/UPGRADE:ASDF-VERSION",
                       '("3.3.7" "new version")', "3", "7", "NIL", '"STEP-TEST"',
                       '"STEP-TEST"', "9", "10"], out
        assert promoted == ({"ASDF/UPGRADE::ASDF-VERSION": 1024} if auto else {}), promoted

    # A submitted job cannot publish until the next complete input.
    # Redefine at that very input, before the owner can collect the result.
    def background(redefine):
        with subprocess.Popen([binary], cwd=work, env=dict(PATH="/nonexistent", HOME=str(work),
                              EGCL_AUTO_T2="background"), stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as proc:
            def evaluate(form):
                print(form, file=proc.stdin, flush=True)
                assert select.select([proc.stdout], [], [], 30)[0], form
                value = proc.stdout.readline().strip()
                assert value, (form, proc.poll())
                return value

            def completion():
                deadline = time.monotonic() + 30
                while not select.select([proc.stderr], [], [], 0.01)[0]:
                    assert time.monotonic() < deadline, "background compiler stalled"
                    assert evaluate("(+ 1 2)") == "3"
                return proc.stderr.readline().strip()

            try:
                assert evaluate("(defparameter *old* #'asdf:asdf-version)") == "*OLD*"
                assert evaluate("(loop repeat 1024 do (asdf:asdf-version))") == "NIL"
                if redefine:
                    assert evaluate('(defun asdf:asdf-version () "new")') == "ASDF/UPGRADE:ASDF-VERSION"
                row = completion()
                if redefine:
                    assert row.startswith('T2-declined\t"ASDF/UPGRADE::ASDF-VERSION"') and "Stale" in row, row
                else:
                    assert row.startswith("T2\t") and row.endswith(
                        '\t1\tbackground-entry\t1024\t"ASDF/UPGRADE::ASDF-VERSION"'), row
                expected = '(1 "3.3.7" "new")' if redefine else '(2 "3.3.7" "3.3.7")'
                assert evaluate("(list (egcl-ext:function-tier *old*) (funcall *old*) "
                                "(asdf:asdf-version))") == expected
                assert "egcl-t2" in {p.read_text().strip()
                                     for p in Path(f"/proc/{proc.pid}/task").glob("*/comm")}
                # The same worker must accept another job after either outcome.
                assert evaluate(r"""(length (with-output-to-string (s)
                  (uiop/launch-program::escape-sh-token-within-double-quotes
                    (make-string 17000 :initial-element #\a) s)))""".replace("\n", " ")) == "17002"
                row = completion()
                # Character output can heat the stream predicate before the loop.
                if row.startswith('T2-declined\t"COMMON-LISP::OPEN-STREAM-P"\t') and row.endswith("Stale"):
                    row = completion()
                assert row.startswith("T2-guards\t") and row.endswith(
                    '"UIOP/LAUNCH-PROGRAM::ESCAPE-SH-TOKEN-WITHIN-DOUBLE-QUOTES"'), row
                row = proc.stderr.readline().strip()
                assert "\tbackground-backedge\t" in row and row.endswith(
                    '"UIOP/LAUNCH-PROGRAM::ESCAPE-SH-TOKEN-WITHIN-DOUBLE-QUOTES"'), row
                assert evaluate("(egcl-ext:function-tier "
                                "'uiop/launch-program::escape-sh-token-within-double-quotes)") == "2"
                # At the entry threshold only about 32 tag samples exist.
                # Admission must defer this site without marking it attempted.
                add = "uiop/launch-program::%signal-to-exit-code"
                assert evaluate(f"(loop repeat 1024 do ({add} 7))") == "NIL"
                # Train integer-only on one run and mix floats into the other.
                operand = "7" if redefine else "1.5"
                assert evaluate(f"(loop repeat 8192 do ({add} {operand}))") == "NIL"
                row = completion()
                if redefine:
                    assert row.startswith("T2-guards\t") and row.endswith(
                        f'\t1\t"{add.upper()}"'), row
                    row = proc.stderr.readline().strip()
                assert row.endswith(f'\tbackground-entry\t9216\t"{add.upper()}"'), row
                assert evaluate(f"(list (egcl-ext:function-tier '{add}) ({add} 7) "
                                f"({add} 1.5))") == "(2 135 129.5)"
                if redefine:
                    row = completion()
                    assert row.startswith("T2-backoff\t") and row.endswith(
                        f'\t"{add.upper()}"'), row
                assert evaluate(f"(list (egcl-ext:function-tier '{add}) ({add} 1.5) "
                                f"(egcl-ext:function-tier 'uiop/launch-program::"
                                f"escape-sh-token-within-double-quotes))") == (
                                    "(1 129.5 2)" if redefine else "(2 129.5 2)")
                # A dynamic definition has its own relocation pools even
                # though every standalone object has definition number 1.
                for fn in ("live-repl", "live-fasl"):
                    source = f"(defun {fn} (x) (if x (+ x (abs -2)) '#:private))"
                    if fn == "live-fasl":
                        (work / "live.lisp").write_text(source)
                        assert evaluate('(progn (compile-file "live.lisp" :verbose nil) t)') == "T"
                        (work / "live.lisp").unlink()
                        assert evaluate('(load "live.fasl")') == "T"
                    else:
                        assert evaluate(source) == fn.upper()
                    assert evaluate(f"(defparameter *kept* #'{fn})") == "*KEPT*"
                    assert evaluate(f"(defparameter *token* ({fn} nil))") == "*TOKEN*"
                    assert evaluate(f"(loop repeat 1023 do ({fn} 40))") == "NIL"
                    if redefine:
                        assert evaluate(f"(defun {fn} (x) (- x 2))") == fn.upper()
                    else:
                        assert evaluate("(dotimes (i 300000) (cons i i))") == "NIL"
                    row = completion()
                    if redefine:
                        assert row.startswith(f'T2-declined\t"COMMON-LISP-USER::{fn.upper()}"') and "Stale" in row, row
                    else:
                        assert row.endswith(f'\t1\thelper-entry\t1024\t"COMMON-LISP-USER::{fn.upper()}"'), row
                    assert evaluate(f"(list (egcl-ext:function-tier *kept*) (eq *token* "
                                    f"(funcall *kept* nil)) (funcall *kept* 40) ({fn} 40))") == (
                                        "(1 T 42 38)" if redefine else "(2 T 42 42)")
                out, err = proc.communicate(":quit\n", timeout=30)
                assert proc.returncode == 0 and not out, (out, err[:500])
                rows = [row for row in err.splitlines() if not row.startswith("T1\t")]
                assert not rows, rows
            finally:
                if proc.poll() is None:
                    proc.kill()

    background(True)
    background(False)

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
