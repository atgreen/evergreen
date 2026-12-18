;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; ADJUST-ARRAY and ADJUSTABLE-ARRAY-P for arrays of rank other than one
;;; (GitHub #669): elements keep their subscripts, an adjustable array is
;;; changed in place, and only simple arrays are SIMPLE-ARRAYs. CLHS says the
;;; result for an adjustable array is identical to it; SBCL returns another
;;; object, so identity is not compared.
(let* ((a (make-array '(2 3) :adjustable t :initial-contents '((1 2 3) (4 5 6))))
       (b (adjust-array a '(3 4) :initial-element 0)))
  (list (equalp a b) (adjustable-array-p a) (array-dimensions a) a))
(let* ((a (make-array '(3 3) :adjustable t :initial-contents '((1 2 3) (4 5 6) (7 8 9))))
       (b (adjust-array a '(2 2))))
  (list (array-dimensions a) b))
(let* ((a (make-array '(2 2) :initial-contents '((1 2) (3 4))))
       (b (adjust-array a '(2 3) :initial-element 9)))
  (list (adjustable-array-p a) (eq a b) a b))
(let ((a (make-array '(2 2) :adjustable t :initial-element 0)))
  (list (adjust-array a '(1 3) :initial-contents '((7 8 9))) (array-dimensions a)))
(let* ((target (make-array 12 :initial-contents '(0 1 2 3 4 5 6 7 8 9 10 11)))
       (a (make-array '(2 2) :adjustable t :initial-element 0)))
  (adjust-array a '(2 3) :displaced-to target :displaced-index-offset 2)
  (list a (aref a 1 2)))
(let* ((a (make-array '(2 2 2) :adjustable t :initial-contents '(((1 2) (3 4)) ((5 6) (7 8)))))
       (b (adjust-array a '(3 2 1) :initial-element :x)))
  (list (array-dimensions a) b))
(list (typep (make-array '(2 2)) 'simple-array) (typep (make-array '(2 2) :adjustable t) 'simple-array)
      (typep (make-array '(2 2) :adjustable t) '(array t (2 2)))
      (typep (make-array '(2 2) :displaced-to (make-array 4)) 'simple-array)
      (adjustable-array-p (make-array '(2 2))) (adjustable-array-p (make-array '(2 2) :adjustable t)))
