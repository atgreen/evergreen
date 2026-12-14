;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Linux CLOCK_MONOTONIC (1) or CLOCK_THREAD_CPUTIME_ID (3).
(in-package #:cl-user)
(defvar *probe-clock* 1)
(defvar *times* (make-hash-table))
(defvar *calls* (make-hash-table))
(defvar *parent* 'other)
(defvar *since* nil)
(defvar *collections* 0)
(defvar *load-collections* 0)
(defvar *loading* nil)

(defun switch-phase (next)
  (multiple-value-bind (seconds ns) (sb-unix:clock-gettime *probe-clock*)
    (let ((now (+ (* seconds 1000000000) ns)))
      (when *since* (incf (gethash *parent* *times* 0) (- now *since*)))
      (setf *since* now *parent* next))))

(defun wrap-phase (name phase)
  (sb-int:encapsulate
   name 'babel
   (lambda (original &rest args)
     (let ((parent *parent*) (*loading* (or *loading* (eq phase 'load))))
       (switch-phase phase)
       (incf (gethash phase *calls* 0))
       (unwind-protect (apply original args) (switch-phase parent))))))

(defun setup-phases (detail clock)
  (setf *probe-clock* clock)
  (wrap-phase 'sb-fasl::load-as-fasl 'load)
  (when detail
    (mapc (lambda (row) (apply #'wrap-phase row))
          '((asdf:make-plan plan) (asdf:perform-plan execute)
            (asdf:perform-with-restarts perform)
            (asdf:load-asd asd)
            (asdf:initialize-source-registry registry)
            (asdf:initialize-output-translations translations)
            (asdf/plan::compute-action-status status)
            (asdf/session:get-file-stamp stamp)
            (sb-fasl::fop-funcall* fop_call))))
  (push (lambda () (incf *collections*) (when *loading* (incf *load-collections*)))
        sb-ext:*after-gc-hooks*))

(defun timed-babel ()
  (clrhash *times*)
  (clrhash *calls*)
  (setf *collections* 0 *load-collections* 0 *since* nil)
  (let ((gc sb-ext:*gc-run-time*))
    (switch-phase 'other)
    (multiple-value-prog1 (asdf:load-system :babel)
      (switch-phase 'done)
      (setf *since* nil)
      (format *error-output* "request.gc_cpu ~D ~D~%request.gc_inside 0 ~D~%"
              (round (* 1000000000 (- sb-ext:*gc-run-time* gc)) internal-time-units-per-second)
              *collections* *load-collections*)
      (maphash (lambda (key ns)
                 (format *error-output* "request.~(~A~) ~D ~D~%" key ns (gethash key *calls* 0)))
               *times*))))
