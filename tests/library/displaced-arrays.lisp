;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Displaced arrays of any rank share cells with their target; bad
;;; requests and library preconditions signal catchable TYPE-ERRORs.
(let* ((v (vector 1 2 3 4 5 6 7))
       (a0 (make-array nil :displaced-to v :displaced-index-offset 2))
       (a2 (make-array '(2 3) :displaced-to v :displaced-index-offset 1)))
  (setf (aref a0) 30 (aref a2 1 2) 70)
  (list (aref a0) (aref a2 0 0) (aref a2 1 2) v (array-rank a0) (array-dimensions a2)))
(let* ((m (make-array '(3 3) :initial-contents '((1 2 3) (4 5 6) (7 8 9))))
       (d (make-array '(2 2) :displaced-to m :displaced-index-offset 4)))
  (setf (aref d 0 0) 50)
  (list (aref d 0 0) (aref d 1 1) (aref m 1 1)))
(let ((s (make-string 6 :initial-element #\a)))
  (setf (aref (make-array '(2 3) :element-type 'character :displaced-to s) 1 0) #\z)
  s)
(handler-case (make-array '(2 2) :displaced-to (vector 1 2)) (error () :too-small))
(handler-case (make-array 5 :displaced-to (vector 1 2)) (error () :too-small))
(handler-case (subseq "abc" 2 1) (error () :bad-bounds))
