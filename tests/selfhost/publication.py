# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Publish DEFUN into prelinked, unbound and freshly interned names."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root / "driver.lisp").write_text("""
(defun old (x) (+ x 1))
(defun direct (x) (old x))
(defun forward (x) (late x))
(defun main ()
  (let ((prior (symbol-function 'old)))
    (load "first.lisp")
    (let* ((name (find-symbol "ANSWER" :publication))
           (saved (fdefinition name)))
      (assert (= 2 (funcall prior 1)))
      (assert (= 11 (direct 1)))
      (assert (= 12 (forward 2)))
      (assert (= 42 (funcall name)))
      (assert (= 42 (funcall (symbol-function name))))
      (assert (= 7 (funcall (fdefinition (list 'setf name)) 5 2)))
      (fmakunbound 'old)
      (assert (handler-case (progn (direct 0) nil) (undefined-function () t)))
      (assert (handler-case (progn (forward 0) nil) (undefined-function () t)))
      (fmakunbound name)
      (assert (handler-case (progn (fdefinition name) nil) (undefined-function () t)))
      (load "second.lisp")
      (values (funcall saved) (funcall name) (direct 1) (forward 2)
              (funcall (fdefinition (list 'setf name)) 5 2)))))
""")
    (root / "first.lisp").write_text("""
(defun old (x) (+ x 10))
(defun late (x) (old x))
(defpackage :publication (:use :cl) (:export :answer))
(in-package :publication)
(defun answer () 42)
(defun (setf answer) (x y) (+ x y))
""")
    (root / "second.lisp").write_text("""
(defun old (x) (+ x 100))
(in-package :publication)
(defun answer () 43)
(defun (setf answer) (x y) (- x y))
""")
    result = subprocess.run([binary, "--cold-file", image, "driver.lisp"], cwd=root,
                            capture_output=True, text=True, timeout=300, env={"PATH": "/nonexistent"})
    assert (result.returncode, result.stdout, result.stderr) == (0, "42\n43\n101\n102\n3\n", ""), result
print("Resident publication, redefinition, saved bodies and SETF passed.")
