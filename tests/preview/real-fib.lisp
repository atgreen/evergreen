;; Leave the input and return type open to exercise speculative arithmetic.
(defun fib (n)
  (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(defun main (n)
  (values (fib n)
          (if (< 3/2 2) 1 0)
          (if (= 1/2 0.5) 1 0)
          (if (<= -0.0 0 0.0d0) 1 0)
          (if (> 16777217 16777216.0) 1 0)
          (if (/= 1.0 2 1) 1 0)
          (if (>= 1/10 0.1d0) 1 0)))
