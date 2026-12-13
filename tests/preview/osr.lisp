(defun main (step)
  (let ((total 0))
    (dotimes (i 10 total)
      (setf total (+ total step)))))
