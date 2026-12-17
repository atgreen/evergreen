;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; GitHub #798, #796 and #669: argument and type errors that must be
;;; signalled, and structures under *PRINT-LEVEL* and *PRINT-LENGTH*.
(defun issue-probe (thunk)
  (handler-case (progn (funcall thunk) :no-error)
    (program-error () :program-error)
    (type-error (e) (list :type-error (type-error-datum e)))
    (error (e) (list :other-error (type-of e)))))
;; #798: too many arguments to a standard function, in a closure that a
;; handler one frame up calls.
(list (issue-probe (lambda () (car '(1) 2)))
      (issue-probe (lambda () (car '(1) 2) nil))
      (let ((x (list 1))) (issue-probe (lambda () (car x 2))))
      (issue-probe (lambda () (with-output-to-string (s) (prin1 nil s nil))))
      (issue-probe (lambda () (with-output-to-string (s) (print nil s nil)))))
;; #669: the array accessors name a non-array.
(mapcar #'issue-probe
        (list (lambda () (array-rank 10)) (lambda () (array-element-type 10))
              (lambda () (adjustable-array-p 10)) (lambda () (array-dimensions 10))
              (lambda () (array-dimension 10 0)) (lambda () (array-has-fill-pointer-p 10))))
(upgraded-array-element-type nil)
;; #796: structures at the print level and length. SBCL ignores
;; *PRINT-LEVEL* for structures; the ANSI tests and the issue expect #.
(progn (defstruct issue-len-struct foo bar) t)
(list (write-to-string (make-issue-len-struct :foo 1 :bar 2) :length 0 :pretty nil)
      (write-to-string (make-issue-len-struct :foo 1 :bar 2) :length 1 :pretty nil)
      (write-to-string (make-issue-len-struct :foo 1 :bar 2) :pretty nil))
