(defun describe-number (x)
  (format nil "n=~d" x))

(defun main (n)
  (let ((text ""))
    (dotimes (i n text)
      (setf text (funcall #'format nil "λ~~ ~A ~S ~a" (describe-number i) "ok" :done)))))

(defun dynamic (n)
  (let ((text "") (control "n=~D"))
    (dotimes (i n text)
      (setf text (format nil control i)))))

(defun ordered (x)
  (let ((result (format nil "~D ~D ~D" x (setf x (+ x 1)) x (setf x (+ x 1)))))
    (format nil "~A ~D" result x)))

(defun generic (x)
  (declare (notinline format))
  (format nil "~D" x))
