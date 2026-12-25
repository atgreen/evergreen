# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check phase-local pathnames for a symlinked Lisp file."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as directory:
    actual = Path(directory) / "real λ.lisp"
    alias = actual.with_name("via-link.lisp")
    alias.symlink_to(actual.name)
    subdir = actual.parent / "nested"
    subdir.mkdir()
    (subdir / "alias").symlink_to(actual)
    (subdir / "dangling").symlink_to("absent")
    special = subdir / "λ*?[\\end.txt"
    special.write_text("literal wildcard characters")
    (subdir / "special").symlink_to(special.name)
    actual.write_text(f"""
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun paths ()
    (list (and *compile-file-pathname* (namestring *compile-file-pathname*))
          (and *compile-file-truename* (namestring *compile-file-truename*))
          (and *load-pathname* (namestring *load-pathname*))
          (and *load-truename* (namestring *load-truename*)))))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun resolved ()
    (let ((*default-pathname-defaults* (truename "nested")))
      (let* ((plain (truename "alias")) (copy (namestring plain))
             (quoted (truename "special")))
        (setf (char copy 0) #\\X)
        (assert (not (string= copy (namestring plain))))
        (assert (probe-file plain))
        (assert (= (file-write-date (namestring plain)) 3908988800))
        (assert (= (file-write-date "{subdir}/alias") 3908988800))
        (assert (= (file-write-date quoted) (file-write-date (namestring quoted))))
        (assert (handler-case (file-write-date "{subdir}/*.lisp")
                  (file-error () t)))
        (assert (not (wild-pathname-p quoted)))
        (assert (string= (namestring quoted) (namestring (truename (namestring quoted))))))
      (list (namestring *default-pathname-defaults*)
            (namestring (truename (pathname "alias")))
            (namestring (probe-file "alias"))
            (namestring (probe-file "dangling"))
            (file-write-date "alias")
            (probe-file "absent")
            (handler-case (truename "absent") (file-error () :missing))
            (handler-case (probe-file "*.lisp") (file-error () :wild))))))
(defmacro compiled () (list 'quote (paths)))
(defmacro compiled-paths () (list 'quote (resolved)))
(defparameter *loaded* (with-standard-io-syntax (paths)))
(defun main (n)
  (let* ((s (copy-seq "/alpha/beta/a.lisp")) (p (pathname s))
         (q (make-pathname :defaults p :type "fasl")) (d (pathname-directory q)))
    (setf (char s 2) #\\X (second d) "changed")
    (assert (equal (pathname-directory p) '(:absolute "alpha" "beta")))
    (assert (equal (pathname-directory q) (pathname-directory p)))
    (assert (string= (namestring q) "/alpha/beta/a.fasl")))
  (assert (handler-case (file-write-date "{subdir}/missing")
            (file-error (c) (pathnamep (file-error-pathname c)))))
  (values (compiled) *loaded* (paths) n (compiled-paths) (resolved)))
""")
    os.utime(actual, (1700000000, 1700000000))
    expected = (f'("{alias}" "{actual}" NIL NIL)\n'
                f'(NIL NIL "{alias}" "{actual}")\n(NIL NIL NIL NIL)\n42\n')
    expected += f'("{subdir}/" "{actual}" "{actual}" "{subdir}/dangling" 3908988800 NIL :MISSING :WILD)\n' * 2
    for mode, env in [(["--script"], None), (["--cold-file", image], {"PATH": "/nonexistent"})]:
        result = subprocess.run([binary, *mode, alias.name, "42"], cwd=directory,
                                capture_output=True, text=True, timeout=90, env=env)
        assert (result.returncode, result.stdout, result.stderr) == (0, expected, ""), result
print("Compilation and loading preserve pathnames and truenames in both drivers.")
