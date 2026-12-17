;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Exercise the same header state and Lisp source on both targets.
(in-package #:egcl.xc)
(defparameter *osr-test-path* *load-truename*)

(defun rest-caller-operations ()
  '((1 :save-values 1) (2 :constant 2 10)
    (3 :save-call nil 0 2 0 1 2 2 2 2 2)
    (4 :bind-values 3 4) (5 :bind-values 5) (6 :return 3 4 5)))

(defun packet-loop-core ()
  (make-core-function :arity 3 :homes 8 :operations
    '((1 :save-values 2) (2 :constant 2 0) (3 :constant 3 0)
      (4 :constant 4 0) (5 :constant 5 1) (6 :bind-special 5 0)
      (7 :label head) (8 :add 3 3 5) (9 :add 4 4 1)
      (10 :branch-eq 3 0 done) (11 :jump head) (12 :label done)
      (13 :poll) (14 :bind-values 6) (15 :read-special 7 0)
      (16 :unbind-special) (17 :return 3 4 6 7))))

(defun nested-loop-core ()
  (let ((session (new-session)))
    (with-input-from-string (in "(defun counted (n m x)
                 (dotimes (i n (values i x))
                   (dotimes (j m) (+ x j))))")
      (lower-seed session (read-target (session-world session) in) nil))))

(defun protected-loop-caller (suspended)
  ;; Keep a caller packet across CATCH. THROW delivers either the loop
  ;; result or the original arguments while cleanup runs the loop.
  (make-core-function :arity 3 :homes 10 :operations
    `((1 :constant 3 0) (2 :bind-special 3 0) (3 :save-values 2)
      (4 :push-catch 2 done) (5 :push-cleanup cleanup)
      ,(if suspended '(6 :save-values 0 1 2) '(6 :save-call nil 0 0 1 2))
      (7 :throw 2)
      (8 :label cleanup)
      ,@(when suspended '((9 :call 4 0 0 1 2)))
      (10 :read-special 4 0) (11 :constant 5 1) (12 :add 4 4 5)
      (13 :write-special 4 0) (14 :end-cleanup)
      (15 :label done) (16 :bind-values 6 7 8) (17 :bind-values 9)
      ,@(when (eq suspended :retry) '((21 :call 4 0 0 1 2)))
      (18 :read-special 4 0) (19 :unbind-special) (20 :return 6 7 8 9 4))))

(defun recursive-loop-core ()
  (make-core-function :arity 2 :homes 6 :operations
    '((1 :constant 2 0) (2 :constant 3 1) (3 :branch-eq 0 2 ready)
      (4 :sub 4 0 3) (14 :sub 5 1 3) (5 :save-call nil 0 4 5) (6 :bind-values 5)
      (7 :label ready) (8 :label head) (9 :add 2 2 3)
      (10 :branch-eq 2 1 done) (11 :jump head) (12 :label done)
      (13 :return 0 2))))

(defun local-loop-core (&optional (source "preview/protected.lisp") (skip 0))
  (let ((session (new-session)))
    (with-open-file (in (merge-pathnames source *osr-test-path*))
      (loop repeat skip do (read-target (session-world session) in))
      (lower-seed session (read-target (session-world session) in) nil))))

;; A proven-dead ordinary edge must not suppress an alternate entry.
;; The imported value can also reach the ordinary exit through the join.
(let ((core (make-core-function :arity 0 :homes 3 :operations
             '((1 :constant 0 2) (2 :constant 1 1) (3 :exit-ge 0 1 done)
               (4 :label head) (5 :exit-ge 0 1 done)
               (6 :constant 2 1) (7 :add 0 0 2) (8 :jump head)
               (9 :label done) (10 :add 2 0 1) (11 :return 2)))))
  (multiple-value-bind (cfg loops) (build-loop-ssa core 90 1)
    (let* ((normal (analyze-ranges cfg))
           (alternate (analyze-ranges cfg :unknown-entries (mapcar #'natural-loop-header loops)))
           (header (first (bb-instructions (natural-loop-header (first loops)))))
           (exit (loop for b in (cfg-blocks cfg)
                       thereis (find 10 (bb-instructions b) :key #'instruction-id))))
      (assert (not (nth-value 1 (gethash header (range-analysis-inputs normal)))))
      (assert (nth-value 1 (gethash header (range-analysis-inputs alternate))))
      (assert (= 3 (gethash exit (range-analysis-constants normal))))
      (assert (not (gethash exit (range-analysis-safe alternate)))))))

;; The original entry fixes the bias at two. A header import can supply
;; any tagged word. Only the signed test and the literal inside the loop
;; can justify the unchecked increment in the OSR version.
(let ((core (make-core-function :arity 1 :homes 5 :operations
             '((1 :constant 1 0) (2 :constant 2 2)
               (3 :label head) (4 :poll) (5 :exit-ge 1 0 done)
               (6 :constant 3 1) (7 :add 4 2 3) (8 :add 1 1 3)
               (9 :jump head) (10 :label done) (11 :return 1 2)))))
  (dolist (target '(:x64 :arm64))
    (let ((normal (build-assigned-machine core 91 1 :target target :guard-fixnums t))
          (alternate (build-osr-machine core 91 1 target (register-bank target))))
      (flet ((opcode (machine id)
               (machine-op-opcode (gethash id (machine-function-sites machine)))))
        ;; Only the original entry can fold the sum. On x86-64 the
        ;; resulting literal has no users and dies before allocation.
        (assert (eq :literal (opcode (build-selected-ssa core 91 1 :target target
                                                        :guard-fixnums t) 7)))
        (assert (eq (if (eq target :x64) :dead :literal) (opcode normal 7)))
        (assert (eq :guard-add (opcode alternate 7)))
        (assert (eq :add (opcode alternate 8)))))))
