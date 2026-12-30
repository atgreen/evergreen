;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; COMPILE-FILE's second and third values: any warning, and any warning
;;; other than a STYLE-WARNING (GitHub #670, ANSI COMPILE-FILE.2/.2A).
(flet ((compile-with (body)
         (let ((path (merge-pathnames "egcl-compile-file-warnings.lisp")))
           (with-open-file (out path :direction :output :if-exists :supersede)
             (write-string body out))
           (multiple-value-bind (fasl warnings failure)
               ;; Unmuffled (SBCL does not count muffled ones); the text is discarded.
               (let ((*error-output* (make-broadcast-stream)))
                 (compile-file path :verbose nil :print nil))
             (prog1 (list (not (null fasl)) warnings failure)
               (delete-file path)
               (when fasl (delete-file fasl)))))))
  (list (compile-with "(defun cfw-a () 1)")
        (compile-with "(defun cfw-b () 1) (eval-when (:compile-toplevel) (warn 'style-warning))")
        (compile-with "(defun cfw-c () 1) (eval-when (:compile-toplevel) (warn \"plain\"))")))
