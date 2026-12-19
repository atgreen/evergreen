;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; iterate's DEFCONST defines a constant below top level at compile
;;; time: (eval-when (...) (unless (boundp 'x) (defconstant x ...))).
;;; Later references are not undefined variables, so COMPILE-FILE does not
;;; report failure, which ASDF turns into an error. tests/ports/run.sh
;;; expects COMPILE-TIME-CONSTANTS-PASS.
(defpackage :compile-time-constants-test (:use :cl))
(in-package :compile-time-constants-test)
(defvar *source* "target/compile-time-constants-source.lisp")
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :ctc-probe (:use :cl))
(in-package :ctc-probe)
(defmacro defconst (name value)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (unless (boundp ',name) (defconstant ,name ,value))))
(defconst fill-col 77)
(defun width () (* 2 fill-col))
" out))
(let ((failure (nth-value 2 (compile-file *source* :output-file (merge-pathnames "target/compile-time-constants.fasl")))))
  (load "target/compile-time-constants.fasl")
  (delete-file *source*)
  (delete-file "target/compile-time-constants.fasl")
  (if (and (not failure) (eql (funcall (find-symbol "WIDTH" "CTC-PROBE")) 154))
      (format t "COMPILE-TIME-CONSTANTS-PASS~%")
      (format t "COMPILE-TIME-CONSTANTS-FAIL ~S~%" failure)))
