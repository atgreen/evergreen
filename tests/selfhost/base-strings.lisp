;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL's byte strings cover all of Latin-1, including non-ASCII codes.
(defmacro check-wide-error (form)
  `(assert (handler-case (progn ,form nil) (type-error () t))))

(let ((s (make-string 256 :element-type 'base-char)))
  (dotimes (i 256)
    (assert (typep (code-char i) 'base-char))
    (setf (schar s i) (code-char i)))
  (dotimes (i 256) (assert (= i (char-code (aref s i)))))
  (let ((wide (code-char 256))
        (copy (coerce s '(vector character))))
    (assert (typep wide 'extended-char))
    (assert (equal s copy))
    (assert (= (sxhash s) (sxhash copy)))
    (check-wide-error (setf (char s 0) wide))
    (check-wide-error (setf (schar s 1) wide))
    (check-wide-error (setf (aref s 2) wide))
    (assert (equal s copy))
    (setf (char copy 0) wide)
    (check-wide-error (coerce copy 'base-string))))

(let ((s (make-array 1 :element-type 'base-char :adjustable t :fill-pointer 0)))
  (dotimes (i 65) (vector-push-extend #\ÿ s))
  (adjust-array s 128)
  (assert (typep s 'base-string))
  (let ((view (make-array 2 :element-type 'base-char :displaced-to s
                            :displaced-index-offset 63)))
    (assert (eq (array-element-type view) 'base-char))
    (assert (equal view "ÿÿ"))
    (check-wide-error (setf (char view 0) #\λ))))

(let ((out (make-string-output-stream :element-type 'base-char))
      (text (make-string 2000 :initial-element #\ÿ)))
  (write-string text out)
  (check-wide-error (write-char #\λ out))
  (let ((result (get-output-stream-string out)))
    (assert (typep result 'simple-base-string))
    (assert (equal result text)))
  (assert (typep (get-output-stream-string out) 'simple-base-string))
  (check-wide-error (write-string (make-string 2000 :initial-element #\λ) out)))

(let ((s (copy-seq "abc")))
  (setf (char s 0) #\λ)
  (assert (equal s "λbc")))
(write-line "BASE-STRINGS-OK")
