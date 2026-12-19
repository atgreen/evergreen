;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun literal-path () #p"/dev/null")
  (defun path-graph () '#1=#(#2=#P"lib/λ.lisp" (#2# . #2#) #1#))
  (defun path-values ()
    (let* ((p (literal-path)) (g (path-graph)) (q (aref g 0))
           (direct #3=#p"shared") (nested '(#3#)))
      (dotimes (i 4300000) (locally (declare (special *sink*)) (setq *sink* (cons i nil))))
      (list (eq direct (car nested)) (pathnamep p) (namestring p) (eq p (literal-path))
            (namestring q) (eq q (car (aref g 1))) (eq q (cdr (aref g 1)))
            (eq g (aref g 2)) (eq g (path-graph))
            (namestring (read-from-string "#P\"tmp/foo\""))))))
(defmacro compile-paths () (list 'quote (path-values)))
(defun main () (values (compile-paths) (path-values)))
