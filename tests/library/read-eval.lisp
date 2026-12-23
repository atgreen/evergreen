;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; #. evaluates at read time through every reader entry point when
;;; *READ-EVAL* is true, and is refused when it is false.
(read-from-string "#.(+ 1 2)")
(read-from-string "(a #.(list 1 2) b)")
(with-input-from-string (s "#.(* 6 7)") (read s))
(with-input-from-string (s "(1 #.(+ 1 1) 3)") (read-preserving-whitespace s))
(let ((*read-eval* nil)) (handler-case (read-from-string "#.(+ 1 2)") (reader-error () :refused)))
(let ((*read-eval* nil)) (handler-case (with-input-from-string (s "#.(* 6 7)") (read s)) (reader-error () :refused)))
(let ((*package* (find-package :keyword))) (read-from-string "foo"))

;;; A live source load retains a closure and its lexical environment.
(defvar *read-value* nil)
(let* ((n 40) (fn (lambda () (incf n))))
  (setf *read-value* fn)
  (with-input-from-string (s "(defun captured-value () #.*read-value*)")
    (load s))
  (setf *read-value* nil)
  (list (eq (captured-value) fn) (funcall (captured-value)) (funcall fn)))
