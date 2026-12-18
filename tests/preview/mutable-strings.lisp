;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let* ((n 5)
         (s (make-string n :initial-element (progn (setf n 2) #\λ)))
         (a (make-array n :element-type 'character :initial-element #\x))
         (current s))
    (setf (char current (progn (setf current a) 0)) #\a)
    (setf (schar s 1) #\b)
    (setf (aref s 3) #\😀)
    (setf (char s 4) #\c)
    (make-array 8192)
    (make-array 8192)
    (make-array 8192)
    (values (setf (char a 1) #\z) s a (simple-string-p s)
            (length (make-string 0)) (eq current a))))

(defun bad-element () (setf (aref (make-string 2) 1) 3))
(defun bad-init () (make-string 1 :initial-element 0))
(defun bad-target () (setf (char (vector #\x) 0) #\y))
(defun bad-index () (setf (schar (make-string 2) 2) #\z))
(defun literal () (setf (char "😀" 0) #\z))
(defun latin-literal () (setf (schar "a" 0) #\z))
(defun bmp-literal () (setf (aref "λ" 0) #\z))

;; Match the collections with only the image and path strings live.
(defun string-control ()
  (make-array 8192)
  (make-array 8192)
  (make-array 8192)
  nil)
