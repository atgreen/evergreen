;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Warm cross-compiler emission from prebuilt core. Keep I/O off the clock.
(load (second sb-ext:*posix-argv*))
(load "compiler/core.lisp")
(load (third sb-ext:*posix-argv*))
(in-package #:egcl.abi)

(defun workload (id)
  `((1 :constant 1 ,id)
    ,@(loop for op from 2 to 28 collect (list op :fixnum-add 0 0 1 'slow))
    (29 :poll) (30 :return 0) (31 :label slow) (32 :numeric-failure)))

(defun nanos (&optional (clock sb-unix:clock-monotonic))
  (multiple-value-bind (s ns) (sb-unix:clock-gettime clock)
    (+ (* s 1000000000) ns)))

(let* ((count 10000)
       (cores (coerce (loop for id from 1 to count collect (workload id)) 'vector))
       (objects (make-array count))
       (times (make-array count :element-type '(unsigned-byte 64))))
  (dotimes (i 500) (emit-baseline (1+ i) 1 1 2 (aref cores i)))
  (sb-ext:gc :full t)
  (let ((reference nil) (elapsed 0) (cpu 0) (consed 0) (runs 0))
    (loop until (>= elapsed 200000000) do
      (let ((allocated (sb-ext:get-bytes-consed)) (cpu-start (nanos 2)) (start (nanos)))
        (dotimes (i count)
          (let ((before (nanos)))
            (setf (aref objects i) (emit-baseline (1+ i) 1 1 2 (aref cores i))
                  (aref times i) (- (nanos) before))))
        (incf elapsed (- (nanos) start))
        (incf cpu (- (nanos 2) cpu-start))
        (incf consed (- (sb-ext:get-bytes-consed) allocated))
        (incf runs))
      (if reference
          (assert (equalp reference objects))
          (setf reference (copy-seq objects))))
    (format t "~D ~D ~D ~D~%" runs elapsed cpu consed))
  (with-open-file (out (fourth sb-ext:*posix-argv*) :direction :output
                       :element-type '(unsigned-byte 8) :if-exists :supersede)
    (loop for obj across objects for ns across times
          do (loop for x in (list ns (length obj))
                   do (dotimes (i 8) (write-byte (ldb (byte 8 (* 8 i)) x) out)))
             (write-sequence obj out))))
