(in-package #:egcl.abi)

(defun main ()
  (let ((xs (list 1 2 3 4)) (pairs nil)
        (v (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)))
    (values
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
