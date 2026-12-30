;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

;; Exercise the same roles in both directions, including slot zero, zero
;; returned values, non-home descriptor data and an actual NIL immediate.
(defun check-operands (op args reads dst outputs imm &optional failure)
  (let ((contract (core-contract op)))
    (assert (null (decode-operands contract args 8 nil)))
    (assert (equal (list reads dst outputs imm failure)
                   (multiple-value-list (decode-operands contract args 8))))
    (assert (equal args (encode-operands contract reads dst outputs imm failure)))))

(check-operands :structure '(2 (:write 0 ((1))) 3 5) '(3 5) 2 nil '(:write 0 ((1))))
(check-operands :vector-call '(1 :set 2 4 0) '(2 4 0) 1 nil :set)
(check-operands :branch-real-ge '(1 2 label) '(1 2) nil nil 'label)
(check-operands :branch-real-ge '(1 2 label 0) '(1 2) nil nil 'label 0)
(check-operands :real-compare '(1 2 3 0) '(2 3) 1 nil 0 0)
(check-operands :function '(3 0) nil 3 nil 0)
(check-operands :invoke '(0 3 1 1) '(3 1 1) 0 nil nil)
(check-operands :save-invoke '(nil 1) '(1) nil nil nil)
(check-operands :invoke-packet '(2 0) '(0) nil nil '(2))
(check-operands :call '(0 3 7 1 1) '(7 1 1) 0 nil 3)
(check-operands :forward-call '(nil 0 2) '(2) nil nil 0)
(check-operands :peek-primary '(0) nil 0 nil nil)
(let ((peek (core-contract :peek-primary)))
  (assert (= 2 (packet-depth-after peek '(0) 2)))
  (assert (handler-case (progn (packet-depth-after peek '(0) 0) nil)
            (error () t))))
(check-operands :pop-value '(0 3) nil nil '(0 3) nil)
(check-operands :bind-values '(2 4 5) nil nil '(2 4 5) nil)
(check-operands :fixnum-test '(1 2 0 -1 17) '(2 0) 1 nil '(-1 17))
(check-operands :combine-values '(0 nil) nil nil nil '(0 nil))
(check-operands :return nil nil nil nil nil)

(dolist (case '((:copy 0) (:nil 0 1) (:return 8) (:call 0 -1)
                (:return 0 1 -1) (:copy 0 4294967295) (:nil nil)
                (:invoke 0 1 7 8) (:call 0 4294967296) (:bind-values 8)
                (:pop-value 0 0) (:bind-values 1 3 1) (:forward-call 1 2)
                (:combine-values 1 -1) (:svref 0 1) (:branch-real-ge 1 2 label -1)))
  (dolist (collect '(nil t))
    (assert (handler-case
                (progn (decode-operands (core-contract (car case)) (cdr case) 8 collect) nil)
              (error () t)))))

(let ((combine (core-contract :combine-values))
      (forward (core-contract :forward-call)))
  (assert (eq (core-safepoint forward '(nil 0)) :call))
  (assert (not (after-call-p forward (core-safepoint forward '(nil 0)))))
  (assert (not (core-safepoint combine '(2 nil))))
  (assert (after-call-p combine (core-safepoint combine '(2 0))))
  (assert (= 3 (packet-depth-after combine '(2 0) 4)))
  (assert (handler-case (progn (packet-depth-after combine '(2 0) 1) nil)
            (error () t))))

(in-package #:egcl.xc)
(let ((core (make-core-function :name 'probe :operations
                                '((1 :nil 0) (8 :push-catch 0 done) (9 :return 0)))))
  (assert (handler-case (progn (check-t2-support core) nil)
            (t2-decline (c)
              (and (= 8 (decline-site c)) (eq 'probe (decline-name c))
                   (eq :push-catch (decline-operation c))))))
  (setf (core-function-operations core) '((1 :unknown)))
  (assert (handler-case (progn (check-t2-support core) nil)
            (t2-decline () nil) (error () t))))

;; A candidate span alone proves nothing. Even with a large cost and
;; invariant arguments, a call needs its own proof from the front end.
(flet ((probe (op &optional calls)
         (let ((id 6))
           (reuse-loop-values
            `((1 :poll) (2 :label again) (3 :poll) ,op
              (5 :branch-nil 2 again) (6 :return 2))
            3 2 '((4 4 4 (2))) calls
            (lambda () (incf id)) (lambda (home) (list (incf id) :symbol home 0))))))
  (dolist (op '((4 :call 2 5 0 1) (4 :car 2 0) (4 :read-special 2 0)
                (4 :cons 2 0 1) (4 :invoke 2 0 1)))
    (assert (= 6 (length (probe op)))))
  (dolist (args '((0 1) (1 0)))
    (let ((ops (probe (list* 4 :call 2 5 args) '(4))))
      (assert (equal '(0 1) (loop for op in ops when (eq (second op) :fixnum-test)
                                  collect (fourth op))))))
  (let ((ops (probe '(4 :call 2 5 0 1) '(4))))
    (assert (< (position :branch-nil ops :key #'second)
               (position :call ops :key #'second)
               (position :fixnum-test ops :key #'second)))))
