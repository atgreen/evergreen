(in-package #:egcl.abi)
(defun save-test (file definition revision arity homes operations)
  (with-open-file (out (merge-pathnames file (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output
                       :if-exists :supersede)
    (write-sequence (emit-baseline definition revision arity homes operations) out)))

(loop for n in '(1 2) do
  (save-test (format nil "add~D" n) 1 n 1 2
             `((1 :constant 1 ,n)
               (2 :fixnum-add 1 0 1 slow)
               (3 :return 1)
               (4 :label slow)
               (5 :constant 1 -1)
               (6 :return 1))))
(save-test "caller" 2 1 1 3
           '((10 :call 1 0 0)
             (11 :call 2 0 1)
             (12 :return 2 1 0)))
(save-test "wrong" 3 1 0 1
           '((20 :call 0 0)
             (21 :return 0)))
(dolist (ops '(((1 :jump missing) (2 :return 0))
               ((1 :constant 0 1) (1 :return 0))
               ((1 :return 1))
               ((1 :constant 0 4611686018427387904) (2 :return 0))))
  (assert (handler-case (progn (emit-baseline 1 1 1 1 ops) nil)
            (error () t))))
