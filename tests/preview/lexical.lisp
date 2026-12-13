(defun main (step cell again more)
  (let ((sum 0) (cleanups 0))
    (multiple-value-bind (value saved)
        (block finish
          (tagbody
           repeat
             (unwind-protect
                  (progn
                    (setf sum (+ sum step))
                    (if again
                        (progn (setf again more) (setf more nil) (go repeat))
                        (return-from finish (values sum cell))))
               (setf cleanups (+ cleanups 1)))))
      (values value saved cleanups))))
