;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Portable behavior for forced OSR and deoptimization runs.
(in-package #:cl-user)
(defvar *tier-scope* :outside)
(declaim (notinline tier-step))

(defun tier-step (i change record)
  (funcall record i)
  (values (if (= i change) 1/2 1) i :a :b :c))

(defun tier-loop (n change)
  (let ((events nil) (sum 0) (cleanups 0) (signals 0)
        (*tier-scope* :inside))
    (flet ((record (i) (push i events)))
      (multiple-value-prog1
          (unwind-protect
               (restart-case
                   (handler-bind
                       ((simple-condition
                          (lambda (c)
                            (assert (eq *tier-scope* :inside))
                            (incf signals)
                            (invoke-restart (find-restart 'finish-loop c)))))
                     (dotimes (i n)
                       (setf sum
                             (+ sum
                                (multiple-value-bind (x j a b c)
                                    (tier-step i change #'record)
                                  (assert (= i j))
                                  (assert (equal (list a b c) '(:a :b :c)))
                                  x))))
                     (signal 'simple-condition :format-control "done")
                     (error "Lost restart"))
                 (finish-loop () (values sum events signals :a :b)))
            (incf cleanups))
        (assert (= cleanups 1))))))

(dolist (change '(-1 0 20000 39999))
  (multiple-value-bind (sum events signals a b) (tier-loop 40000 change)
    (assert (= sum (if (minusp change) 40000 79999/2)))
    (assert (equal events (loop for i downfrom 39999 to 0 collect i)))
    (assert (= signals 1))
    (assert (and (eq a :a) (eq b :b)))
    (assert (eq *tier-scope* :outside))))
(format t "Tiering reference passed.~%")
