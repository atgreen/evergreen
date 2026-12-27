;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux ppc64le in the EGC1 format. Load
;;; after osr.lisp and assigned-ppc64le.lisp. The T1 checkpoint at a
;;; loop header returns the address of an entry stub in the assigned
;;; body. The stub resizes the frame, imports the header's values from
;;; canonical homes into their assigned registers or spills, and enters
;;; the loop.
(in-package #:egcl.xc)

(defun emit-osr-entry-ppc64le (c load store edge homes spills minimum)
  ;; All copies read canonical homes and write disjoint registers or
  ;; fresh spills. Initialize even dead spill slots for the next poll.
  (push (list (osr-edge-site edge) 4 (egcl.abi::pc c)) (egcl.abi::body-code-resumes c))
  (egcl.abi::ppc-li c 3 homes)                          ; LI r3,HOMES
  (check-type (osr-edge-depth edge) (unsigned-byte 15))
  (egcl.abi::ppc-li c 12 (osr-edge-depth edge))         ; LI r12,DEPTH
  (resize-assigned-frame-ppc64le c (+ homes spills) minimum)
  (when (plusp spills) (egcl.abi::ppc-li c 0 0))
  (dotimes (i spills) (funcall store (+ homes i) 0))
  (loop for ((kind dest) home) in (osr-edge-imports edge) do
    (ecase kind
      (:reg (funcall load dest home))
      (:spill (funcall load 3 home) (funcall store (+ homes dest) 3))))
  (egcl.abi::ppc-branch c :al (osr-edge-label edge)))

(defun emit-osr-target-ppc64le (machine edges)
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (spills (assignment-spill-count (machine-function-assignment machine))))
    (emit-assigned-ppc64le
     machine :osr-entries
     (lambda (c load store)
       (dolist (edge edges)
         (emit-osr-entry-ppc64le c load store edge homes spills minimum))))))

(defun compile-osr-pair-ppc64le (core definition revision &key (bank (register-bank :ppc64le)))
  (let* ((machine (build-osr-machine core definition revision :ppc64le bank))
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
     (emit-osr-target-ppc64le machine edges)
     edges)))

(setf egcl.abi::*osr-compiler* #'compile-osr-pair-ppc64le)
