;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Stack-assigned T2 for Linux s390x. Load after select.lisp and
;;; template-s390x.lisp. Every SSA value keeps its home, so phi shuffles
;;; and synthetic preheaders are empty and resume keys stay in source
;;; order. Selection proved the selected operations need no guard.
(in-package #:egcl.xc)

(defun encode-stack-operation-s390x (selected c load-home store-home)
  ;; R2 holds the tied result and R3 the second input or a constant.
  ;; Read every operand before overwriting a home.
  (let ((op (machine-op-opcode selected))
        (inputs (machine-op-inputs selected))
        (imm (machine-op-immediate selected)))
    (case op
      (:copy
       (funcall load-home 2 (ssa-name-variable (first inputs))))
      (:literal
       ;; A :LITERAL carries its mathematical value; add the tag here.
       (egcl.abi::s390-load-constant c 2 (ldb (byte 64 0) (ash imm 1))))
      (t
       (funcall load-home 2 (ssa-name-variable (first inputs)))
       (if imm
           (egcl.abi::s390-load-constant c 3 (ldb (byte 64 0) imm))
           (funcall load-home 3 (ssa-name-variable (second inputs))))
       (egcl.abi::s390-rre c (ecase op (:add #xb908) (:sub #xb909) (:logand #xb980)) 2 3)))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 2)))

(defun emit-selected-stack-s390x (machine)
  (assert (eq :s390x (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg)))
    (egcl.abi::emit-baseline
     (cfg-definition cfg) (cfg-revision cfg)
     (core-function-arity core) (core-function-homes core)
     (core-function-operations core) (core-function-minimum core) (core-function-rest-p core)
     (machine-function-sites machine) #'encode-stack-operation-s390x nil)))
