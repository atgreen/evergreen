(in-package #:egcl-asdf-probe)

(eval-when (:compile-toplevel)
  (with-open-file (out "compiled.log" :direction :output
                      :if-exists :append :if-does-not-exist :create)
    (write-line "consumer" out)))

(defun answer ()
  (add-offset 41))
