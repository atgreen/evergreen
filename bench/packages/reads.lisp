;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Time only the scan. CATCH creates unrelated dynamic records.
(in-package :cl-user)

(defun read-values (names count)
  (let ((sum 0))
    (dotimes (i count sum)
      (dolist (name names)
        (incf sum (symbol-value name))))))

(defun read-at-depth (depth names count value)
  (if (plusp depth)
      (catch depth (read-at-depth (1- depth) names count value))
      (let ((start (get-internal-real-time))
            (actual (read-values names count)))
        (let ((elapsed (- (get-internal-real-time) start)))
          (unless (= actual (* value count (length names)))
            (error "Wrong binding"))
          (values elapsed internal-time-units-per-second)))))

(defun sample-reads (n count depth)
  (let ((names nil) (vals nil))
    (dotimes (i n)
      (let ((s (make-symbol "VAR")))
        (set s 1)
        (push s names)
        (push 2 vals)))
    (dotimes (i 5)
      (dolist (value '(1 2))
        (multiple-value-bind (ticks hz)
            (if (= value 1)
                (read-at-depth depth names count value)
                (progv names vals (read-at-depth depth names count value)))
          (format t "~&COST ~D ~D ~D ~D ~D ~D~%" value depth n count ticks hz))))
    (unless (= n (read-values names 1)) (error "Wrong restored value"))))

(sample-reads 1 500000 0)
(sample-reads 16 31250 0)
(sample-reads 16 31250 64)
(write-line "READS-PASSED")
