(defun stack-loop (n a b c d e &optional (step 2) (offset 1))
  (let ((total offset))
    (dotimes (i n total) (setf total (+ total step)))))

(defun stack-rest-loop (n a b c d e &optional (step 2) &rest tail)
  (let ((total 0))
    (dotimes (i n (values total (car tail))) (setf total (+ total step)))))
