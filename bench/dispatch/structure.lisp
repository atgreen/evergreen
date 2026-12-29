;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Run with target/release/egcl < bench/dispatch/structure.lisp
;;;; or sbcl --no-sysinit --no-userinit --script
;;;; bench/dispatch/structure.lisp
;;;; Each timed call makes 100,000 structure-row lookups across three
;;;; workload types registered beside 16 others.
(in-package :cl-user)

(progn
  (defgeneric structure-rank (x))
  (defstruct (rank-base (:copier nil)) id)
  (defstruct (rank-left (:include rank-base) (:copier nil)) left)
  (defstruct (rank-right (:include rank-base) (:copier nil)) right)
  (defmethod structure-rank ((x t)) 0)
  (defmethod structure-rank ((x rank-base)) 1)
  (defmethod structure-rank ((x rank-left)) 2)
  (defmethod structure-rank ((x rank-right)) 3)
  (defstruct (filler-0 (:copier nil)) v)
  (defstruct (filler-1 (:copier nil)) v)
  (defstruct (filler-2 (:copier nil)) v)
  (defstruct (filler-3 (:copier nil)) v)
  (defstruct (filler-4 (:copier nil)) v)
  (defstruct (filler-5 (:copier nil)) v)
  (defstruct (filler-6 (:copier nil)) v)
  (defstruct (filler-7 (:copier nil)) v)
  (defstruct (filler-8 (:copier nil)) v)
  (defstruct (filler-9 (:copier nil)) v)
  (defstruct (filler-10 (:copier nil)) v)
  (defstruct (filler-11 (:copier nil)) v)
  (defstruct (filler-12 (:copier nil)) v)
  (defstruct (filler-13 (:copier nil)) v)
  (defstruct (filler-14 (:copier nil)) v)
  (defstruct (filler-15 (:copier nil)) v)
  nil)

(defun structure-batch (count)
  (let ((left (make-rank-left :id 1 :left 2))
        (right (make-rank-right :id 3 :right 4))
        (base (make-rank-base :id 5))
        (total 0))
    (dotimes (i count)
      (incf total (structure-rank left))
      (incf total (structure-rank right))
      (incf total (structure-rank base))
      (unless (eq (type-of left) 'rank-left)
        (error "Wrong type-of"))
      (incf total (if (typep base 'rank-base) 1 0)))
    (unless (= total (* 7 count)) (error "Wrong result"))
    total))

(progn (structure-batch 1000) nil)
(dotimes (i 5) (time (structure-batch 20000)))
(format t "~&STRUCTURE-DISPATCH-PASSED~%")
