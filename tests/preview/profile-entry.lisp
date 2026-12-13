(defun accumulate (xs n seed)
  (dotimes (i n seed)
    (setf seed (+ seed (aref xs (logand i 3))))))

(defun main (n)
  (accumulate (vector 1 2 3 4) n 0))
