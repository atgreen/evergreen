;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; ARRAY-TOTAL-SIZE and ROW-MAJOR-AREF as function objects take arrays of
;;; any rank (eg2-7cbo).
(list (mapcar #'array-total-size (list #(1 2) (make-array '(2 2)) "abc" (make-array '(2 3 4))))
      (let ((f #'array-total-size)) (funcall f (make-array '(3 3))))
      (let ((f #'row-major-aref)) (funcall f (make-array '(2 2) :initial-contents '((1 2) (3 4))) 2))
      (mapcar (lambda (a) (funcall (let ((g #'row-major-aref)) g) a 0))
              (list #(7 8) (make-array '(2 2) :initial-element 9))))
(let ((a (make-array '(2 2) :initial-contents '((1 2) (3 4))))
      (scalar (make-array nil :initial-element 42)))
  (list (funcall #'array-total-size a)
        (apply #'array-total-size (list scalar))
        (funcall 'array-total-size a)
        (funcall (symbol-function 'array-total-size) scalar)
        (funcall #'row-major-aref scalar 0)
        (apply #'row-major-aref a '(2))
        (funcall 'row-major-aref a 3)
        (funcall (fdefinition 'row-major-aref) scalar 0)))
