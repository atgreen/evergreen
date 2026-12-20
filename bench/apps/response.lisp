;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

;; Advance a one-pole filter through a constant input segment.
(defun gain (level factor) (* level factor))
(defun advance (samples level factor drive)
  (dotimes (i samples level)
    (setf level (+ (gain level factor) drive))))

(defun response (factor)
  (let ((level 0.0d0))
    (dolist (segment '((4096 1.0d0) (512 0.0d0) (3072 -0.5d0) (2048 0.75d0)) level)
      (setf level (advance (first segment) level factor
                           (* (- 1.0d0 factor) (second segment)))))))

(defun initial ()
  (unless (= (advance 200000 3 -1 5) 3)
    (error "Wrong integer recurrence")))

(defun run ()
  (dotimes (block 32)
    (unless (and (= (response 0.999d0) 0.5954167397105523d0)
                 (= (response 0.9999d0) 0.2225012042492604d0))
      (error "Incorrect filter response"))))
