(in-package #:egcl.abi)

(defun main ()
  (let ((a 1) (b 2) (c 3) (d 4) (order nil)
        (x (list 5)) (y (list 6)) (text "aλbc"))
    (rotatef (values a b) (values c d))
    (rotatef (car (progn (push 1 order) x))
             (car (progn (push 2 order) y))
             a)
    (rotatef (car (progn (push 3 order) x)))
    (values (list a b c d x y order) (rotatef)
            (string-upcase text :start 1 :end 3) text
            (string-upcase :|until|) (string-upcase #\a))))
