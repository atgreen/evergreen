;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Emit inputs only. Both implementations must build the table and
;;; decode the same arguments independently.
(in-package #:egcl.abi)

(defun contract-inputs ()
  (let ((*print-pretty* nil))
    (write-line "(defun contract-inputs () '(")
    (dolist (name (sort (loop for name being the hash-keys of *core-contracts*
                              collect name) #'string< :key #'symbol-name))
      (let ((args (loop for role in (core-contract-roles (core-contract name))
                        for i from 1 append (ecase role
                                 (:empty '(nil))
                                 ((:src :out :dst) (list i))
                                 ((:inputs :outputs :parameters) '(7 4 6))
                                 (:out-list '((3 5)))
                                 ((:parameter :u32 :imm :failure-slot) (list (+ i 7)))))))
        (format t "(~S ~S)~%" name args)))
    (write-line "))")))
