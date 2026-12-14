(defun bench-fib (n count)
  (let ((sum 0))
    (dotimes (i count sum)
      (setq sum (+ sum (fib n))))))
