(declaim (ftype (function ((integer 0 37)) (values (integer 0 24157817) &optional)) fib))
(defun fib (n)
  (declare (type fixnum n) (optimize (speed 3) (safety 0) (debug 0)))
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))
