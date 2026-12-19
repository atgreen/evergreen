#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# SAVE-LISP-AND-DIE from the ASDF REPL after loading code at run time
# (what asdf:make of a program does): closures, redefinitions, SETF
# functions, generic functions, structures, threads and a restored
# working directory, run from another directory, over an existing file.
set -uo pipefail
cd "$(dirname "$0")/../.."
egcl=$(realpath "${EGCL:-target/release/egcl}")
work=$(mktemp -d "${TMPDIR:-target}/egcl-image.XXXXXX")
trap 'rm -rf "$work"' EXIT
cat > "$work/app.lisp" <<'LISP'
(defpackage :app (:use :cl))
(in-package :app)
(let ((n 10)) (defun counter () (incf n)))
(defun twice (f x) (funcall f (funcall f x)))
(defun add1 (x) (+ x 1))
(defun add1 (x) (+ x 100))
(defvar *cell* (list 0))
(defun cell () (car *cell*))
(defun (setf cell) (v) (setf (car *cell*) v))
(defgeneric area (s))
(defstruct sq side)
(defmethod area ((s sq)) (* (sq-side s) (sq-side s)))
(defmethod area ((s number)) (* s 2))
(defun main ()
  (setf (cell) 7)
  (format t "~A ~A ~A ~A ~A ~A ~A~%" (counter) (counter) (twice #'add1 1) (cell)
          (list (area (make-sq :side 3)) (area 5))
          (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (restart-case (twice #'add1 2) (r () 0)))))
          (equal (namestring *default-pathname-defaults*) (namestring (uiop:getcwd)))))
LISP
touch "$work/app"
(cd "$work" && "$egcl" --no-init --eval '(load (compile-file "app.lisp"))' \
   --eval '(egcl-ext:save-lisp-and-die "app" :executable t :application t :toplevel (function app::main))' >/dev/null 2>&1)
mkdir -p "$work/elsewhere"
actual=$(cd "$work/elsewhere" && ../app 2>&1)
expected="11 12 201 7 (9 10) 202 T"
if [[ "$actual" == "$expected" ]]; then
    echo "PASS saved image after run-time loading"
else
    echo "FAIL saved image: expected '$expected', got '$actual'"
    exit 1
fi
