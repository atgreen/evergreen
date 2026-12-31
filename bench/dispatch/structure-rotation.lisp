;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Run with target/release/egcl < bench/dispatch/structure-rotation.lisp
;;;; Nine distinct receivers in order miss an eight-entry FIFO every time.
(in-package :cl-user)

(progn
  (defgeneric rotation-rank (x))
  (defstruct rotation-0 v)
  (defmethod rotation-rank ((x rotation-0)) 1)
  (defstruct rotation-1 v)
  (defmethod rotation-rank ((x rotation-1)) 2)
  (defstruct rotation-2 v)
  (defmethod rotation-rank ((x rotation-2)) 3)
  (defstruct rotation-3 v)
  (defmethod rotation-rank ((x rotation-3)) 4)
  (defstruct rotation-4 v)
  (defmethod rotation-rank ((x rotation-4)) 5)
  (defstruct rotation-5 v)
  (defmethod rotation-rank ((x rotation-5)) 6)
  (defstruct rotation-6 v)
  (defmethod rotation-rank ((x rotation-6)) 7)
  (defstruct rotation-7 v)
  (defmethod rotation-rank ((x rotation-7)) 8)
  (defstruct rotation-8 v)
  (defmethod rotation-rank ((x rotation-8)) 9)
  nil)

(defun rotation-batch (count)
  (let ((items (list (make-rotation-0) (make-rotation-1) (make-rotation-2)
                     (make-rotation-3) (make-rotation-4) (make-rotation-5)
                     (make-rotation-6) (make-rotation-7) (make-rotation-8)))
        (total 0))
    (dotimes (i count)
      (dolist (item items)
        (incf total (rotation-rank item))))
    (unless (= total (* 45 count)) (error "Wrong result"))
    total))

(progn (rotation-batch 1000) nil)
(dotimes (i 5) (time (rotation-batch 10000)))
(format t "~&STRUCTURE-ROTATION-PASSED~%")
