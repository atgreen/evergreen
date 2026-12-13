;;; Compile static and runtime-installed Arm ABI tests.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/cltl2"
                "front" "optimize" "regalloc" "facts" "cfg" "pruned" "loops"
                "ranges" "select" "live" "assign" "assigned-arm64"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)

(defun arm-test-body (id arity homes ops &optional (bank (register-bank :arm64)))
  (let ((core (make-core-function :arity arity :homes homes :operations ops)))
    (arm64-assembly (build-assigned-machine core id 1 :target :arm64 :bank bank))))

(with-open-file (out (third sb-ext:*posix-argv*) :direction :output :if-exists :supersede)
  (write-string (arm-test-body 1 2 3 '((1 :call 2 0 1 0 0 1 1 1 0) (2 :return 2 0 1))) out)
  (let ((ops '((1 :constant 7 127) (2 :logand 0 0 7) (3 :logand 6 6 7)
               (4 :branch-eq 0 6 :leave) (5 :copy 7 6) (6 :label :leave)
               (7 :sub 7 0 6) (8 :add 7 7 7) (9 :return 7 0 6))))
    (loop for bank in '((19) nil (10 11 19)) for id from 2
          do (write-string (arm-test-body id 7 8 ops bank) out)))
  (write-string (arm-test-body 5 1 2 '((1 :constant 1 -1) (2 :logand 0 0 1)
                                       (3 :return 0))) out)
  (let ((core (make-core-function
               :arity 3 :homes 4
               :operations '((1 :call 3 1 0) (2 :add 3 3 1)
                             (3 :sub 3 3 2) (4 :return 3 0 1)))))
    (loop for bank in '(nil (10) (10 11 19)) for id from 6
          do (write-string (arm64-assembly
                            (build-assigned-machine core id 2 :target :arm64
                                                    :guard-fixnums t :bank bank)
                            :return-barriers t)
                           out))))

(when (fourth sb-ext:*posix-argv*)
  (flet ((emit (id arity homes ops)
           (let* ((core (make-core-function :arity arity :homes homes :operations ops))
                  (machine (build-assigned-machine core id 1 :target :arm64
                                                   :guard-fixnums t :bank '(10))))
             (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                                  :direction :output :if-exists :supersede)
               (write-string (arm64-assembly machine :installable t :return-barriers t) out)))))
    (emit 1 1 1 '((1 :poll) (2 :return 0)))
    (emit 2 3 4 '((1 :call 3 0 0) (2 :add 1 1 2) (3 :poll) (4 :return 3 0 1)))
    (emit 3 1 1 '((1 :constant 0 17) (2 :return 0)))
    (emit 4 7 8 '((1 :poll) (2 :call 7 0 6) (3 :return 7 6 0)))
    (emit 5 1 5 `((1 :poll) (2 :constant 1 11) (3 :constant 2 22)
                  (4 :constant 3 33) (5 :constant 4 44)
                  (6 :return ,@(loop for i below 130 collect (mod i 5)))))
    (emit 6 3 3 '((1 :save-call nil 0 0) (2 :constant 0 0)
                  (3 :add 1 1 2) (4 :poll) (5 :return-saved)))
    (emit 7 1 1 '((1 :return)))
    (emit 8 1 6 '((1 :save-call nil 0 0) (2 :poll) (3 :bind-values 1 2 3 4 5)
                  (4 :return 1 2 3 4 5)))
    (emit 9 1 5 '((1 :save-values 0 0 0 0) (2 :constant 0 9)
                  (3 :save-values 0) (4 :poll) (5 :bind-values 1)
                  (6 :bind-values 0 2 3 4) (7 :return 1 0 4 3)))
    (emit 10 1 1 '((1 :forward-call nil 0 0)))
    (emit 11 1 3 '((1 :constant 1 12) (2 :save-values 1 1 1 0)
                   (3 :constant 0 0) (4 :poll) (5 :return-saved)))
    (emit 12 2 2 '((1 :return 0 1)))))
