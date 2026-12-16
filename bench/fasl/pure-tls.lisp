;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Pipe into a fresh REPL with a warm cache. Count ASDF actions separately
;;; from the time spent finding systems and computing the load plan.
(require :asdf)
(defvar *load-ticks* 0)
(defvar *source-count* 0)
(defvar *build-count* 0)

(defmethod asdf:perform :around ((op asdf:load-op) (c asdf:cl-source-file))
  (let ((t0 (get-internal-real-time)))
    (multiple-value-prog1 (call-next-method)
      (incf *load-ticks* (- (get-internal-real-time) t0))
      (incf *source-count*))))

(defmethod asdf:perform :around ((op asdf:compile-op) (c asdf:cl-source-file))
  (incf *build-count*)
  (call-next-method))

(let ((t0 (get-internal-real-time)))
  (asdf:load-system :pure-tls)
  (list :elapsed (- (get-internal-real-time) t0) :load *load-ticks*
        :files *source-count* :compiled *build-count* :units internal-time-units-per-second))
