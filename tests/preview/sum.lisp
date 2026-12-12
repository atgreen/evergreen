;; Exercise a forward call through the current binding.
#+egcl
(defun main (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setf sum (add sum i)))))

(defun increment (x) (add x 1))
(defun add (a b) (+ a b))
