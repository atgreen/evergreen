;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux s390x. Load after osr.lisp and
;;; assigned-s390x.lisp. The T1 checkpoint at a loop header returns the
;;; address of an entry stub in the assigned body. The stub resizes the
;;; frame, imports the header's values from canonical homes into their
;;; assigned registers or spills, and enters the loop.
(in-package #:egcl.xc)

(defun emit-osr-entry-s390x (c load store edge homes spills minimum)
  ;; All copies read canonical homes and write disjoint registers or
  ;; fresh spills. Initialize even dead spill slots for the next poll.
  (push (list (osr-edge-site edge) 4 (egcl.abi::pc c)) (egcl.abi::body-code-resumes c))
  (egcl.abi::s390-ril c #xc01 2 homes)                    ; LGFI R2,HOMES
  (egcl.abi::s390-ril c #xc01 8 (osr-edge-depth edge))    ; LGFI R8,DEPTH
  (resize-assigned-frame-s390x c (+ homes spills) minimum)
  (egcl.abi::s390-lghi c 2 0)
  (dotimes (i spills) (funcall store (+ homes i) 2))
  (loop for ((kind dest) home) in (osr-edge-imports edge) do
    (ecase kind
      (:reg (funcall load dest home))
      (:spill (funcall load 2 home) (funcall store (+ homes dest) 2))))
  (egcl.abi::s390-branch c 15 (osr-edge-label edge)))

(defun emit-osr-target-s390x (machine edges)
  ;; A live OSR target, compiled after T1 has started: the assigned body
  ;; with one entry stub per loop header, as EMIT-OSR-TARGET on x86-64.
  ;; Use the original Core home count even when the body needs spills.
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (spills (assignment-spill-count (machine-function-assignment machine))))
    (emit-assigned-s390x machine
                         :osr-entries
                         (lambda (c load store)
                           (dolist (edge edges)
                             (emit-osr-entry-s390x c load store edge homes spills minimum))))))

(defun compile-osr-pair-s390x (core definition revision &key (bank (register-bank :s390x)))
  (let* ((machine (build-osr-machine core definition revision :s390x bank))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (spills (assignment-spill-count (machine-function-assignment machine)))
         (edges (loop for loop-region in (machine-function-regions machine)
                      collect (osr-entry-edge machine loop-region))))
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
      minimum (core-function-rest-p core))
     (emit-assigned-s390x machine
                          :osr-entries
                          (lambda (c load store)
                            (dolist (edge edges)
                              (emit-osr-entry-s390x c load store edge homes spills minimum))))
     edges)))

(setf egcl.abi::*osr-compiler* #'compile-osr-pair-s390x)
