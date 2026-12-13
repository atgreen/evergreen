(defun optional-loop (n &optional (step 2))
  (let ((total 0))
    (dotimes (i n total) (setf total (+ total step)))))

(defun rest-loop (n &optional (step 2) &rest tail)
  (let ((total 0))
    (dotimes (i n (values total (car tail))) (setf total (+ total step)))))
