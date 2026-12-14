;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun literal-string () "result")
(defun main ()
  "A docstring may precede declarations."
  (declare (optimize (speed 1)))
  (let ((lo -4611686018427387904) (hi 4611686018427387903))
    (values
     (literal-string)
     (list (< lo -1 0 hi) (> hi 0 -1 lo) (>= hi hi 0) (<= lo lo 0)
           (< lo lo) (> hi hi) (= lo lo hi) (= 3 3 3) (< 1) (zerop 0))
     (search "xλa" "bλaλa" :start1 1 :start2 1 :from-end t)
     (search "λa" "bλaλa" :end2 4 :from-end t)
     (search '(0 1 2 3) (vector 2 1 2 1 2) :start1 1 :end1 3 :start2 2)
     (search (vector 1 1) '(1 1 1) :from-end t)
     (search '((2) (3)) '((0) (2) (3)) :key #'car)
     (search '(2 3) '(1 3 4) :test #'<)
     (search '(2 3) '(2 3 4) :test-not #'eql)
     (search nil "abc" :start2 1)
     (search "" '(1 2 3) :from-end t :end2 2)
     (search "long" "abc")
     (search '(1 2) '(2 1)))))
