;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let ((xs (list 1 2 3 4)) (pairs nil)
        (v (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)))
    (values
     (let ((calls 0))
       (list (= (incf calls) (1- (incf calls))) calls
             (funcall #'logior (incf calls) (incf calls)) calls
             (funcall #'= 1 1.0d0) (= 1 1 2) (= 4)
             (logior -4611686018427387904 4611686018427387903)))
     (let ((calls 0))
       (list (eql 1 (incf calls)) (funcall #'eql (incf calls) 2) calls
             (eql 1 1.0d0) (eql (code-char 65) #\A) (eql #\A 65)))
     (let ((calls 0))
       (list (ash (progn (incf calls) -257) -8) calls
             (funcall #'ash -4611686018427387904 -62)
             (ash 4611686018427387903 -62)))
     (loop for n in '(-4611686018427387904 -257 -1 0 255 256 4611686018427387903)
           collect (loop for distance in '(0 -1 -8 -31 -60 -61 -62 -63 -64 -4611686018427387904)
                         collect (ash n distance)))
     (loop for n in '(-4611686018427387904 -257 -1 0 255 256 4611686018427387903)
           collect (loop for width in '(0 1 8 16 31 61 62)
                         collect (loop for pos in '(0 1 8 31 61 62 63 100)
                                       collect (ldb (byte width pos) n))))
     (ldb (byte 65 1) 4611686018427387903)
     (loop for x in '(-4611686018427387904 -9 -8 -1 0 1 8 9 4611686018427387903)
           collect (loop for y in '(-4611686018427387904 -4 1 4 4611686018427387903)
                         collect (list (multiple-value-list (ceiling x y)) (mod x y))))
     (list (logior) (logior 2 8 1) (logior -8 1) (lognot -4611686018427387904)
           (ash -3 -1) (ash -1 62) (ash -5 -100) (ash 5 -100)
           (logbitp 85 -1) (logbitp 5 31) (min 42 -2 0) (max 1 9 -1))
     (eq xs (mapc (lambda (x y) (push (list x y) pairs)) xs '(5 6))) pairs
     (reverse xs) (elt xs 2)
     (progn (replace v xs :start1 1 :start2 1 :end2 3)
            (replace v v :start2 1)
            (list (elt v 0) (elt v 1) (elt (reverse v) 3)))
     (replace xs xs :start1 1))))
