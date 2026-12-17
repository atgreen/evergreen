;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Standard symbols added for the ANSI symbol census: REMOVE-METHOD,
;;; ADD-METHOD, *BREAK-ON-SIGNALS* and *MACROEXPAND-HOOK*.
(progn (defgeneric clsym-gf (x))
       (defmethod clsym-gf ((x integer)) (list :integer (call-next-method)))
       (defmethod clsym-gf ((x t)) :t)
       (clsym-gf 1))
(let ((m (find-method #'clsym-gf '() (list (find-class 'integer)))))
  (list (eq (remove-method #'clsym-gf m) #'clsym-gf) (clsym-gf 1)
        (eq (add-method #'clsym-gf m) #'clsym-gf) (clsym-gf 1)
        (progn (remove-method #'clsym-gf m) (remove-method #'clsym-gf m) (clsym-gf 1))))
(list *break-on-signals* (eq *macroexpand-hook* 'funcall))
(let ((*break-on-signals* 'warning)) (handler-case (signal 'simple-condition) (condition () :not-a-warning)))
(list (find-symbol "PROG2" "CL") (nth-value 1 (find-symbol "WITH-HASH-TABLE-ITERATOR" "CL")))
