;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let* ((v (make-array 5 :fill-pointer 3 :initial-element "z"))
         (tail (list 3)) (xs (append '(1 2) tail))
         (source (cons 1 (cons 2 :end))) (copy (copy-list source)))
    (setf (aref v 1) "a")
    (setf (aref v 2) "b")
    (values (string< "λ😀" "λ😁") (string< "ab" "abc") (string< "x" "x")
            (string< "xAY" "zBC" :start1 1 :end1 2 :start2 1)
            (sort (copy-list '(("c" 1) ("b" 2) ("a" 3))) #'string< :key #'car)
            (coerce (sort v #'string<) 'list) (aref v 4)
            (sort (copy-list nil) #'string<)
            xs (eq tail (cdr (cdr xs))) (append) (append '(a) :end)
            copy (eq source copy) (eq (cdr source) (cdr copy)))))
