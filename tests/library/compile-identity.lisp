;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let* ((x (copy-seq "abc")) (y (copy-seq x))
       (fn (compile nil `(lambda () (list ,x ,x ,y))))
       (result (funcall fn)))
  (list (eq x (first result)) (eq (first result) (second result))
        (eq (first result) (third result)) (eq y (third result))))
(defconstant symbol-macro-constant nil)
(defvar *symbol-macro-special* nil)
(defun bad-symbol-macro (name declaration)
  (handler-case (eval `(symbol-macrolet ((,name 5)) ,@declaration :bad))
    (program-error () :program-error) (error () :wrong-error)))
(list (bad-symbol-macro 'x '((declare (special x))))
      (bad-symbol-macro 'symbol-macro-constant nil)
      (bad-symbol-macro '*symbol-macro-special* nil))
