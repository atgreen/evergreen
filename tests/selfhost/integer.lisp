;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defmacro folded-integer ()
  (parse-integer "-101" :radix 2))

(defun read-token (w text &optional radix)
  (let ((egcl.xc::*suppress* nil) (egcl.xc::*feature-expression* nil))
    (with-input-from-string (stream text)
      (egcl.xc::token w stream nil radix))))

(defun tokens ()
  (let ((w (egcl.xc::%world)))
    (setf (egcl.xc::world-cl-package w)
          (egcl.xc:define-package w "CL"))
    (egcl.xc:define-package w "USER" :exports '("TEST"))
    (egcl.xc:select-package w "USER")
    (list (read-token w "-123 ") (read-token w "+41") (read-token w "-aF" 16)
          (symbol-name (read-token w "|12|"))
          (symbol-name (read-token w "a|bc|λ"))
          (eq (read-token w "test") (read-token w "user:test"))
          (symbol-name (read-token w "user::foo")))))

(defun main ()
  (values (tokens)
          (let ((seen nil))
            (list (every (lambda (x y) (push x seen) (eq x y)) '(1 2 3) #(1 9 3)) seen
                  (every #'eql '(1 2) #(1)) (every #'digit-char-p "")))
          (subseq '(0 1 2 3) 1 3)
          (folded-integer)
          (mapcar #'digit-char-p '(#\0 #\7 #\a #\Ω))
          (digit-char-p #\z 36) (digit-char-p #\A 10)
          (multiple-value-list (parse-integer " x -Ff  !" :start 2 :end 8 :radix 16))
          (multiple-value-list (parse-integer " +12 3" :junk-allowed t))
          (multiple-value-list (parse-integer "  -a" :junk-allowed t))
          (parse-integer "-4611686018427387904")
          (parse-integer "4611686018427387903")
          (handler-case (parse-integer "5?") (parse-error () :bad))
          (handler-case (parse-integer "  ") (parse-error () :empty))))
