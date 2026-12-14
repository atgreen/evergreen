;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (special *effects*))
(defun visit (x y)
  (setf *effects* (+ (+ *effects* *effects*) x))
  (values (+ x y) 99))

(defun mapping ()
  (let* ((*effects* 0)
         (short (make-array 4 :fill-pointer 2 :initial-element 10))
         (v (map '(simple-vector 2) #'visit '(2 3 4) short)))
    (values (simple-vector-p v) (length v) (aref v 0) (aref v 1) *effects*
            (map nil 'visit '(1 2 3) short) *effects*
            (map 'list #'+ '(1 2 3) (vector 9 8))
            (map 'string #'identity "aλ😀")
            (map nil #'visit nil '(9)) *effects*)))

(defun copies ()
  (let* ((order 0)
         (s (concatenate 'string
              (progn (setf order 1) "a")
              (progn (setf order (+ order 2)) '(#\λ))
              (progn (setf order (+ order 4)) (vector #\😀))))
         (octets (concatenate '(vector (unsigned-byte 8) 3) '(0 255) (vector 17)))
         (list '(1 2))
         (v (coerce list 'simple-vector)))
    (values order s (aref octets 1) (aref octets 2)
            (typep octets '(vector (unsigned-byte 8)))
            (eq list (coerce list 'list)) (eq v (coerce v 'simple-vector))
            (eq s (coerce s 'string)) (eq octets (coerce octets 'vector))
            (coerce v 'list) (coerce '(#\a #\b) 'string)
            (funcall #'concatenate 'list '(1) nil (vector 2 3))
            (concatenate 'string) (length (concatenate 'vector)))))

(defun pressure ()
  (let ((s (make-string 20000 :initial-element #\λ)))
    (let ((joined (concatenate 'string s "😀" s)))
      (make-array 8192)
      (make-array 8192)
      (values (length joined) (char-code (char joined 0))
              (char-code (char joined 20000)) (char-code (char joined 40000))))))

(defun bad-size () (map '(string 3) #'identity "a"))
(defun bad-character () (concatenate 'string '(1)))
(defun bad-octet () (coerce '(256) '(vector (unsigned-byte 8))))

(defun capacity ()
  (let* ((a (make-array 4 :fill-pointer 2 :initial-element 7))
         (same (coerce a '(vector * 4)))
         (copy (coerce a '(vector t 2))))
    (values (eq same a) (eq copy a) (array-total-size same)
            (array-total-size copy) (aref copy 1))))
