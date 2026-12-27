# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Load independent native structure definitions in either order without SBCL."""
from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"


def check(forms, expected, error=""):
    proc = subprocess.run([egcl], input='(progn (setf *compile-verbose* nil) (values))\n' + forms, text=True, cwd=work,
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

    (work / "typed.lisp").write_text("""(defstruct parent (x 1 :type fixnum))
(defstruct (kid (:include parent (x 2 :type (integer 2 7)))) y)
""")
    check('(progn (compile-file "typed.lisp") :compiled)\n', [":COMPILED"])
    (work / "typed.lisp").unlink()
    for prefix in ["", "(defstruct unrelated z)\n"]:
        check(prefix + """(load "typed.fasl")
(defparameter *k* (make-kid))
(handler-case (setf (parent-x *k*) 12)
  (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
(parent-x *k*)
(let ((bad (list :bad)))
  (handler-case
      (handler-bind ((type-error (lambda (c) (declare (ignore c)) (egcl-ext:gc :full t))))
        (setf (parent-x *k*) bad))
    (type-error (c)
      (list (eq bad (type-error-datum c)) (type-error-expected-type c) (parent-x *k*)))))
(handler-case (make-kid :x 8)
  (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
(handler-case (parent-x 42)
  (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
(defstruct (locked (:include parent (x 3 :read-only t))) z)
(defparameter *l* (make-locked))
(handler-case (setf (parent-x *l*) 99)
  (type-error (c) (type-error-datum c)))
(parent-x *l*)
""", (["UNRELATED"] if prefix else []) +
              ["T", "*K*", "(12 (INTEGER 2 7))", "2",
               "(T (INTEGER 2 7) 2)", "(8 (INTEGER 2 7))",
               "(42 PARENT)", "LOCKED", "*L*", "99", "3"])

    (work / "base.lisp").write_text("""(defstruct base x)
(defun valid (x) (typep x 'base))
""")
    (work / "derived.lisp").write_text("(defstruct (derived (:include base)) y)\n")
    check("""(load (compile-file "base.lisp"))
(progn (compile-file "derived.lisp") :compiled)
""", ["T", ":COMPILED"])
    for source in work.glob("*.lisp"):
        source.unlink()
    check('(load "derived.fasl")\n', [], "Missing included structure BASE\n")
    check('(defstruct base different)\n(load "derived.fasl")\n', ["BASE"],
          "Incompatible included structure BASE\n")
    check("""(load "base.fasl")
(defparameter *pred* #'base-p)
(defparameter *read* #'base-x)
(defparameter *copy* #'copy-base)
(funcall *pred* 0)
(load "derived.fasl")
(defparameter *d* (make-derived :x 2 :y 3))
(list (funcall *pred* *d*) (funcall *read* *d*) (valid *d*))
(setf (base-x *d*) 4)
(list (derived-y (funcall *copy* *d*)) (derived-x *d*))
(defstruct (leaf (:include derived)) z)
(defparameter *l* (make-leaf :x 5 :y 6 :z 7))
(list (funcall *pred* *l*) (leaf-z (funcall *copy* *l*)) (funcall *read* *l*))
(setf (base-x *l*) 8)
(list (leaf-x *l*) (valid *l*) (valid 42) (base-p (make-base)))
""", ["T", "*PRED*", "*READ*", "*COPY*", "NIL", "T", "*D*", "(T 2 T)", "4",
      "(3 4)", "LEAF", "*L*", "(T 7 5)", "8", "(8 T NIL T)"])

print("Resident structures passed independent compilation, reverse load and reload.")
