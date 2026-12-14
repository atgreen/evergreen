;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run from the repository root. Use the same inputs for both revisions.
(load "bench/allocator/setup.lisp")
(in-package #:egcl.xc)

(defun allocator-cpu-ns ()
  (multiple-value-bind (s ns) (sb-unix:clock-gettime 2)
    (+ (* s 1000000000) ns)))

(defun measure-assignments (core name target &optional (batch 100))
  ;; Selection and liveness are outside the timer. Include assignment,
  ;; edge moves, recovery recipes, verification and any intervening GC.
  (let* ((machine (build-live-machine core 366 1 :target target :guard-fixnums t))
         (bank (subseq (register-bank target) 0 2))
         (one (assign-machine machine :bank bank))
         (count 0) (spills 0))
    (dotimes (i batch) (assign-machine machine :bank bank))
    (sb-ext:gc :full t)
    (let ((bytes (sb-ext:get-bytes-consed)) (start (allocator-cpu-ns)))
      (loop do (dotimes (i batch)
                 (incf spills (assignment-spill-count (assign-machine machine :bank bank))))
               (incf count batch)
            until (>= (- (allocator-cpu-ns) start) 100000000))
      (let ((elapsed (- (allocator-cpu-ns) start))
            (allocated (- (sb-ext:get-bytes-consed) bytes)))
        (assert (= spills (* count (assignment-spill-count one))))
        (format t "~A,~A,~D,~D,~D,~D~%" name target count elapsed allocated spills)))))

(dolist (target '(:x64 :arm64))
  (let ((case (fourth sb-ext:*posix-argv*)))
    (cond ((equal "chain" case) (measure-assignments (integer-chain 128) "chain" target 4))
          ((equal "reuse" case) (measure-assignments (single-reuse-core) "reuse" target))
          (t (measure-assignments (single-pressure-core) "single" target))))
  (measure-assignments
   (make-core-function :arity 4 :homes 8
     :operations '((1 :add 4 0 1) (2 :sub 5 2 3) (3 :add 6 5 5)
                   (4 :add 7 4 6) (5 :add 5 7 4) (6 :poll)
                   (7 :add 6 5 4) (8 :return 6 7 4)))
   "integer" target))
