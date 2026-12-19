;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with atomic-places.expected.
;;;
;;; ATOMIC-INCF, ATOMIC-DECF and CAS on DEFSTRUCT slots and SLOT-VALUE use
;;; the hardware compare-exchange (eg2-8n2): exact counts under contention,
;;; and no expansion takes the CAS lock.

(defpackage :atomic-place-tests (:use :cl))
(in-package :atomic-place-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defstruct counter (weight 1d0 :type double-float) (hits 0 :type fixnum) (misses 0))
(defclass meter () ((count :initform 0) (total :initform 0 :allocation :class)))

(defun locked-p (form) (and (search "WITH-MUTEX" (prin1-to-string (macroexpand form))) t))
(check "lock-free" (list (locked-p '(egcl-ext:atomic-incf (counter-hits c)))
                         (locked-p '(egcl-ext:atomic-decf (counter-misses c) 2))
                         (locked-p '(egcl-ext:cas (counter-hits c) 0 1))
                         (locked-p '(egcl-ext:cas (slot-value m 'count) 0 1))
                         (locked-p '(egcl-ext:cas (counter-weight c) 0d0 1d0))))

(defun hammer (n fn)
  (mapcar #'egcl-thread:join-thread
          (loop repeat n collect (egcl-thread:make-thread (lambda () (dotimes (i 20000) (funcall fn)) :done)))))

(check "structure" (let ((c (make-counter)))
                     (hammer 6 (lambda () (egcl-ext:atomic-incf (counter-hits c)) (egcl-ext:atomic-decf (counter-misses c) 2)))
                     (list (counter-hits c) (counter-misses c) (counter-weight c))))
(check "instance" (let ((m (make-instance 'meter)))
                    (hammer 6 (lambda () (egcl-ext:atomic-incf (slot-value m 'count)) (egcl-ext:atomic-incf (slot-value m 'total) 3)))
                    (list (slot-value m 'count) (slot-value (make-instance 'meter) 'total))))
(check "cas-loop" (let ((m (make-instance 'meter)))
                    (hammer 4 (lambda () (loop for old = (slot-value m 'count)
                                               until (eq old (egcl-ext:cas (slot-value m 'count) old (1+ old))))))
                    (slot-value m 'count)))
