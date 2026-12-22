;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; LET* self-bindings must see outer values and restore them on both exits.
(defparameter *current-a* 10)
(defparameter *current-b* 20)
(defparameter *current-c* 30)
(defun current-scope (exit) (let* ((*current-a* *current-a*) (*current-b* *current-b*) (*current-c* *current-c*)) (incf *current-a*) (incf *current-b*) (incf *current-c*) (when exit (throw 'away (values *current-a* *current-c*))) (+ *current-a* *current-b* *current-c*)))
(loop repeat 5000 sum (current-scope nil))
(let ((*current-a* 100)) (list (current-scope nil) (multiple-value-list (catch 'away (current-scope t))) *current-a* *current-b* *current-c*))
(list (current-scope nil) *current-a* *current-b* *current-c*)
(progn (setf *current-b* 200) (list (current-scope nil) *current-b*))
;;; An unbound later name must run its handler inside the earlier binding.
(defvar *current-missing*)
(defun current-failure () (let* ((*current-a* *current-a*) (*current-missing* *current-missing*)) *current-a*))
(list (catch 'escaped (handler-bind ((unbound-variable (lambda (c) (declare (ignore c)) (setf *current-a* 999) (throw 'escaped *current-a*)))) (current-failure))) *current-a* (boundp '*current-missing*))
;;; A lexical initializer and a local SPECIAL declaration need the usual LET* rules.
(let ((outer 77)) (let* ((outer outer) (*current-a* *current-a*)) (declare (special outer)) (list outer *current-a*)))
