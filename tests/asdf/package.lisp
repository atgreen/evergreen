(defpackage #:egcl-asdf-probe
  (:use #:cl)
  (:export #:answer))
(in-package #:egcl-asdf-probe)

(eval-when (:compile-toplevel)
  (with-open-file (out "compiled.log" :direction :output
                      :if-exists :append :if-does-not-exist :create)
    (write-line "package" out)))

(defmacro add-offset (value &optional (amount 1))
  `(+ ,value ,amount))
