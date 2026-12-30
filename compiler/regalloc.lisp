;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Register conventions the assigned tiers share: each target's
;;; allocatable bank, its argument registers, and parallel moves.
(in-package #:egcl.xc)

(defun register-bank (target)
  ;; Reserve the primary result and transition registers for legalization
  ;; and cycle breaking. All other candidates must have ABI poll homes.
  (let ((mask (ecase target
                (:x64 egcl.abi::+x64-root-mask+)
                (:arm64 egcl.abi::+arm64-root-mask+)
                ;; R2 is both the first argument and the primary result,
                ;; so it plays the role RAX plays on x86-64.
                (:s390x (logandc2 egcl.abi::+s390x-root-mask+
                                  (ash 1 egcl.abi::+s390x-results-0+)))
                ;; The EGC1 AArch64 templates follow s390x: X0 is the
                ;; working register and primary result, X9 the scratch.
                (:aarch64 (logandc2 egcl.abi::+arm64-root-mask+
                                    (ash 1 egcl.abi::+arm64-results-0+)))
                ;; ppc64le follows AArch64: r3 is the working register
                ;; and primary result, r12 the scratch.
                (:ppc64le (logandc2 egcl.abi::+ppc64le-root-mask+
                                    (ash 1 egcl.abi::+ppc64le-results-0+)))
                ;; Registers here are WebAssembly locals, numbered from the
                ;; six argument parameters at 1. The engine allocates the
                ;; machine's own. None survives a call.
                (:wasm64 #x1fffffe))))
    (loop for i from 1 below 32 when (logbitp i mask) collect i)))

(defun parallel-moves (pairs)
  "Serialize simultaneous (destination source) moves with one reserved temp."
  (let ((todo (loop for (dst src) in pairs unless (equal dst src)
                    collect (list dst src)))
        (ordered nil))
    (unless (= (length pairs) (length (remove-duplicates pairs :key #'first :test #'equal)))
      (error "Conflicting parallel destinations"))
    (loop while todo
          for ready = (find-if (lambda (move)
                                 (not (find (first move) todo :key #'second :test #'equal)))
                               todo)
          do (cond (ready
                    (push ready ordered)
                    (setf todo (remove ready todo)))
                   (t
                    (let ((saved (caar todo)))
                      (push (list '(:scratch) saved) ordered)
                      (dolist (move todo)
                        (when (equal saved (second move))
                          (setf (second move) '(:scratch))))))))
    (nreverse ordered)))

(defun argument-registers (target)
  (ecase target
    (:x64 (list egcl.abi::+x64-args-0+ egcl.abi::+x64-args-1+ egcl.abi::+x64-args-2+
                egcl.abi::+x64-args-3+ egcl.abi::+x64-args-4+ egcl.abi::+x64-args-5+))
    ((:arm64 :aarch64) (list egcl.abi::+arm64-args-0+ egcl.abi::+arm64-args-1+ egcl.abi::+arm64-args-2+
                  egcl.abi::+arm64-args-3+ egcl.abi::+arm64-args-4+ egcl.abi::+arm64-args-5+))
    (:s390x (list egcl.abi::+s390x-args-0+ egcl.abi::+s390x-args-1+ egcl.abi::+s390x-args-2+
                  egcl.abi::+s390x-args-3+ egcl.abi::+s390x-args-4+ egcl.abi::+s390x-args-5+))
    (:ppc64le (list egcl.abi::+ppc64le-args-0+ egcl.abi::+ppc64le-args-1+ egcl.abi::+ppc64le-args-2+
                    egcl.abi::+ppc64le-args-3+ egcl.abi::+ppc64le-args-4+ egcl.abi::+ppc64le-args-5+))
    (:wasm64 (list 1 2 3 4 5 6))))
