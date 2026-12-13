(in-package #:egcl.abi)

(defmacro host-kind (x)
  (typecase x
    (integer :integer)
    (ratio :ratio)
    (symbol :symbol)
    (otherwise :other)))

(defun classify (value)
  (typecase value
    ((integer 0 9) (values :digit value))
    (integer :integer)
    (ratio :ratio)
    (simple-string :text)
    (cons :pair)
    (symbol :symbol)
    (otherwise :other)))

(defun main ()
  (let ((hits 0))
    (values (host-kind 8) (host-kind sym) (host-kind (a))
            (loop for x in '(5 23 "abc" (foo) nil #\a)
                  collect (multiple-value-list (classify x)))
            (typecase (progn (incf hits) 1) (string :wrong))
            (typecase (progn (incf hits) 2) (integer) (t :wrong))
            (typecase (progn (incf hits) 3))
            hits (etypecase 4 (integer :ok)))))
