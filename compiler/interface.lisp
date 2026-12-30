;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; In-memory only. Slots and literal indices belong to one linked unit.
(in-package #:egcl.xc)

;; The hosted driver installs the optimizing tiers it loads here.
(defvar *graph-check* nil)
(defvar *graph-emitter* nil)
(defvar *profile-receiver* nil)

(defstruct inline-export world origin slot revision body)

(defun retain-inline (s core slot origin revision)
  (when (eq 'inline (cdr (assoc (core-function-name core)
                                (environment-inlining (session-root s)) :test #'equal)))
    ;; Closed-unit return lowering is destructive. Retain the pre-link IR.
    (let ((copy (copy-core-function core)))
      (setf (core-function-operations copy) (copy-tree (core-function-operations core))
            (core-function-types copy) (copy-tree (core-function-types core))
            (core-function-notinline copy) (copy-list (core-function-notinline core))
            (core-function-tail-calls copy) (copy-list (core-function-tail-calls core)))
      (make-inline-export :world (session-world s) :origin origin :slot slot
                          :revision revision :body copy))))

(defun import-inline (s export slot revision linked)
  ;; Target symbol identity includes its package. Compare against the
  ;; linked definition before any destructive unit-level simplification.
  (let* ((body (inline-export-body export))
         (name (core-function-name body)))
    (when (and (eq (session-world s) (inline-export-world export))
               (= slot (inline-export-slot export))
               (= revision (inline-export-revision export))
               (equal name (core-function-name linked))
               (equalp body linked))
      (setf (gethash name (session-functions s)) t)
      (list slot (1+ slot) body))))
