;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Stack-assigned T2 for Linux AArch64 in the EGC1 format. Load after
;;; select.lisp and template-arm64.lisp. Every SSA value keeps its home,
;;; so phi shuffles and synthetic preheaders are empty and resume keys
;;; stay in source order. Selection proved the selected operations need
;;; no guard.
(in-package #:egcl.xc)

(defun encode-stack-operation-aarch64 (selected c load-home store-home)
  ;; X0 holds the result and X1 the second input or a constant. Read
  ;; every operand before overwriting a home.
  (let ((op (machine-op-opcode selected))
        (inputs (machine-op-inputs selected))
        (imm (machine-op-immediate selected)))
    (case op
      (:copy
       (funcall load-home 0 (ssa-name-variable (first inputs))))
      (:literal
       ;; A :LITERAL carries its mathematical value; add the tag here.
       (egcl.abi::a64-load-tagged c 0 imm))
      (t
       (funcall load-home 0 (ssa-name-variable (first inputs)))
       (if imm
           (egcl.abi::a64-load-constant c 1 (ldb (byte 64 0) imm))
           (funcall load-home 1 (ssa-name-variable (second inputs))))
       (egcl.abi::a64-arithmetic c op 0 0 1)))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 0)))

(defun emit-selected-stack-aarch64 (machine)
  (assert (eq :aarch64 (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg)))
    (egcl.abi::emit-baseline
     (cfg-definition cfg) (cfg-revision cfg)
     (core-function-arity core) (core-function-homes core)
     (core-function-operations core) (core-function-minimum core) (core-function-rest-p core)
     (machine-function-sites machine) #'encode-stack-operation-aarch64 nil)))
