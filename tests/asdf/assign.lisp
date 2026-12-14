;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Verify every assigned x64 body, including frames wider than a fixnum mask.
(let ((n (length (aref (symbol-value 'egcl.xc::*linked-core*) 1)))
      (wide 0) (registers 0) (bytes 0))
  (loop for id from 1 to n do
    (let* ((core (egcl.xc::linked-core id 1))
           (machine (egcl.xc::build-assigned-machine core id 1))
           (plan (egcl.xc::machine-function-assignment machine))
           (object (coerce (egcl.xc::emit-assigned-x64 machine) 'simple-vector)))
      (assert (egcl-prim:install-code object nil))
      (when (> (egcl.xc::core-function-homes core) 62) (incf wide))
      (maphash (lambda (name pieces)
                 (declare (ignore name))
                 (dolist (piece pieces)
                   (when (eq :reg (first (egcl.xc::fragment-location piece)))
                     (incf registers))))
               (egcl.xc::assignment-fragments plan))
      (incf bytes (length object))))
  (list n wide registers bytes))
