(defstruct (icon (:include pixel)) name)

(defun collect-structure ()
  (let ((p (make-icon :name :special)))
    ;; Two subsequent allocations poll and promote P before the store.
    (make-empty)
    (make-empty)
    (setf (point-y p) (list 42))
    (make-empty)
    (let ((copy (copy-point p)))
      (setf (point-y p) nil)
      (values (point-type copy) (icon-name copy) (point-y copy) (point-y p)))))
