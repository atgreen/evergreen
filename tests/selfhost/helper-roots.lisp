;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A cold compiler fixture for the installation boundary. Allocate the
;;; literal only after emission, so it is still young when installed.
(in-package #:egcl.abi)

;; Keep each cons live, or the optimizer removes the allocation.
(defvar *sink* nil)

(defun main (source)
  (declare (ignore source))
  (let* ((load-literal (emit-baseline 1 1 0 1 '((1 :literal 0 0) (2 :return 0))))
         (result (emit-baseline 1 1 0 1 '((1 :constant 0 42) (2 :return 0))))
         (literal (list 42))
         (helper (egcl-prim:install-code (coerce load-literal 'simple-vector)
                                         (vector #() #() #() (vector literal)))))
    (dotimes (i 4300000) (setq *sink* (cons i nil)))
    (unless (eq (funcall helper) literal)
      (error "Stale installed literal"))
    (values (vector (coerce result 'simple-vector)) #() #() 0 #() 0)))
