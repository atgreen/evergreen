;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun describe-number (x)
  (format nil "n=~d" x))

(defun main (n)
  (let ((text ""))
    (dotimes (i n text)
      (setf text (funcall #'format nil "λ~~ ~A ~S ~a" (describe-number i) "ok" :done)))))

(defun dynamic (n)
  (let ((text "") (control "n=~D"))
    (dotimes (i n text)
      (setf text (format nil control i)))))

(defun ordered (x)
  (let ((result (format nil "~D ~D ~D" x (setf x (+ x 1)) x (setf x (+ x 1)))))
    (format nil "~A ~D" result x)))

(defun optional-fields (x)
  (let ((control "~@[~A~@[+~D~]~]~A"))
    (values (format nil "~@[~A~@[+~D~]~]~A" nil x)
            (format nil control x nil "!")
            (format nil control x x "!")
            (format nil "~@[~]~A" x))))

(defun generic (x)
  (declare (notinline format))
  (format nil "~D" x))

(defun iteration (x)
  (let ((control "~{~{~D~^,~}~^/~}~A")
        (rows '((1 20) (3))))
    (values (format nil "~{~{~D~^,~}~^/~}~A" rows "!")
            (format nil control rows "!")
            (format nil "~{~@[~A~]~^,~}" '(nil 20 nil))
            (format nil "~{~D~^,~}~A" nil x))))

(defun fixed (x)
  (format nil "~F/~f" x -2.5d0))
