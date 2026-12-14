;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun read-one (w text)
  (with-input-from-string (s text) (egcl.xc:read-target w s)))

(defun check-evaluation (w)
  (let ((calls nil))
    (setf (egcl.xc:world-evaluator w) (lambda (form) (push :eval calls) (1+ form)))
    (let ((unready (handler-case (read-one w "#.1") (error () :disabled))))
      (setf (egcl.xc::world-literal-validator w)
            (lambda (world value)
              (push :validate calls)
              (unless (and (eq w world) (eq value 42)) (error "Rejected literal"))))
      (list unready
            (let ((*read-eval* nil))
              (handler-case (read-one w "#.1") (error () :disabled)))
            (read-one w "#.41")
            (handler-case (read-one w "#.0") (error () :rejected))
            calls))))

;; The host and target allocate distinct bootstrap packages. Compare
;; every cons, spelling, integer and string without printing package IDs.
(defun normalize-core (x)
  (cond ((null x) nil)
        ((consp x) (cons (normalize-core (car x)) (normalize-core (cdr x))))
        ((symbolp x) (list (if (keywordp x) :keyword :symbol) (symbol-name x)))
        (t x)))

(defun read-core (w)
  (with-input-from-string (s (egcl.xc::core-source))
    (loop for form = (egcl.xc:read-target w s nil :eof)
          until (eq form :eof) collect (normalize-core form))))

(defun main ()
  (let ((w (egcl.xc::%world)))
    (setf (egcl.xc::world-cl-package w)
          (egcl.xc:define-package w "CL"))
    (egcl.xc:define-package w "USER")
    (egcl.xc:select-package w "USER")
    (setf (egcl.xc::world-keyword-package w) (find-package :keyword)
          (gethash "KEYWORD" (egcl.xc::world-packages w)) (egcl.xc::world-keyword-package w))
    (assert (eq :reader-hit (read-one w ":reader-hit")))
    (assert (eq :reader-hit (gethash "READER-HIT" (egcl.xc::world-keywords w))))
    (with-input-from-string (s "; comment
#|a #|#.9|# b|# (1 2 . 3 #||#) #(4 #16rff) #1=(8 . #1#)")
      (let* ((pair (egcl.xc:read-target w s))
             (v (egcl.xc:read-target w s))
             (cycle (egcl.xc:read-target w s)))
        (values pair (aref v 1) (eq cycle (cdr cycle))
                (egcl.xc:read-target w s nil :end)
                (read-one w "(#+(:or :missing #|;|# :egcl) 1 #-egcl #.9 #+(:and :egcl (:not :missing)) 2)")
                (read-one w "`(1 ,2 ,@3)")
                (let ((form (read-one w "(#2=(9) #2#)")))
                  (eq (first form) (second form)))
                (handler-case (read-one w "(1 . 2 3)") (error () :malformed))
                (read-core w)
                (check-evaluation w))))))
