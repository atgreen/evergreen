;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun accumulator-updates (count width)
  ;; Each checked update reads the preceding result. Every accumulator
  ;; remains live for recovery and a later use.
  (loop for i below count for dst = (mod i width)
        collect (list (1+ i) (if (evenp i) :add :sub) dst dst (mod (1- i) width))))

(defun spill-chain-core ()
  (let ((updates (accumulator-updates 128 8)))
    (make-core-function :arity 10 :homes 11
      :operations (append (subseq updates 0 64) '((129 :poll)) (nthcdr 64 updates)
                          '((130 :copy 10 8) (131 :add 0 0 9)
                            (132 :return 0 1 2 3 4 5 6 7 8 10))))))

(defun spill-chain-machine (target)
  (let* ((bank (subseq (register-bank target) 0 2))
         (m (build-assigned-machine (spill-chain-core) 370 1 :target target
                                    :bank bank :guard-fixnums t)))
    (assert (>= (assignment-spill-count (machine-function-assignment m)) 6))
    m))

(defun prefix-core ()
  (make-core-function :arity 3 :homes 5
    :operations '((1 :add 3 0 1) (2 :sub 4 0 2) (3 :return 3 4 3))))

(defun prefix-machine (target)
  ;; Allocate ordinary inputs first from outside the result bank so
  ;; both fixed hints are available, but last in ordinary search order.
  (let* ((regs (result-registers target))
         (other (remove-if (lambda (r) (member r regs)) (register-bank target))))
    (build-assigned-machine (prefix-core) 372 1 :target target :guard-fixnums t
                            :bank (append other (rest regs)))))

(defun list-leaf-ops ()
  ;; Keep the second argument live across a chain of checked list reads.
  ;; Site 6 separates the straight-line prefix from the branch and join.
  '((1 :car 2 0) (2 :cdr 3 0) (3 :car 4 3) (4 :cdr 3 3)
    (5 :nil 0) (6 :branch-nil 3 done) (7 :copy 4 0)
    (8 :label done) (9 :return 2 4 1)))
