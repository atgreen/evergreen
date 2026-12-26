;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; EGCL-THREAD:BARRIER, as SB-THREAD:BARRIER: each kind runs, then its
;;; forms, whose values it returns, and an unknown kind is an error when
;;; the form is expanded. Writers publish a value then a flag behind a
;;; :WRITE barrier, and readers that see the flag behind a :READ barrier
;;; must see the value. x86-64 keeps stores in order anyway, so there the
;;; message passing checks the compiler; arm64 and ppc64le need the fence.

(print (list (egcl-thread:barrier (:compiler))
             (egcl-thread:barrier (:read) 1)
             (multiple-value-list (egcl-thread:barrier (:write) (values 2 3)))
             (egcl-thread:barrier (:memory) :memory)
             (egcl-thread:barrier (:data-dependency) (list 4))))
(print (handler-case (progn (eval '(egcl-thread:barrier (:bogus))) :accepted)
         (error () :rejected)))
(print (handler-case (progn (eval '(egcl-thread:barrier (memory))) :accepted)
         (error () :rejected)))

(defconstant +slots+ 20000)
(defun publish (data flags)
  (dotimes (i +slots+)
    (setf (svref data i) (* 3 i))
    (egcl-thread:barrier (:write))
    (setf (svref flags i) t)))
(defun consume (data flags)
  (let ((bad 0))
    (dotimes (i +slots+ bad)
      (loop until (egcl-thread:barrier (:read) (svref flags i))
            do (egcl-thread:thread-yield))
      (egcl-thread:barrier (:read))
      (unless (eql (svref data i) (* 3 i)) (incf bad)))))
(compile 'publish)
(compile 'consume)
(print (loop repeat 3
             collect (let* ((data (make-array +slots+ :initial-element nil))
                            (flags (make-array +slots+ :initial-element nil))
                            (readers (loop repeat 3 collect
                                       (egcl-thread:make-thread (lambda () (consume data flags)))))
                            (writer (egcl-thread:make-thread (lambda () (publish data flags)))))
                       (egcl-thread:join-thread writer)
                       (mapcar #'egcl-thread:join-thread readers))))
(terpri)
