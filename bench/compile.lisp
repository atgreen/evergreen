;;; Loaded after the cross-compiler and generated ABI definitions.
(in-package #:egcl.xc)

(defun benchmark-cores ()
  (let* ((s (new-session))
         (inc (target-symbol (session-world s) nil "BENCH-INC"))
         (slots (list (cons inc 0))))
    (with-open-file (in "../bench/kernels.lisp") (process-source s in))
    (with-input-from-string (in "
        (defun replacement (x delta) (- x delta))
        (defun counted (n)
          (let ((sum 0)) (loop for i below n do (setf sum (+ sum i))
                               finally (return sum))))
        (defun ordered (n) (+ n (setf n 3)))")
      (process-source s in))
    (loop for definition across (session-actions s)
          collect (lower-seed s definition slots))))

(defun save-body (path name bytes)
  (with-open-file (out (merge-pathnames name path) :direction :output
                       :element-type '(unsigned-byte 8) :if-exists :supersede)
    (write-sequence bytes out)))

(defun compile-kernels (path)
  (let ((cores (benchmark-cores)))
    (loop for core in cores for definition from 100
          for name = (symbol-name (core-function-name core))
          do (save-body path (concatenate 'string name "-BASE")
                        (egcl.abi::emit-baseline definition 1 (core-function-arity core)
                                                 (core-function-homes core)
                                                 (core-function-operations core)))
             (save-body path (concatenate 'string name "-SSA")
                        (optimize-body core definition 1))
             (save-body path (concatenate 'string name "-SPLIT")
                        (specialize core definition 1 nil :bank '(7 6)))
             (save-body path (concatenate 'string name "-SPEC")
                        (specialize core definition 1 (list (list 0 100 (first cores))))))))
