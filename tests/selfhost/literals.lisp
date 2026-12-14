;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun literal-table (w)
  (let ((source (make-hash-table :test 'eql)))
    (setf (gethash 42 source) source
          (gethash -3 source) 17)
    (let ((copy (egcl.xc::materialize-literal w (egcl.xc::literal-graph w source t))))
      (list (hash-table-count copy) (gethash -3 copy)
            (eq copy (gethash 42 copy)) (eq source copy)))))

(defun main ()
  (let* ((w (egcl.xc::%world))
         (v (make-array 9))
         (bits (make-array 65 :element-type 'bit))
         (pair (cons v v))
         (dest (make-array 4 :fill-pointer 1))
         (cells (list 0 0 0)))
    (setf (bit bits 64) 1
          (aref v 0) pair (aref v 1) pair (aref v 2) bits
          (aref v 3) "λ😃" (aref v 4) (/ -6 8) (aref v 5) (complex 3 7)
          (aref v 6) (code-char 65536) (aref v 7) v (aref v 8) (make-symbol "FRESH"))
    (let* ((nodes (egcl.xc::literal-graph w v))
           (copy (egcl.xc::materialize-literal w nodes))
           (head (aref copy 0)))
      (values (literal-table w)
              (list (equal (type-of copy) '(simple-vector 9)) (symbolp (type-of (aref copy 4)))
                    (vectorp copy) (vectorp head))
              (list (eq copy v) (eq head (aref copy 1)) (eq (car head) copy)
                    (eq (cdr head) copy) (eq copy (aref copy 7)))
              (list (eq bits (aref copy 2)) (bit (aref copy 2) 64)
                    (equal (aref copy 3) "λ😃") (eql (aref copy 4) (/ -3 4))
                    (eql (aref copy 5) (complex 3 7)) (char-code (aref copy 6))
                    (symbol-name (aref copy 8)))
              (list (eq dest (map-into dest #'+ '(1 2 3) #(3 2 1 0)))
                    (length dest) (coerce dest 'list))
              (map-into cells #'1+ '(2 3))
              (coerce (map-into dest (lambda () 9)) 'list)
              (map 'list #'char-code (map 'string #'code-char '(0 55295 57344 1114111)))))))
