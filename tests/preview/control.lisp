;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defmacro twice (x) `(+ ,x ,x))
(defun main (n)
  (let ((trail nil))
    (declare (special trail))
    (multiple-value-prog1
        (catch :finish (work n))
      (setf trail nil))))

(defun work (n)
  (declare (special trail))
  (dotimes (i n)
    (setf trail (cons (twice i) trail)))
  (unwind-protect
       (throw :finish (values :done trail n t (cons n 7)))
    (setf trail nil)))

;; A terminating mutual call graph without any special runtime treatment.
(defun left (x) (if x (right nil) :left))
(defun right (x) (if x (left nil) :right))

(defun escape-wide (a b c d e f g h i)
  (throw :done (values i g a)))

(defun catch-wide ()
  (let ((cleanup nil))
    (multiple-value-bind (i g a)
        (catch :done
          (unwind-protect (escape-wide 1 2 3 4 5 6 7 8 9)
            (setf cleanup :ran)))
      (values i g a cleanup))))
