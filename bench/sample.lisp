;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)
(defun ns (&optional (clock sb-unix:clock-monotonic))
  (multiple-value-bind (s n) (sb-unix:clock-gettime clock)
    (+ (* s 1000000000) n)))

(defun sync-reader ()
  (finish-output)
  (read-line))

(defun sample (fn n expected)
  (let ((first (ns)))
    (assert (= expected (funcall fn)))
    (setf first (- (ns) first))
    (write-line "READY")
    (sync-reader)
    (let* ((bytes (sb-ext:get-bytes-consed)) (cpu (ns 2))
           (start (ns)) (sum 0) (runs 0))
      (loop do (incf sum (funcall fn)) (incf runs)
               (let ((elapsed (- (ns) start)))
                 (when (>= elapsed 200000000)
                   (let ((time (- (ns 2) cpu))
                         (used (- (sb-ext:get-bytes-consed) bytes)))
                     (assert (= sum (* expected runs)))
                     (format t "RESULT ~D ~D ~D ~D ~D NA NA 0 ~D~%"
                             (* n runs) sum elapsed time used first)
                     (return))))))
    (sync-reader)))
