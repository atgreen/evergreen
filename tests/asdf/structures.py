# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Load independent native structure definitions in either order without SBCL."""
from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"


def check(forms, expected, error=""):
    proc = subprocess.run([egcl], input=forms, text=True, cwd=work,
                          env=dict(PATH="/nonexistent", HOME=str(work)),
                          capture_output=True, check=True, timeout=60)
    assert proc.stderr == error and proc.stdout.splitlines() == expected, proc


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    for package, slots in [("py", "id"), ("java", "id (extra 5)")]:
        source = work / f"{package}.lisp"
        source.write_text(f"""(defpackage :{package} (:use :cl) (:shadow :typep :import))
(in-package :{package})
(defstruct object {slots})
(defun valid (x) (cl:typep x 'object))
""")
        check(f'(progn (compile-file "{source.name}") :compiled)\n', [":COMPILED"])
        source.unlink()

    for first, second in [("py", "java"), ("java", "py")]:
        check(f"""(load "{first}.fasl")
(load "{second}.fasl")
(defparameter *p* (py::make-object :id 42))
(defparameter *j* (java::make-object :id 9))
(list (py::object-p *p*) (py::valid *j*) (java::valid *j*) (java::object-p *p*))
(setf (py::object-id *p*) 7)
(load "{second}.fasl")
(list (py::object-id (py::copy-object *p*)) (java::object-id *j*) (java::object-extra *j*))
""", ["T", "T", "*P*", "*J*", "(T NIL T NIL)", "7", "T", "(7 9 5)"])

    check("""(defstruct point x)
(defparameter *p* (make-point :x 3))
(defstruct point x)
(defstruct point x y)
(point-x *p*)
""", ["POINT", "*P*", "POINT", "3"], "Incompatible structure layout POINT\n")

    check("""(defstruct (pair (:constructor pair (x y))) x (y 0 :type fixnum))
(pair-y (pair 1 2))
(typep (pair 0 1) 'pair)
(defstruct empty)
(empty-p (make-empty))
""", ["PAIR", "2", "T", "EMPTY", "T"])

    check("""(defstruct base x)
(defstruct (derived (:include base)) y)
(base-p (make-base))
""", ["BASE", "T"], "Resident structure inclusion is unavailable for DERIVED\n")

print("Resident structures passed independent compilation, reverse load and reload.")
