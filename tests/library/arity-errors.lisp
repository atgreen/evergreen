;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A wrong argument count signals a PROGRAM-ERROR in the caller's
;;; context (CLHS 3.5.1.2, 3.5.1.3) instead of ending the process.
(progn (defun arity-two (a b) (list a b)) t)
(handler-case (funcall (lambda (x) x)) (program-error () :caught))
(handler-case (apply #'cons '(1)) (program-error () :caught))
(handler-case (funcall #'arity-two 1 2 3) (program-error () :caught))
(handler-case (funcall (lambda (x &optional y) (list x y)) 1 2 3) (program-error () :caught))
(typep (nth-value 1 (ignore-errors (funcall #'arity-two 1))) 'program-error)
(loop repeat 500 count (handler-case (funcall #'arity-two 1) (program-error () t)))
(let ((log nil))
  (handler-case (unwind-protect (funcall #'arity-two 1) (push :cleanup log))
    (error () (push :handled log)))
  log)
(restart-case (handler-bind ((program-error (lambda (c) (declare (ignore c)) (invoke-restart 'use 42))))
                (funcall #'arity-two 1))
  (use (v) v))
;; A collection while the handler runs must not disturb the caller's frame.
(let ((keep (list 1 2 3)))
  (handler-bind ((program-error (lambda (c) (declare (ignore c))
                                  (let ((l nil)) (dotimes (i 200000) (push (make-list 3) l)) (length l)))))
    (handler-case (funcall #'arity-two 1) (program-error () (reverse keep)))))
