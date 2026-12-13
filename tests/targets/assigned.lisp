;;; Compile static and runtime-installed Arm ABI tests.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/cltl2"
                "front" "optimize" "regalloc" "facts" "cfg" "pruned" "loops"
                "ranges" "select" "live" "assign" "inline" "osr" "assigned-arm64"))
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
  (flet ((emit (id arity homes ops &optional t1)
           (let* ((core (make-core-function :arity arity :homes homes :operations ops))
                  (machine (unless t1
                             (build-assigned-machine core id 1 :target :arm64
                                                     :guard-fixnums t :bank '(10)))))
             (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                                  :direction :output :if-exists :supersede)
               (write-string (if t1 (arm64-t1-assembly core id 1)
                                 (arm64-assembly machine :installable t :return-barriers t))
                             out)))))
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
    (emit 12 2 2 '((1 :return 0 1)))
    ;; T1 owns the block and runs the cleanup after the assigned caller
    ;; has resumed in its canonical version and unwound the shadow binding.
    (emit 13 1 5 '((1 :constant 1 9) (2 :bind-special 1 0)
                   (3 :push-block 2 done) (4 :push-cleanup cleanup)
                   (5 :save-call nil 2 2 0) (6 :begin-cleanup)
                   (7 :label cleanup) (8 :poll) (9 :read-special 1 0)
                   (10 :constant 2 1) (11 :add 1 1 2) (12 :write-special 1 0)
                   (13 :end-cleanup) (14 :pop-target)
                   (15 :label done) (16 :bind-values 3 4)
                   (17 :read-special 1 0) (18 :unbind-special) (19 :return 3 4 1)) t)
    (emit 14 2 3 '((1 :read-special 2 0) (2 :save-values 2 1)
                   (3 :return-from 0) (4 :return)) t)
    (emit 15 2 3 '((1 :bind-special 1 0) (2 :save-values 0) (3 :constant 0 0)
                   (4 :constant 1 5) (5 :call 1 0 1) (6 :poll) (7 :bind-values 0)
                   (8 :call 2 1 0 1) (9 :unbind-special) (10 :return 2)))
    (emit 16 1 3 '((1 :push-catch 0 done) (2 :save-call nil 1 0 0 0 0 0 0 0)
                   (3 :pop-catch) (4 :label done) (5 :poll)
                   (6 :bind-values 1 2) (7 :return 1 2)) t)
    (emit 17 7 7 '((1 :poll) (2 :save-values 6 0) (3 :throw 6) (4 :return)) t)
    (emit 18 0 2 '((1 :push-tags 0 first second) (2 :label first)
                   (3 :go 0 1) (4 :label second) (5 :pop-target)
                   (6 :constant 1 23) (7 :return 1)) t)))

(when (fourth sb-ext:*posix-argv*)
  (let ((s (new-session)))
    (loop for id from 19 for source in
      '("(defun override-exit (tag)
           (catch tag
             (unwind-protect (throw tag 11)
               (throw tag (values 22 33)))))"
        "(defun normal-exit (x)
           (unwind-protect (values x (+ x 1)) (+ x 2)))"
        "(defun lexical-exit (x)
           (block here (return-from here (values x 10)) 99))"
        "(defun tag-exit (x)
           (tagbody (go done) (throw x 0) done)
           x)")
      for core = (with-input-from-string (in source)
                   (lower-seed s (read-target (session-world s) in) nil))
      do (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                              :direction :output :if-exists :supersede)
           (write-string (arm64-t1-assembly core id 1) out)))))

(when (fourth sb-ext:*posix-argv*)
  (flet ((test-core (arity homes ops)
           (make-core-function :arity arity :homes homes :operations ops))
         (save-unit (id text)
           (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                                :direction :output :if-exists :supersede)
             (write-string text out))))
    (let* ((root (test-core 2 5 '((1 :constant 2 0) (2 :write-special 2 0)
                                  (3 :save-call nil 0 0 1) (4 :poll)
                                  (5 :bind-values 2 3) (6 :read-special 4 0)
                                  (7 :return 2 3 4 1))))
           (middle (test-core 2 3 '((1 :call 2 1 0) (2 :poll) (3 :return 2 1))))
           (leaf (test-core 1 3 '((1 :read-special 1 0) (2 :constant 2 1)
                                  (3 :add 1 1 2) (4 :write-special 1 0)
                                  (5 :add 0 0 1) (6 :poll) (7 :return 0))))
           (path (list (list 31 root 3) (list 32 middle 1) (list 33 leaf nil))))
      (loop for (id core) in path do (save-unit id (arm64-t1-assembly core id 1)))
      (loop for bank in '(nil (10) (10 11 19)) for id from 34
            do (save-unit id (arm64-inline-assembly path :bank bank)))
      (save-unit 37 (arm64-t1-assembly (test-core 2 2 '((1 :return 1 0))) 32 2))
      (save-unit 38 (arm64-t1-assembly (test-core 1 1 '((1 :constant 0 42) (2 :return 0))) 33 2)))))

(load "../osr.lisp")
(when (fourth sb-ext:*posix-argv*)
  (flet ((emit-loop (core id bank)
           (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                                :direction :output :if-exists :supersede)
             (write-string (arm64-osr-assembly core id 1 :bank bank) out))))
    (loop for bank in '(nil (10) (10 11 19)) for id from 41
          do (emit-loop (packet-loop-core) id bank))
    (emit-loop (nested-loop-core) 44 '(10 11 19))
    (emit-loop (local-loop-core) 49 '(10 11 19))
    (emit-loop (recursive-loop-core) 47 '(10 11 19))))

(when (fourth sb-ext:*posix-argv*)
  (loop for suspended in '(nil t :retry) for id in '(45 46 48) do
    (with-open-file (out (format nil "~A/unit~D.s" (fourth sb-ext:*posix-argv*) id)
                         :direction :output :if-exists :supersede)
      (write-string (arm64-t1-assembly (protected-loop-caller suspended) id 1) out))))
