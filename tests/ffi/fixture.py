# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Build a C fixture library and run Lisp checks against it in EGCL.

For a cross target set EGCL to its binary, CC to its compiler (with any
--sysroot) and QEMU_LD_PREFIX for binfmt, as in tests/library/run.sh."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
egcl = os.environ.get("EGCL", str(root / "target/release/egcl"))
cc = shlex.split(os.environ.get("CC", "cc"))

# CHECK prints "ok" or "FAIL" for each form. FAILS expects a condition.
PRELUDE = r"""
(defpackage :ffi-test (:use :cl :egcl-ffi))
(in-package :ffi-test)
(defvar *lib* (load-foreign-library (namestring (merge-pathnames "libffitest.so"))))
(defun f (name) (foreign-symbol-pointer name *lib*))
(defun c (name ret types &rest args) (foreign-call (f name) ret types args))
(defmacro check (form expected)
  `(let ((value (handler-case ,form (error (e) (list :error (type-of e) (princ-to-string e))))))
     (format t "~:[FAIL~;ok~] ~A~%" (equalp value ,expected) ',form)
     (unless (equalp value ,expected) (format t "  got ~S~%" value))))
(defmacro fails (form type)
  `(check (handler-case (progn ,form :no-error) (,type () ',type)) ',type))
"""


def run(fixture, checks, label):
    """Compile FIXTURE as libffitest.so, run PRELUDE and CHECKS, and report."""
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        subprocess.run([*cc, "-shared", "-fPIC", "-O1", "-Werror", "-x", "c", "-",
                        "-o", "libffitest.so"], cwd=work, input=fixture, text=True, check=True)
        (work / "test.lisp").write_text(PRELUDE + checks + '\n(format t "done~%")\n')
        env = dict(PATH="/nonexistent", HOME=str(work))
        if "QEMU_LD_PREFIX" in os.environ:
            env["QEMU_LD_PREFIX"] = os.environ["QEMU_LD_PREFIX"]
        proc = subprocess.run([egcl, "--noinform", "--no-userinit"], input='(load "test.lisp")\n',
                              text=True, cwd=work, env=env, capture_output=True, timeout=300)
        # The REPL prints LOAD's value after the test's own output.
        lines = proc.stdout.splitlines()
        failures = [line for line in lines if not line.startswith("ok ")]
        for line in failures[:-2]:
            print(line)
        assert proc.returncode == 0 and proc.stderr == "", proc
        assert failures == ["done", "T"], "failures above"
        print(f"{len(lines) - 2} EGCL-FFI {label} checks passed")
