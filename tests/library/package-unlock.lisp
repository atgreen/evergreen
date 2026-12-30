;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; WITHOUT-PACKAGE-LOCKS and WITH-UNLOCKED-PACKAGES (eg2-eac7): code in
;;; either may redefine a COMMON-LISP function, at the REPL and from a
;;; compiled file, as ACL2 does to make case conversion ASCII-only. The
;;; lock holds again outside, also for a definition nested in other
;;; code. Compiled calls and #' then reach the new definition (eg2-3u6m).
;;; New symbols may be interned in and read from COMMON-LISP, as ACL2
;;; interns CAR$INLINE. ED is redefined and then restored. Compared with
;;; SB-EXT.
#+sbcl (progn (defpackage :egcl-ext (:use) (:import-from :sb-ext #:without-package-locks #:with-unlocked-packages) (:export #:without-package-locks #:with-unlocked-packages)) t)
#-sbcl t
(progn (defparameter *pu-ed* (fdefinition 'cl:ed)) t)
(handler-case (progn (eval '(defun cl:ed (&optional x) (list :ed x))) :defined) (error () :locked))
(progn (egcl-ext:without-package-locks (defun cl:ed (&optional x) (list :ed x))) (funcall (quote ed) "a"))
(progn (egcl-ext:with-unlocked-packages ("COMMON-LISP") (defun cl:ed (&optional x) (list :again x))) (funcall (quote ed) "b"))
(handler-case (progn (eval '(egcl-ext:with-unlocked-packages ("CL-USER") (defun cl:ed (&optional x) x))) :defined) (error () :locked))
(let ((path (merge-pathnames "egcl-package-unlock-test.lisp")))
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string "(egcl-ext:without-package-locks (defun cl:ed (&optional x) (list :file x)))" out))
  (load (compile-file path :verbose nil :print nil))
  (prog1 (list (funcall (quote ed) "c")
               (handler-case (progn (eval '(defun cl:ed (&optional x) x)) :defined) (error () :locked)))
    (delete-file path)
    (delete-file (compile-file-pathname path))))
(let ((unlock t)) (when unlock (egcl-ext:without-package-locks (defun cl:ed (&optional x) (list :nested x)))) (funcall 'ed "d"))
(handler-case (let ((go t)) (when go (defun cl:ed (&optional x) x)) :defined) (error () :locked))
(progn (defun pu-call-ed () (ed "e")) (list (pu-call-ed) (funcall #'ed "f") (mapcar #'ed '("g"))))
(progn (egcl-ext:without-package-locks (setf (fdefinition 'cl:ed) *pu-ed*)) (eq (fdefinition 'cl:ed) *pu-ed*))
(handler-case (progn (intern (copy-seq "PU-NEW-SYMBOL") "COMMON-LISP") :interned) (error () :locked))
(let ((s (egcl-ext:with-unlocked-packages ("COMMON-LISP") (intern (copy-seq "PU-NEW-SYMBOL") "COMMON-LISP"))))
  (list (symbol-name s) (package-name (symbol-package s))
        (eq s (egcl-ext:without-package-locks (read-from-string "common-lisp::pu-new-symbol")))))
