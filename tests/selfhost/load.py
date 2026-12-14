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
  (let ((*read-eval* nil))
    (assert (handler-case (progn (load (make-string-input-stream "#.(record-answer :bad)")) nil)
              (error () t))))
  (assert (apply 'load "outer.lisp" '(:external-format :utf-8 :verbose t)))
  (assert (null *load-truename*))
  (assert (= 42 (funcall (find-symbol "CALL-DEFAULT" :load-test) 2)))
  (assert (null (find-package :load-before)))
  (assert (eq (find-package :load-after) (find-package :load-alias)))
  (assert (= 7 (funcall (fdefinition (find-symbol "OFFSET" :load-test)) 6)))
  (assert (eq *package* (find-package :cl-user)))
  (assert (load (make-string-input-stream "(record-answer :stream)")))
  *result*)
""")
    (root / "outer.lisp").write_text("""
(make-package :load-before :use nil)
(rename-package :load-before :load-after '(:load-alias))
(defpackage :load-test (:use :cl))
(in-package :load-test)
(defparameter *outer* *load-truename*)
(defvar *initial-offset* 40)
(defmethod read-default ((n integer) &key (delta *initial-offset*)) (+ n delta))
(defun call-default (n) (read-default n))
(defun offset (x) (+ 1 x))
(defclass counter () ((value :initform 0 :accessor counter-value)))
(defun (setf saved-value) (new counter) (setf (counter-value counter) new))
(let ((counter (make-instance 'counter)))
  (setf (saved-value counter) 7)
  (assert (= (counter-value counter) 7)))
(assert (= 7 (funcall (symbol-function 'offset) 6)))
(defun temporary () 1)
(fmakunbound 'temporary)
(assert (handler-case (progn (fdefinition 'temporary) nil) (undefined-function () t)))
(load "inner.lisp")
(assert (eq *outer* *load-truename*))
(assert (eq *package* (find-package :load-test)))
(cl-user::record-answer #.(offset 2))
""")
    (root / "inner.lisp").write_text("""
(assert (string= (pathname-name *load-truename*) "inner"))
(eval-when (:compile-toplevel) (error "unexpected compile-time action"))
(eval-when (:execute) (cl-user::record-answer (cl-user::twice #.(offset 20))))
(in-package :cl-user)
(record-answer "λ🌱")
""")
    result = subprocess.run([binary, "--cold-file", image, "driver.lisp"], cwd=root,
                            capture_output=True, text=True, timeout=240, env={"PATH": "/nonexistent"})
    expected = f"Loading {root.resolve()}/outer.lisp\n"
    expected += f"Loading {root.resolve()}/inner.lisp\n"
    assert (result.returncode, result.stdout, result.stderr) == (0, expected + '(:STREAM 3 "λ🌱" 42)\n', ""), result
print("Native LOAD shares functions, macros and specials and restores nested bindings.")
