;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; An OPTIMIZE quality the implementation does not know, such as another
;;; Lisp's, is ignored with a style warning (eg2-muea), in a declaration,
;;; a proclamation and a compiled file. SBCL reports a full warning
;;; there, so only the results are compared with SBCL.
(progn (defun ouq-f (x) (declare (optimize (speed 1) (some-other-lisp-quality 3))) (* x 2)) (ouq-f 21))
(progn (declaim (optimize (another-unknown-quality 2) (safety 1))) (funcall (lambda (x) (declare (optimize zap-quality)) (1+ x)) 1))
(let ((path (merge-pathnames "egcl-optimize-unknown-quality-test.lisp")))
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string "(defun ouq-g (x) (declare (optimize (no-such-quality 3) (speed 3))) (list :g x))" out))
  (multiple-value-bind (fasl warningsp failurep) (compile-file path :verbose nil :print nil)
    (declare (ignore warningsp failurep))
    (load fasl)
    (prog1 (list (ouq-g 7))
      (delete-file path) (delete-file fasl))))
