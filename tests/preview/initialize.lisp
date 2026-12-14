;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defvar init-source:*value* (error "provider value already bound"))
(defparameter init-source:*value*
  (progn (push (init-source:peek) init-source:*order*) 14))

(eval-when (:compile-toplevel)
  (defvar *compile-only* 21)
  (defun current () *compile-only*))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *both* (list 3))
  (defvar *both* (error "dual initializer ran twice")))
(defmacro phase-values ()
  (push 4 *both*)
  (list 'quote (list (current) (let ((*compile-only* 22)) (current))
                     (current) *both* (boundp 'init-source:*value*))))

(defun main ()
  (let ((v (vector nil)) (i 0))
    (values (phase-values) *both* (boundp '*compile-only*)
            (boundp 'init-source:*absent*) init-source:*home*
            init-source:*order* (init-source:peek)
            (let ((init-source:*value* 16)) (init-source:peek))
            (init-source:peek)
            (push (progn (setf i (+ i 1)) i)
                  (svref v (progn (setf i (+ i 1)) 0)))
            i (svref v 0))))
