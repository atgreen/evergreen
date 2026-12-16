# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""COMPILE-FILE cases that CFFI needs: instance literals from macros
through MAKE-LOAD-FORM, readers of a class defined in EVAL-WHEN when the
FASL loads in the compiling session, and methods specialized on classes
that only the running image defines."""
from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"


def run(forms, work):
    proc = subprocess.run([egcl, "--no-userinit"], input=forms, text=True, cwd=work,
                          env=dict(PATH="/nonexistent", HOME=str(work)),
                          capture_output=True, check=True, timeout=120)
    assert proc.stderr == "", proc
    return proc.stdout.splitlines()


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / "forms.lisp").write_text("""(defpackage :cf-test (:use :cl))
(in-package :cf-test)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass thing () ((name :initarg :name :reader thing-name)))
  (defmethod make-load-form ((x thing) &optional env)
    (declare (ignore env))
    `(make-instance 'thing :name ',(thing-name x))))
(defmacro literal-thing (name) (make-instance 'thing :name name))
(defun thing-1 () (thing-name (literal-thing :alpha)))
(defun thing-2 () (literal-thing :beta))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass early () ((slot :initform 7 :reader early-slot))))
(defun early-value () (early-slot (make-instance 'early)))
(defmethod operation-tag ((o asdf:compile-op)) :compile)
""")
    # Compile and load in one session, then load the FASL in a fresh one.
    assert run("""(progn (compile-file "forms.lisp") (load "forms.fasl") :loaded)
(list (cf-test::thing-1) (eq (cf-test::thing-2) (cf-test::thing-2)) (cf-test::early-value))
""", work) == [":LOADED", "(:ALPHA T 7)"]
    (work / "forms.lisp").unlink()
    assert run("""(progn (load "forms.fasl") :loaded)
(list (cf-test::thing-1) (cf-test::early-value) (cf-test::operation-tag (asdf:make-operation 'asdf:compile-op)))
""", work) == [":LOADED", "(:ALPHA 7 :COMPILE)"]
