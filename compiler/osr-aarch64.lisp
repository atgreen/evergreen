;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux AArch64 in the EGC1 format. Load
;;; after osr.lisp and assigned-aarch64.lisp. The T1 checkpoint at a
;;; loop header returns the address of an entry stub in the assigned
;;; body. The stub resizes the frame, imports the header's values from
;;; canonical homes into their assigned registers or spills, and enters
;;; the loop.
(in-package #:egcl.xc)

(defun emit-osr-entry-aarch64 (c load store edge homes spills minimum)
  ;; All copies read canonical homes and write disjoint registers or
  ;; fresh spills. Initialize even dead spill slots for the next poll.
  (push (list (osr-edge-site edge) 4 (egcl.abi::pc c)) (egcl.abi::body-code-resumes c))
  (egcl.abi::a64-movz c 0 homes)                        ; MOVZ X0,HOMES
  (check-type (osr-edge-depth edge) (unsigned-byte 16))
  (egcl.abi::a64-movz c 9 (osr-edge-depth edge))        ; MOVZ X9,DEPTH
  (resize-assigned-frame-aarch64 c (+ homes spills) minimum)
  (dotimes (i spills) (funcall store (+ homes i) egcl.abi::+a64-zr+))
  (loop for ((kind dest) home) in (osr-edge-imports edge) do
    (ecase kind
      (:reg (funcall load dest home))
      (:spill (funcall load 0 home) (funcall store (+ homes dest) 0))))
  (egcl.abi::a64-branch c :al (osr-edge-label edge)))

(defun emit-osr-target-aarch64 (machine edges)
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (spills (assignment-spill-count (machine-function-assignment machine))))
    (emit-assigned-aarch64
     machine :osr-entries
     (lambda (c load store)
       (dolist (edge edges)
         (emit-osr-entry-aarch64 c load store edge homes spills minimum))))))

(defun compile-osr-pair-aarch64 (core definition revision &key (bank (register-bank :aarch64)))
  (let* ((machine (build-osr-machine core definition revision :aarch64 bank))
         (homes (core-function-homes core))
         (edges (osr-edges machine)))
    (values
     (egcl.abi::emit-baseline
      definition revision (core-function-arity core) homes
      ;; Observe caller-owned packets before any local effect. Operation
      ;; zero is the synthetic entry site, as in T1 profiling.
      (cons '(0 :checkpoint :before)
            (loop for op in (core-function-operations core)
                  for edge = (find (first op) edges :key #'osr-edge-site)
                  collect (if edge
                              (list (first op) :osr-header (osr-edge-label edge)
                                    (osr-edge-depth edge))
                              op)))
      (core-function-minimum core) (core-function-rest-p core))
     (emit-osr-target-aarch64 machine edges)
     edges)))

(setf egcl.abi::*osr-compiler* #'compile-osr-pair-aarch64)
