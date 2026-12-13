"""Exercise the resident compiler with no host tools or compiler sources."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root / "driver.lisp").write_text("""
(defvar *result* nil)
(defun record-answer (x) (push x *result*))
(defmacro twice (x) (list '+ x x))
(defun main ()
  (assert (null (load "missing.lisp" :if-does-not-exist nil)))
  (assert (apply 'load "outer.lisp" '(:external-format :utf-8)))
  (assert (null *load-truename*))
  (assert (eq *package* (find-package :cl-user)))
  (assert (load (make-string-input-stream "(record-answer :stream)")))
  *result*)
""")
    (root / "outer.lisp").write_text("""
(defpackage :load-test (:use :cl))
(in-package :load-test)
(defparameter *outer* *load-truename*)
(defun offset (x) (+ 1 x))
(load "inner.lisp")
(assert (eq *outer* *load-truename*))
(assert (eq *package* (find-package :load-test)))
(cl-user::record-answer (offset 2))
""")
    (root / "inner.lisp").write_text("""
(assert (string= (pathname-name *load-truename*) "inner"))
(eval-when (:compile-toplevel) (error "unexpected compile-time action"))
(eval-when (:execute) (cl-user::record-answer (cl-user::twice (offset 20))))
(in-package :cl-user)
(record-answer "λ🌱")
""")
    result = subprocess.run([binary, "--cold-file", image, "driver.lisp"], cwd=root,
                            capture_output=True, text=True, timeout=240, env={"PATH": "/nonexistent"})
    assert (result.returncode, result.stdout, result.stderr) == (0, '(:STREAM 3 "λ🌱" 42)\n', ""), result
print("Native LOAD shares functions, macros and specials and restores nested bindings.")
