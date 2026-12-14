(defun fib (n)
  (declare (type fixnum n) (optimize (speed 3) (safety 1) (debug 0)))
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))
