(defmethod describe-side ((x left-side)) 100)
(defun consumer ()
  (values (describe-side (make-condition 'both)) (describe-side (make-condition 'other))))
