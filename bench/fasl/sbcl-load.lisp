;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run in a disposable, ASDF-ready SBCL process. Time outermost loads
;;; including all FOPs and initializers. Report GC CPU separately.
(in-package #:cl-user)

(defvar *loading-fasl* nil)
(defvar *fasl-count* 0)
(defvar *fasl-ticks* 0)
(defvar *fasl-gcs* 0)
(defvar *request-gcs* 0)

(defun measure-fasl (original stream verbose print)
  (incf *fasl-count*)
  (if *loading-fasl*
      (funcall original stream verbose print)
      (let ((*loading-fasl* t)
            (start (get-internal-real-time)))
        (multiple-value-prog1 (funcall original stream verbose print)
          (incf *fasl-ticks* (- (get-internal-real-time) start))))))

(defun measure-babel ()
  (sb-int:encapsulate 'sb-fasl::load-as-fasl 'babel #'measure-fasl)
  (push (lambda () (incf *request-gcs*) (when *loading-fasl* (incf *fasl-gcs*)))
        sb-ext:*after-gc-hooks*)
  (let ((gc-start sb-ext:*gc-run-time*)
        (start (get-internal-real-time)))
    (multiple-value-prog1 (asdf:load-system :babel)
      (format *error-output* "~&BABEL-PROBE ~D,~D,~D,~D,~D,~D,~D~%"
              internal-time-units-per-second (- (get-internal-real-time) start)
              *fasl-count* *fasl-ticks* *request-gcs* *fasl-gcs*
              (- sb-ext:*gc-run-time* gc-start)))))
