(defun main (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setf sum (step-sum sum i)))))

(defun step-sum (a b) (+ (sum-pair a b) 1))
(defun sum-pair (a b) (+ a b))
