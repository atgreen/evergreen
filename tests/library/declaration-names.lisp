;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun try-declaration (name)
  (handler-case (eval `(locally (declare (,name)) :ok))
    (warning () :warning) (error () :error)))
(let ((name (gensym)))
  (list (try-declaration name)
        (progn (proclaim (list 'declaration name)) (try-declaration name))))
(defun declaration-conflict (kind declare-first)
  (let* ((name (gensym))
         (definition (ecase kind
                       (:type `(deftype ,name () 'integer))
                       (:class `(defclass ,name () ()))
                       (:condition `(define-condition ,name (condition) ()))
                       (:structure `(defstruct ,name x))))
         (declaration (list 'declaration name)))
    (if declare-first (proclaim declaration) (eval definition))
    (handler-case
        (progn (if declare-first (eval definition) (proclaim declaration)) nil)
      (error () t))))
(loop for kind in '(:type :class :condition :structure)
      collect (list (declaration-conflict kind t) (declaration-conflict kind nil)))
