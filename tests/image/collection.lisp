;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Cross the large-image threshold even in a minimal compiler. Mix
;;; pointer-bearing objects with strings and unboxed bytes.
(defvar *data*
  (let ((v (make-array 70000)))
    (dotimes (i (length v) v)
      (setf (aref v i)
            (case (mod i 3)
              (0 (copy-seq "saved string"))
              (1 (make-array 9 :element-type '(unsigned-byte 8) :initial-element 13))
              (t (list i)))))))

;;; Keep newly allocated values live in several nested saved functions.
(defun hold-through-collection (n value)
  (let ((v (vector value (list n) (copy-seq "fresh"))))
    (if (zerop n)
        (egcl-ext:gc :full t)
        (hold-through-collection (1- n) v))
    (assert (and (eq value (aref v 0))
                 (equal (list n) (aref v 1))
                 (string= "fresh" (aref v 2))))))

(defun check-collection ()
  (hold-through-collection 12 (list "first"))
  (dotimes (i (length *data*))
    (let ((v (aref *data* i)))
      (case (mod i 3)
        (0 (assert (string= v "saved string")))
        (1 (assert (= (aref v 8) 13)))
        (t (assert (= (car v) i)))))
    (when (evenp i) (setf (aref *data* i) nil)))
  (hold-through-collection 12 (list "second"))
  (assert (string= (aref *data* 3) "saved string"))
  (assert (= (aref (aref *data* 1) 8) 13))
  (assert (= (car (aref *data* 5)) 5))
  (format t "SURVIVED~%"))
