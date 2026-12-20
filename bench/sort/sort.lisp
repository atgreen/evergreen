;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SORT and STABLE-SORT timings. Runs on EGCL and SBCL unchanged:
;;;   target/release/egcl < bench/sort/sort.lisp
;;;   sbcl --script bench/sort/sort.lisp
;;; Each line prints a case name and the best of five runs in microseconds.

(defvar *seed* 12345)
(defun next-random ()
  (setf *seed* (mod (+ (* *seed* 1103515245) 12345) 2147483648))
  (floor *seed* 4))

(defun make-input (n shape)
  (let ((v (make-array n)))
    (dotimes (i n v)
      (setf (aref v i) (case shape
                         (:random (mod (next-random) (max 1 (floor n 2))))
                         (:sorted i)
                         (:reversed (- n i)))))))

(defun time-case (name n reps thunk)
  (let ((best nil))
    (dotimes (r 5)
      (let ((start (get-internal-real-time)))
        (dotimes (k reps) (funcall thunk))
        (let ((us (/ (* 1000000 (- (get-internal-real-time) start))
                     (* reps internal-time-units-per-second))))
          (when (or (null best) (< us best)) (setf best us)))))
    (format t "~a n=~d ~,1f us~%" name n (float best))))

(defun check-sorted (seq key)
  (let ((v (coerce seq 'vector)))
    (dotimes (i (1- (length v)) t)
      (when (< (funcall key (aref v (1+ i))) (funcall key (aref v i)))
        (error "not sorted at ~d" i)))))

(defun run ()
  (dolist (n '(8 1000 100000))
    (let ((reps (max 1 (floor 200000 (* n (max 1 (ceiling (log n 2))))))))
      (dolist (shape '(:random :sorted :reversed))
        (let ((input (make-input n shape)))
          (check-sorted (sort (copy-seq input) #'<) #'identity)
          (check-sorted (sort (coerce input 'list) #'<) #'identity)
          (time-case (format nil "vector ~(~a~)" shape) n reps
                     (lambda () (sort (copy-seq input) #'<)))
          (time-case (format nil "list ~(~a~)" shape) n reps
                     (lambda () (sort (coerce input 'list) #'<)))
          (when (eq shape :random)
            (let ((pairs (map 'vector (lambda (x) (cons x x)) input)))
              (check-sorted (stable-sort (copy-seq pairs) #'< :key #'car) #'car)
              (time-case "vector random :key car" n reps
                         (lambda () (stable-sort (copy-seq pairs) #'< :key #'car))))))))))

(run)
