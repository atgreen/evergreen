;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; OSR supplies the header's SSA parameters from the current T1 frame.
(in-package #:egcl.xc)

(defstruct osr-edge site label depth imports)

(defun osr-entry-edge (machine region)
  (assert (member (natural-loop-header region) (machine-function-osr-headers machine)))
  (let* ((header (natural-loop-header region))
         (inst (first (bb-instructions header)))
         (snapshot (instruction-before inst))
         (params (tagged-operands (bb-parameters header)))
         (plan (machine-function-assignment machine))
         (recipe (gethash (resume-state-key snapshot) (assignment-recipes plan))))
    (assert (and (eq :label (instruction-op inst))
                 (equal params (recovery-names snapshot))
                 (= (bb-depth header) (frame-recipe-depth recipe))))
    ;; Backedges supply different names for phis. A T1 edge reads the
    ;; value already committed under the destination variable's home.
    (dolist (edge (natural-loop-backedges region))
      (assert (equal (mapcar #'ssa-name-variable params)
                     (mapcar #'ssa-name-variable (tagged-operands (arc-arguments edge))))))
    (make-osr-edge
     :site (instruction-id inst) :label (first (instruction-args inst))
     :depth (bb-depth header)
     :imports
     (loop for name in params
           for home = (ssa-name-variable name)
           for loc = (assigned-location plan name (frame-recipe-point recipe))
           do (assert (equal loc (second (assoc home (frame-recipe-sources recipe)))))
              (when (eq (first loc) :slot) (assert (= home (second loc))))
           unless (eq (first loc) :slot) collect (list loc home)))))

;;; What an OSR entry stub needs from a port. osr-<port>.lisp defines one;
;;; the x86-64 port is below.
;;;   PROLOGUE (c homes depth)  load the frame extent and packet depth
;;;   RESIZE (c words minimum)  grow the T1 frame to the assigned one
;;;   ZERO (c spills)           a register holding zero for fresh spills
;;;   SCRATCH                   the register that carries a spilled import
;;;   BRANCH (c label)          enter the loop header
;;;   EMIT (machine &rest keys) the port's assigned emitter
(defstruct osr-port target prologue resize zero scratch branch emit)

(defvar *osr-ports* nil)

(defun register-osr-port (port)
  (setf *osr-ports* (cons port (remove (osr-port-target port) *osr-ports* :key #'osr-port-target)))
  port)

(defun osr-port (target)
  (or (find target *osr-ports* :key #'osr-port-target)
      (error "No OSR port for ~S" target)))

(defun emit-osr-entry-for (port c load store edge homes spills minimum)
  ;; All copies read canonical homes and write disjoint registers or
  ;; fresh spills. Initialize even dead spill slots for the next poll.
  (push (list (osr-edge-site edge) 4 (egcl.abi::pc c)) (egcl.abi::body-code-resumes c))
  (funcall (osr-port-prologue port) c homes (osr-edge-depth edge))
  (funcall (osr-port-resize port) c (+ homes spills) minimum)
  (let ((zero (funcall (osr-port-zero port) c spills))
        (scratch (osr-port-scratch port)))
    (dotimes (i spills) (funcall store (+ homes i) zero))
    (loop for ((kind dest) home) in (osr-edge-imports edge) do
      (ecase kind
        (:reg (funcall load dest home))
        (:spill (funcall load scratch home) (funcall store (+ homes dest) scratch)))))
  (funcall (osr-port-branch port) c (osr-edge-label edge)))

(defun emit-osr-target-for (port machine edges &rest keys)
  ;; The caller can compile this entry after T1 has started. Use the
  ;; original Core home count even when the target needs extra spills.
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (spills (assignment-spill-count (machine-function-assignment machine))))
    (apply (osr-port-emit port) machine
           :osr-entries (lambda (c load store)
                          (dolist (edge edges)
                            (emit-osr-entry-for port c load store edge homes spills minimum)))
           keys)))

(defun osr-baseline (core definition revision edges)
  "The T1 body with a checkpoint at entry and at each OSR loop header."
  (egcl.abi::emit-baseline
   definition revision (core-function-arity core) (core-function-homes core)
   ;; Observe caller-owned packets before any local effect. Operation
   ;; zero is the synthetic entry site, as in T1 profiling.
   (cons '(0 :checkpoint :before)
         (loop for op in (core-function-operations core)
               for edge = (find (first op) edges :key #'osr-edge-site)
               collect (if edge
                           (list (first op) :osr-header (osr-edge-label edge)
                                 (osr-edge-depth edge))
                           op)))
   (core-function-minimum core) (core-function-rest-p core)))

(defun compile-osr-pair-for (target core definition revision bank)
  "The OSR baseline, the assigned target with its entry stubs, and the edges."
  (let* ((machine (build-osr-machine core definition revision target bank))
         (edges (osr-edges machine)))
    (values (osr-baseline core definition revision edges)
            (emit-osr-target-for (osr-port target) machine edges)
            edges)))

(defun port-osr-compiler (target)
  "An *OSR-COMPILER* for TARGET, which has no x86-64 graph readers."
  (lambda (core definition revision &key (bank (register-bank target)))
    (compile-osr-pair-for target core definition revision bank)))

(register-osr-port
 (make-osr-port
  :target :x64
  :prologue (lambda (c homes depth)
              (egcl.abi::octets c #xb8) (egcl.abi::little c homes 4)          ; MOV EAX,HOMES
              (egcl.abi::octets c #x41 #xbb) (egcl.abi::little c depth 4))    ; MOV R11D,DEPTH
  :resize (lambda (c words minimum) (resize-assigned-frame c words minimum))
  :zero (lambda (c spills) (declare (ignore spills)) (egcl.abi::octets c #x31 #xc0) 0) ; XOR EAX,EAX
  :scratch 0
  :branch (lambda (c label) (egcl.abi::octets c #xe9) (egcl.abi::reference c 0 label))
  :emit (lambda (machine &rest keys) (apply #'emit-assigned-x64 machine keys))))

(defun build-osr-machine (core definition revision target bank &optional observations)
  (multiple-value-bind (cfg regions) (build-loop-ssa core definition revision)
    (unless regions (error "OSR requires a natural loop in the selected entry"))
    ;; Only s390x sends samples. Their guards resume T1 like any other.
    (when observations (apply-array-observations cfg observations))
    (let* ((headers (mapcar #'natural-loop-header regions))
           (analysis (analyze-ranges cfg :unknown-entries headers))
           (machine (select-machine-function cfg regions analysis target t)))
      ;; T1 may enter at any of these headers without executing a single
      ;; dominating guard in this body.
      (setf (machine-function-osr-headers machine) headers)
      (attach-assignment (attach-liveness machine) bank))))

(defun emit-osr-target (machine edges &key inline-encoder recovery)
  (emit-osr-target-for (osr-port :x64) machine edges
                       :inline-encoder inline-encoder :recovery recovery))

(defun osr-edges (machine)
  (loop for region in (machine-function-regions machine)
        collect (osr-entry-edge machine region)))

#+egcl
(defun resident-osr-body (machine target)
  (let ((edges (osr-edges machine)))
    (coerce (emit-osr-target-for (osr-port target) machine edges)
            'simple-vector)))

#+egcl
(defun compile-helper-osr (bytes definition &optional observations)
  ;; The caller is already running. Preserve the exact packed home
  ;; assignment, with no entry-only guards or alternate lowerings.
  (unless (member egcl.abi::*machine-target* '(:x64 :s390x :aarch64 :ppc64le))
    (return-from compile-helper-osr nil))
  (handler-case
      (let* ((target egcl.abi::*machine-target*)
             (input (decode-helper-input (session-world (resident-session)) bytes))
             (core (unpack-fasl-body 'helper (vector nil (car input))))
             (machine (build-osr-machine core definition 1 target (register-bank target) observations)))
        (resident-osr-body machine target))
    (error () nil)))

#+egcl
(defun compile-linked-osr (definition revision)
  (let ((target egcl.abi::*machine-target*))
    (unless (member target '(:x64 :s390x :aarch64 :ppc64le))
      (return-from compile-linked-osr nil))
    (unless (eq target :x64)
      ;; Guarded graph readers currently require the x86-64 emitter.
      (return-from compile-linked-osr
        (let ((core (linked-core definition revision)))
          (when core
            (handler-case
                (resident-osr-body
                 (build-osr-machine core definition revision target (register-bank target))
                 target)
              (error () nil)))))))
  (let ((core (linked-core definition revision)))
    (when core
      (when (= revision 1)
        (let ((hot (guarded-graph-reader core definition #'linked-core
                                         :osr t :bank (register-bank :x64))))
          (when hot (return-from compile-linked-osr (coerce hot 'simple-vector)))))
      (let ((machine (build-osr-machine core definition revision :x64 (register-bank :x64))))
        (coerce (emit-osr-target machine (osr-edges machine)) 'simple-vector)))))

(defun compile-osr-pair (core definition revision &key resolve (bank (register-bank :x64)))
  (multiple-value-bind (special imports)
      (when (and resolve (= revision 1))
        (guarded-graph-reader core definition resolve :osr t :bank bank))
    (let* ((machine (unless special (build-osr-machine core definition revision :x64 bank)))
           (edges (if special imports (osr-edges machine))))
      (values
       (osr-baseline core definition revision edges)
       (or special (emit-osr-target machine edges))
       edges))))
