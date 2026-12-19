;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Warm a binary generic whose second parameter has no specializers.
;;; Reuse must still check keywords, call the next method and observe
;;; a new method that distinguishes two values of the same class.
(progn (defgeneric receiver-route (x y &key)) t)
(progn (defmethod receiver-route (x y &key) (declare (ignore x)) (list :default y)) t)
(progn (defmethod receiver-route ((x function) y &key tag) (list tag (funcall x y) (call-next-method))) t)
(defun exercise-route (x y &rest keys) (apply #'receiver-route x y keys))
(loop repeat 6 collect (exercise-route #'identity 7))
(exercise-route #'identity "abc" :tag :text)
(handler-case (exercise-route #'identity 8 :bad t) (error () :rejected))
(exercise-route :plain 7)
(progn (defmethod receiver-route ((x function) (y (eql 7)) &key tag) (list :seven tag (call-next-method))) t)
(mapcar (lambda (x) (exercise-route #'identity x :tag :new)) '(7 8 7 8))
