(defun main (step tag escape replace)
  (let ((sum 0) (runs 0))
    (multiple-value-bind (a b)
        (catch tag
          (unwind-protect
               (progn
                 (dotimes (i 6) (setf sum (+ sum step)))
                 (if escape (throw tag (values sum tag)) (values tag sum)))
            (setf runs (+ runs 1))
            (if replace (throw tag (values 71 tag)) nil)))
      (values a b sum runs))))
