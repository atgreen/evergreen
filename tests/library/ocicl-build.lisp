;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Forms the ocicl build needs at the REPL: DEFSTRUCT (:TYPE LIST) (zip),
;;; #'FUNCALL and #'NOT (cl-utilities), and #+ in a list read by a copied
;;; readtable (cl-interpol under ocicl.lisp).
(defstruct (ob-info (:type list)) low high width)
(let ((b (make-ob-info :low 1 :high 9 :width 4))) (setf (ob-info-high b) 7) (list b (ob-info-width b) (copy-ob-info b)))
(list (mapcar #'funcall (list #'car #'cdr) '((1 2) (3 4))) (mapcar #'not '(nil 1)) (funcall #'funcall #'+ 1 2))
(list (with-input-from-string (s "a #+(or)(foo) b)") (read-delimited-list #\) s)) (with-input-from-string (s "#+(or)(x))") (read-delimited-list #\) s)) (with-input-from-string (s "#-(or)(x))") (read-delimited-list #\) s)))
(let ((*readtable* (copy-readtable))) (set-dispatch-macro-character #\# #\? (lambda (s c n) (declare (ignore c n)) (list :q (read s t nil t)))) (read-from-string "(a (#+(or) (foo #'bar)) #?x #-(or) e b)"))
