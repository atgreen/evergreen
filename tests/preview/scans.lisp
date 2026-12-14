;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (special *visits*))
(defun project (pair)
  (setf *visits* (+ *visits* 1))
  (car pair))
(defun matches (item key)
  (eq item (+ key 1)))
(defun main ()
  (let* ((*visits* 0)
         (pairs '((1 . :a) (2 . :b) (2 . :c) (3 . :d)))
         (v (make-array 4 :fill-pointer 2 :initial-element 2))
         (order 0))
    (values
     (cdr (find 3 pairs :key #'project :test #'matches)) *visits*
     (count 3 pairs :test 'matches :key 'project) *visits*
     (funcall #'position 3 pairs :key #'project :test #'matches) *visits*
     (count-if #'oddp '(-3 -2 1 4)) (find-if #'evenp '(-3 -2 1 4))
     (position-if #'oddp v) (count 2 v)
     (position #\λ "aλ😀") (find-if #'characterp "aλ😀")
     (count (progn (setf order 1) 2) (progn (setf order (+ order 2)) v)) order
     (find-if #'null '(nil t)) (count-if #'null nil)
     (car (car pairs)))))

(defun visit-nil (x)
  (setf *visits* (+ *visits* 1))
  (null x))

(defun stop-on-nil ()
  (let ((*visits* 0))
    (values (find-if #'visit-nil '(1 nil nil)) *visits*)))
