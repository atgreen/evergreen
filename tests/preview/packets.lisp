(defun produce (x)
  (if (typep x '(integer 0 0))
      (values)
      (let ((y (+ x 1)))
        (values y x :third x y))))

(defun relay (x)
  (produce x))

(defun main (x)
  (if (typep x '(integer 0 10))
      (let ((a x)) (relay a))
      (values :outside x)))

(defun primary (x)
  (values (relay x) :done))
