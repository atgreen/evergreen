;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; COUNT, FIND and POSITION and their -IF forms through function objects,
;; so the library entries run rather than the compiler macros.
(mapcar (lambda (f) (funcall f 2 '(1 2 3 2) :test #'<)) (list #'count #'find #'position))
(mapcar (lambda (f) (funcall f 2 #(1 2 3 2) :test-not #'eql :from-end t)) (list #'count #'find #'position))
(mapcar (lambda (f) (funcall f #\B "abcb" :key #'char-upcase :start 2)) (list #'count #'find #'position))
(mapcar (lambda (f) (funcall f 'b (vector 'a 'b 'c 'b) :end 3)) (list #'count #'find #'position))
(mapcar (lambda (f) (funcall f #'evenp '(1 2 3 4) :from-end t)) (list #'count-if #'find-if #'position-if))
(mapcar (lambda (f) (funcall f #'plusp #(-1 0 1 2) :key #'1- :start 1 :end 3)) (list #'count-if #'find-if #'position-if))
(mapcar (lambda (f) (funcall f #'oddp '())) (list #'count-if #'find-if #'position-if))
(mapcar (lambda (f) (handler-case (funcall f 1 '(1) :start 2) (error () :error))) (list #'count #'find #'position))
(mapcar (lambda (f) (handler-case (funcall f #'oddp #(1) :end 2) (error () :error))) (list #'count-if #'find-if #'position-if))
