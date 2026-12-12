(defun observe ()
  (declare (special x y))
  (+ x y))

(defun helper (x &aux uninitialized (y (+ x 1)) (z (observe))
                     (cell (cons z x)) (last (values (car cell) 99)))
  (declare (special x y) (type fixnum z))
  (values uninitialized y z last (cdr cell)))

(defun main (&aux (x 10) (y 20))
  (declare (special x y))
  (multiple-value-bind (a b c d e) (helper 3)
    (values a b c d e (observe))))

(defun add-bound (n &aux (y 1) (v (+ n y)))
  (declare (special y))
  (values v y))

(defun recover (n &aux (y 10))
  (declare (special y))
  (multiple-value-bind (a b) (add-bound n) (values a b y)))
