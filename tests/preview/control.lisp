(defmacro twice (x) `(+ ,x ,x))
(defun main (n)
  (let ((trail nil))
    (declare (special trail))
    (multiple-value-prog1
        (catch :finish (work n))
      (setf trail nil))))

(defun work (n)
  (declare (special trail))
  (dotimes (i n)
    (setf trail (cons (twice i) trail)))
  (unwind-protect
       (throw :finish (values :done trail n t (cons n 7)))
    (setf trail nil)))

;; A terminating mutual call graph without any special runtime treatment.
(defun left (x) (if x (right nil) :left))
(defun right (x) (if x (left nil) :right))
