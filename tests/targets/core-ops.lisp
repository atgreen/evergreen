;;; Emit T1 bodies for Core operations that source code does not reach,
;;; with their argument words, for runtime/examples/core_ops.rs.
;;; sbcl --script core-ops.lisp ABI.LISP TARGET-FILE OUTPUT
;;; TARGET-FILE is template-s390x.lisp for s390x, or - for x86-64.
(load (second sb-ext:*posix-argv*))
(load "../../compiler/core.lisp")
(load "../../compiler/template.lisp")
(let ((target (third sb-ext:*posix-argv*)))
  (unless (string= target "-") (load target)))
(in-package #:egcl.abi)

(defun single (x)
  (logior (ash (ldb (byte 32 0) (sb-kernel:single-float-bits x)) 32) +single-tag+))

(defparameter *cases*
  (let ((add '((1 :single-add 2 0 1) (2 :return 2)))
        (mul '((1 :single-mul 2 0 1) (2 :return 2)))
        (fixnum '((1 :fixnum-add 2 0 1 slow) (2 :return 2)
                  (3 :label slow) (4 :constant 2 -1) (5 :return 2))))
    ;; (arity homes operations arguments)
    `((2 3 ,add ,(list (single 1.5) (single 2.25)))
      (2 3 ,add ,(list (single 0.1) (single 0.2)))
      (2 3 ,add ,(list (single -0.0) (single 0.0)))
      (2 3 ,mul ,(list (single 3e38) (single 10.0)))
      (2 3 ,mul ,(list (single 0.0) (single 0.0)))
      (2 3 ,mul ,(list (logior (ash #x7f800000 32) +single-tag+) (single 0.0)))
      (2 3 ,add ,(list (single 1.0) 6))
      (2 3 ,fixnum ,(list 6 8))
      (2 3 ,fixnum ,(list (ash most-positive-fixnum 1) 2))
      (2 3 ,fixnum ,(list 6 (logior (ash 7 32) +single-tag+)))
      ;; CAR and CDR of a fresh cons by tagged byte offset.
      ,@(loop for offset in '(0 8)
              collect `(0 4 ((1 :constant 0 5) (2 :constant 1 7) (3 :cons 2 0 1)
                             (4 :constant 3 ,offset) (5 :cons-ref 3 2 3) (6 :return 3))
                          ())))))

(with-open-file (out (fourth sb-ext:*posix-argv*) :direction :output
                     :element-type '(unsigned-byte 8) :if-exists :supersede)
  (flet ((word (n) (dotimes (i 8) (write-byte (ldb (byte 8 (* 8 i)) n) out))))
    (word (length *cases*))
    (loop for (arity homes ops args) in *cases* for id from 1 do
      (let ((obj (emit-baseline id 1 arity homes ops)))
        (word (length obj))
        (write-sequence obj out)
        (word (length args))
        (mapc #'word args)))))
