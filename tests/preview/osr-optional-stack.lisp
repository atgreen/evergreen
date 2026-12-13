(defun stack-loop (n a b c d e &optional (step 2) (offset 1))
  (let ((total offset))
    (dotimes (i n total) (setf total (+ total step)))))
