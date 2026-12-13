;;; Run from runtime/. Keep the caller's loop identical to emit.lisp.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/cltl2"
                "front" "optimize" "regalloc" "facts" "x64" "cfg" "pruned" "loops" "ranges" "select"))
  (load (format nil "../compiler/~A.lisp" file)))
(in-package #:egcl.xc)

(defun emit-pair (name id arity ops &optional (homes 2))
  (let ((core (make-core-function :arity arity :homes homes :operations ops :recovery nil)))
    (flet ((save (tier bytes)
             (let ((file (merge-pathnames (format nil "~A-~A" tier name)
                                          (pathname (third sb-ext:*posix-argv*)))))
               (with-open-file (out file :direction :output :element-type '(unsigned-byte 8))
                 (write-sequence bytes out)))))
      (save "base" (egcl.abi::emit-baseline id 1 arity homes ops))
      ;; No observations, so no inlining or dependency guards.
      (save "O" (specialize core id 1 nil))
      (when (string= name "loop")
        (let ((machine (build-selected-ssa core id 1)))
          (save "G" (emit-selected-stack machine :layout nil))
          (save "D0" (specialize core id 1 nil :layout (x64-entry-layout machine)))
          (save "E28" (emit-selected-stack machine :layout (x64-entry-layout machine 28)))
          (dolist (origin '(0 1 8 16 32 48 64))
            (let ((layout (x64-loop-layout machine :origin origin)))
              (save (format nil "A~D" origin) (specialize core id 1 nil :layout layout))
              (save (format nil "L~D" origin) (emit-selected-stack machine :layout layout))))))
      (when (string= name "pressure")
        (save "H" (specialize core id 1 nil :bank (subseq (register-bank :x64) 0 2))))
      (let ((*register-arguments* nil))
        (save "B" (specialize core id 1 nil))))))

(emit-pair "loop" 1 2 '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
                        (4 :jump head) (5 :label done) (6 :return 0)))
;; SSA uses ordinary ADD with overflow recovery into its baseline.
(emit-pair "step1" 3 1 '((1 :constant 1 1) (2 :add 0 0 1) (3 :return 0)))

(emit-pair "step8" 10 1 '((1 :constant 1 1) (2 :add 0 0 1) (3 :return 0 1 1 1 1 1 1 1)))
(emit-pair "pressure" 4 6 '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
                            (4 :jump head) (5 :label done) (6 :return 0 2 3 4 5)) 6)
(emit-pair "link" 2 1 '((1 :call 0 1 0) (2 :return 0)) 1)
