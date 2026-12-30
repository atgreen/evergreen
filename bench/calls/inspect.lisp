;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run from runtime/. Keep the caller's loop identical to emit.lisp.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/places" "bootstrap/cltl2"
                "front" "regalloc" "facts" "cfg" "pruned" "loops" "ranges" "select"
                "live" "assign" "assigned" "rewrites" "assigned-x64"))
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
      ;; Assigned T2 without profile feedback, so no inlining or guards.
      (let ((assigned (build-assigned-machine core id 1)))
        (save "O" (emit-assigned-x64 assigned))
        (when (string= name "loop")
          (let ((machine (build-selected-ssa core id 1)))
            (save "G" (emit-selected-stack machine :layout nil))
            (save "D0" (emit-assigned-x64 assigned :layout (x64-entry-layout assigned)))
            (save "E28" (emit-selected-stack machine :layout (x64-entry-layout machine 28)))
            (dolist (origin '(0 1 8 16 32 48 64))
              (save (format nil "A~D" origin)
                    (emit-assigned-x64 assigned :layout (x64-loop-layout assigned :origin origin)))
              (save (format nil "L~D" origin)
                    (emit-selected-stack machine :layout (x64-loop-layout machine :origin origin))))))
        (when (string= name "pressure")
          (save "N" (emit-assigned-x64 assigned))
          (save "H" (emit-assigned-x64 (build-assigned-machine core id 1 :bank (subseq (register-bank :x64) 0 2)))))))))

(emit-pair "loop" 1 2 '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
                        (4 :jump head) (5 :label done) (6 :return 0)))
;; SSA uses ordinary ADD with overflow recovery into its baseline.
(emit-pair "step1" 3 1 '((1 :constant 1 1) (2 :add 0 0 1) (3 :return 0)))

(emit-pair "step8" 10 1 '((1 :constant 1 1) (2 :add 0 0 1) (3 :return 0 1 1 1 1 1 1 1)))
(emit-pair "pressure" 4 6 '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
                            (4 :jump head) (5 :label done) (6 :return 0 2 3 4 5)) 6)
(emit-pair "link" 2 1 '((1 :call 0 1 0) (2 :return 0)) 1)

;; Keep the call and result shape of PRESSURE, but update all four
;; loop-carried values from bounded inputs after every call.
(let* ((ops '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
              (4 :constant 6 65535)
              (5 :logand 2 2 6) (6 :logand 3 3 6)
              (7 :logand 4 4 6) (8 :logand 5 5 6)
              (9 :logand 7 0 6)
              (10 :add 8 2 3) (11 :add 9 3 4) (12 :add 10 4 5) (13 :add 11 5 2)
              (14 :add 2 8 7) (15 :add 3 9 7) (16 :add 4 10 7) (17 :add 5 11 7)
              (18 :jump head) (19 :label done) (20 :return 0 2 3 4 5)))
       (core (make-core-function :arity 6 :homes 12 :operations ops))
       (bank (register-bank :x64)))
  (flet ((write-body (name bytes)
           (with-open-file (out (merge-pathnames (format nil "~A-mix" name)
                                                 (pathname (third sb-ext:*posix-argv*)))
                                :direction :output :element-type '(unsigned-byte 8))
             (write-sequence bytes out))))
    (write-body "base" (egcl.abi::emit-baseline 5 1 6 12 ops))
    (write-body "V" (emit-selected-stack (build-selected-ssa core 5 1)))
    (write-body "J" (emit-assigned-x64 (build-assigned-machine core 5 1 :bank (subseq bank 0 2))))
    (write-body "F" (emit-assigned-x64 (build-assigned-machine core 5 1)))))
