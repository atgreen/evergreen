;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; A bare integer is the rank in ARRAY and the length in VECTOR.
(defun matches-array-type (a spec) (typep a spec))
(let ((v #(a b c)))
  (mapcar (lambda (spec) (matches-array-type v spec))
          '((array t 1) (array t 3) (array t nil) (array t (*)) (array t (3))
            (simple-array * 1) (simple-array * 3) (vector t 1) (vector t 3))))
(let ((v (make-array 4 :fill-pointer 2)))
  (mapcar (lambda (spec) (matches-array-type v spec))
          '((array * (4)) (array * (2)) (vector * 4) (simple-array * 1) simple-array)))
(let ((v (make-array 2 :displaced-to (vector 1 2 3))))
  (list (matches-array-type v '(array t 1)) (matches-array-type v '(simple-array * (*)))))
(let ((v (make-array 3 :element-type 'symbol :initial-element 'x)))
  (list (matches-array-type v '(array symbol 1)) (typep v '(array symbol 1))))
(let ((m (make-array '(2 3) :element-type '(unsigned-byte 8) :initial-element 0)))
  (mapcar (lambda (spec) (matches-array-type m spec))
          '((array (unsigned-byte 8) 2) (array (unsigned-byte 16) 2)
            (array * (* 3)) (array * (2 *)) (array * 1) (array * nil))))
