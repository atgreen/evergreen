;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(egcl-cltl2:define-declaration cost (spec env)
  (values :declare (cons 'cost (second spec))))
(declaim (optimize (speed 2) (safety 1)))
(defun increment (x) (+ x 1))
(define-compiler-macro increment (&whole form x &environment env)
  (if (eq (cdr (assoc 'type (nth-value 2 (egcl-cltl2:variable-information x env))))
          'fixnum)
      (list '+ x (egcl-cltl2:declaration-information 'cost env))
      form))
(defmacro speed-level (&environment env)
  (second (assoc 'speed (egcl-cltl2:declaration-information 'optimize env))))
(defmacro preference (name &environment env)
  (if (eq 'notinline (cdr (assoc 'inline
                (nth-value 2 (egcl-cltl2:function-information name env)))))
      :no :yes))
(defun main (x)
  (declare (type fixnum x) (cost 4))
  (values (increment x)
          (let ((x 7)) (increment x))
          (locally (declare (notinline increment)) (preference increment))
          (preference increment)
          (locally (declare (optimize (speed 3))) (speed-level))
          (speed-level)))

(progn
  (declaim (special current))
  (defun read-current () current)
  (defun call-reader (current)
    (values (read-current) (let ((current 73)) (read-current)) (read-current))))
