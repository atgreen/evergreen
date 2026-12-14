;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Portable semantic oracle. Run in a fresh image. Keep these calls visible.
(in-package #:cl-user)
(defvar *abi-scope* :outer)
(defvar *abi-log* nil)
(define-condition abi-request (error)
  ((payload :initarg :payload :reader abi-payload)))

(declaim (notinline abi-produce abi-forward abi-invoke abi-request-value
                    abi-signal abi-clean abi-wide))
(defun abi-produce (n)
  (values-list (loop for i below n collect i)))
(defun abi-forward (n) (abi-produce n))
(defun abi-invoke (fn &rest args) (apply fn args))
;;; Deliberately combine optional and keyword binding across the register boundary.
(defun abi-wide (a b c d e f g &optional (h :absent supplied) &key k)
  (values a b c d e f g h supplied k))
(defun abi-clean ()
  (push (list :cleanup *abi-scope*) *abi-log*)
  (abi-produce 12))
(defun abi-signal (payload)
  (let ((*abi-scope* :inner))
    (unwind-protect (error 'abi-request :payload payload)
      (abi-clean))))
(defun abi-request-value (payload)
  (restart-case (abi-signal payload)
    (supply (x)
      (push (list :restart *abi-scope*) *abi-log*)
      (values x :resumed))))

(defun abi-check ()
  (dolist (n '(0 1 2 3 4 5 8 20))
    (let ((want (loop for i below n collect i)))
      (assert (eql (abi-forward n) (first want)))
      (assert (equal want (multiple-value-list (abi-forward n))))
      (assert (equal want (multiple-value-call #'list (abi-forward n))))
      (assert (equal want (multiple-value-list
                            (multiple-value-prog1 (abi-forward n)
                              (abi-produce 13)))))
      (assert (equal want (multiple-value-list
                            (catch 'done
                              (unwind-protect (throw 'done (abi-forward n))
                                (abi-produce 13))))))))
  (assert (equal '(1 2 3 4 5 6 7 :absent nil nil)
                 (multiple-value-list (abi-wide 1 2 3 4 5 6 7))))
  (assert (equal '(1 2 3 4 5 6 7 nil t 9)
                 (multiple-value-list
                   (abi-invoke #'abi-wide 1 2 3 4 5 6 7 nil :k 9))))
  (let ((*abi-log* nil) (token (list :live)))
    (assert (equal (list token :resumed)
                   (multiple-value-list
                     (handler-bind
                         ((abi-request
                            (lambda (c)
                              (assert (eq token (abi-payload c)))
                              (push (list :handler *abi-scope*) *abi-log*)
                              (invoke-restart (find-restart 'supply c) token))))
                       (abi-request-value token)))))
    (assert (equal (reverse *abi-log*)
                   '((:handler :inner) (:cleanup :inner) (:restart :outer))))
    (assert (eq :outer *abi-scope*)))
  (let ((*abi-log* nil))
    (assert (eq :caught
                (handler-case (abi-signal 42)
                  (abi-request (c)
                    (assert (= 42 (abi-payload c)))
                    (assert (eq :outer *abi-scope*))
                    (assert (equal '((:cleanup :inner)) *abi-log*))
                    :caught)))))
  (assert (equal '(7 8)
                 (multiple-value-list
                   (block out
                     (abi-invoke (lambda () (return-from out (values 7 8))))))))
  (let ((x 0))
    (tagbody
       (unwind-protect (abi-invoke (lambda () (go end))) (incf x))
       (error "GO fell through")
     end)
    (assert (= x 1)))
  (assert (eq :new (catch 'out
                     (unwind-protect (throw 'out :old) (throw 'out :new)))))
  (format t "ABI oracle passed.~%"))

(defun abi-check-conditions ()
  ;; During a handler invocation, its entire cluster is hidden.
  (let ((events nil))
    (handler-bind ((abi-request (lambda (c) (push (abi-payload c) events))))
      (handler-bind
          ((abi-request (lambda (c)
                          (assert (eq :first (abi-payload c)))
                          (push :inner events)
                          (signal 'abi-request :payload :nested)))
           (abi-request (lambda (c)
                          (assert (eq :first (abi-payload c)))
                          (push :second events))))
        (assert (null (signal 'abi-request :payload :first)))))
    (assert (equal '(:inner :nested :second :first) (reverse events))))
  (let ((a (make-condition 'abi-request :payload 1))
        (b (make-condition 'abi-request :payload 2)))
    (restart-bind ((offer (lambda (x) (values x :in-place))
                          :interactive-function (lambda () (list 42))))
      (let ((r (find-restart 'offer)))
        (with-condition-restarts a (list r)
          (assert (eq r (find-restart 'offer a)))
          (assert (null (find-restart 'offer b)))
          (assert (equal '(42 :in-place)
                         (multiple-value-list
                           (invoke-restart-interactively r))))))))
  (assert (equal '(3 2 1)
                 (multiple-value-list
                   (handler-case (abi-produce 3)
                     (:no-error (a b c) (values (1+ c) (1+ b) (1+ a)))))))
  (handler-bind ((warning #'muffle-warning)) (warn "Expected warning"))
  (handler-bind ((simple-error #'continue)) (cerror "Continue" "Expected error"))
  (let ((x (abi-invoke #'identity :wrong)))
    (handler-bind ((type-error (lambda (c) (store-value 42 c))))
      (check-type x integer))
    (assert (eql 42 x)))
  (let ((token (list :preserve)))
    (assert (equal (list token 2 3 4 5)
                   (multiple-value-list
                     (catch 'outer
                       (unwind-protect
                            (throw 'outer (values token 2 3 4 5))
                         (catch 'inner (throw 'inner (abi-produce 12))))))))))

(abi-check-conditions)
(abi-check)
