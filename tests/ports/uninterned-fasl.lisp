;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; An uninterned symbol is one object across the top-level forms of a
;;; compiled file (CLHS 3.2.4.4, GitHub #1832). misc-extensions' GMAP,
;;; and so fset, names functions with GENSYM, defines them with DEFUN and
;;; stores the symbol for a later FUNCALL. Two uninterned symbols with
;;; one name stay two. tests/ports/run.sh expects UNINTERNED-FASL-PASS.

(defpackage :uninterned-fasl-test (:use :cl))
(in-package :uninterned-fasl-test)

(defvar *source* "target/uninterned-fasl-source.lisp")
(defvar *fasl* "target/uninterned-fasl-source.fasl")
(with-open-file (out *source* :direction :output :if-exists :supersede
                              :external-format :utf-8)
  (write-string "(defpackage :uf-probe (:use :cl))
(in-package :uf-probe)
(defmacro m ()
  (let ((s (gensym \"S-\")))
    `(progn (defun ,s () 42)
            (defparameter *f* ',s))))
(m)
(defmacro def-thing (name)
  (let ((fn (gensym \"EXP-\")))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (defun ,fn () ',name)
       (setf (get ',name 'exp) ',fn))))
(def-thing foo)
(def-thing bar)
(defun use (name) (funcall (get name 'exp)))
(defmacro twins ()
  (let ((a (make-symbol \"TWIN\")) (b (make-symbol \"TWIN\")))
    `(progn (defun ,a () :a) (defun ,b () :b) (defparameter *twins* (list ',a ',b)))))
(twins)
(defmacro wide ()
  (let ((s (make-symbol \"λ-WIDE\")))
    `(progn (defun ,s () :wide) (defparameter *wide* ',s))))
(wide)
(defmacro writer ()
  (let ((s (gensym \"PLACE-\")))
    `(progn (defvar *cell* nil)
            (defun (setf ,s) (v) (setf *cell* v))
            (defparameter *writer* ',s))))
(writer)
(defmacro many (n)
  `(progn ,@(loop repeat n
                  collect (let ((s (gensym \"M-\")))
                            `(progn (defun ,s () ,n) (push ',s *many*))))))
(defvar *many* nil)
(many 12)
(defmacro patterned ()
  ;; Same-sized consecutive actions, each a new interned name returning a
  ;; new uninterned literal, take the loader's repeated-shape path.
  (let ((syms (loop for i from 10 below 22 collect (gensym \"P-\"))))
    `(progn ,@(loop for s in syms for i from 10
                    collect `(defun ,(intern (format nil \"PAT~D\" i)) () ',s))
            (defparameter *patterned* '(,@syms)))))
(patterned)
" out))

(let ((fasl (compile-file *source* :output-file (merge-pathnames *fasl*))))
  (assert fasl)
  (assert (load fasl)))

(in-package :uf-probe)
(assert (fboundp *f*))
(assert (= 42 (funcall *f*)))
(assert (null (symbol-package *f*)))
(assert (eq 'foo (use 'foo)))
(assert (eq 'bar (use 'bar)))
(assert (not (eq (get 'foo 'exp) (get 'bar 'exp))))
(assert (not (eq (first *twins*) (second *twins*))))
(assert (equal '(:a :b) (mapcar #'funcall *twins*)))
(assert (eq :wide (funcall *wide*)))
(funcall (fdefinition (list 'setf *writer*)) 7)
(assert (eql 7 *cell*))
(assert (= 12 (length (remove-duplicates *many*))))
(assert (every (lambda (s) (eql 12 (funcall s))) *many*))
(assert (= 12 (length (remove-duplicates *patterned*))))
(assert (loop for s in *patterned* for i from 10
              always (eq s (funcall (intern (format nil "PAT~D" i) :uf-probe)))))
(format t "UNINTERNED-FASL-PASS~%")
