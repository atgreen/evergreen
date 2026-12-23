;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(loop for name in '(defstruct defun lambda setf multiple-value-bind dotimes)
      collect (functionp (macro-function name)))
(let ((fn (macro-function 'defstruct)))
  (list (handler-case (funcall fn) (program-error () :too-few))
        (handler-case (funcall fn '(defstruct s x) nil nil) (program-error () :too-many))))
(progn (eval (funcall (macro-function 'defstruct) '(defstruct expanded-record x) nil))
       (expanded-record-x (make-expanded-record :x 17)))
(multiple-value-bind (expansion changed) (macroexpand-1 '(lambda (x) (+ 1 x)))
  (list changed (funcall (eval expansion) 6)))
(multiple-value-bind (expansion changed) (macroexpand '(multiple-value-bind (x y) (values 4 5) (+ x y)))
  (list changed (eval expansion) (nth-value 1 (macroexpand-1 expansion))))
(let ((form (funcall (macro-function 'setf) '(setf (car x) 4) nil)))
  (eval `(let ((x (list 1))) ,form x)))
