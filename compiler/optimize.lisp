;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SSA for fixed-home core. All control transfers target explicit labels.
;;; A label initially has a phi per home and one for the effect chain.
;;; Backedges are linked after the linear scan, before tracing live values.
(in-package #:egcl.xc)

(defstruct (ssa-value (:constructor value (home kind producer)))
  home kind producer)
(defstruct (ssa-node (:constructor node (id op)))
  id op inputs output packet-outputs prior-effect next-effect immediate failure before after)
(defstruct (join (:constructor join (node phis effect)))
  node phis effect (edges nil))
(defstruct (edge (:constructor edge (source direction homes effect)))
  source direction homes effect)
(defstruct (frame-state (:constructor state (key effect homes depth)))
  (key nil :read-only t) (effect nil :read-only t) (homes nil :read-only t)
  (depth 0 :read-only t))
(defstruct graph definition revision core nodes entry joins)
(defstruct (allocation (:constructor allocation (locations recipes)))
  locations recipes)

(defvar *graph-check* nil)
(defvar *graph-emitter* nil)
(defvar *profile-receiver* nil)

(defun check-t2-support (core &key general-numbers)
  "Return true for the legacy optimizer. The preview may use general T2
for numeric operations. Still reject any other unsupported operation
before emitting the unit, and treat unknown Core as a compiler error."
  (let ((legacy t))
    (loop for (site op) in (core-function-operations core)
          unless (eq :both (egcl.abi::core-contract-support (egcl.abi::core-contract op)))
            do (if (and general-numbers
                        (member op '(:words-double :double-low :double-high
                                     :rational-product :integer-product :rational-divide
                                     :real-compare :rational-numerator :rational-denominator)))
                   (setf legacy nil)
                   (error 't2-decline :name (core-function-name core) :site site :operation op)))
    legacy))

(defun build-ssa (core definition revision)
  (let* ((size (core-function-homes core))
         (slots (make-array size))
         (entry (node nil :entry))
         (effect (value nil :effect entry))
         (seen (make-hash-table)) (joins (make-hash-table))
         (depth (if (core-function-rest-p core) 1 0)) (depths (make-hash-table))
         (previous nil) (active t) (nodes nil))
    (setf (ssa-node-next-effect entry) effect)
    (dotimes (i size)
      (let ((initial (node nil (if (< i (core-function-arity core)) :arg :zero))))
        (setf (aref slots i) (value i :tagged initial)
              (ssa-node-output initial) (aref slots i))))
    (loop for (id op . args) in (core-function-operations core) do
      (check-type id (unsigned-byte 32))
      (when (gethash id seen) (error "Repeated operation ID ~D" id))
      (setf (gethash id seen) t)
      (let ((n (node id op)))
        (when (eq op :label)
          (destructuring-bind (label) args
            (when (gethash label joins) (error "Duplicate label ~S" label))
            (let ((phis (make-array size)))
              (dotimes (i size) (setf (aref phis i) (value i :tagged n)))
              (setf (gethash label joins) (join n phis (value nil :effect n))))))
        (push n nodes)))
    (setf nodes (nreverse nodes))
    (labels
        ((edge-to (label direction)
           (unless (= depth (gethash label depths depth))
             (error "Packet depth mismatch at ~S" label))
           (setf (gethash label depths) depth)
           (let ((j (or (gethash label joins) (error "Missing label ~S" label))))
             (push (edge previous direction (copy-seq slots) effect) (join-edges j))))
         (snapshot (id phase)
           (state (list definition revision id phase) effect (copy-seq slots) depth))
         (operand (i)
           (unless (and (integerp i) (<= 0 i) (< i size)) (error "Bad home ~S" i))
           (aref slots i)))
      (loop for n in nodes for (id op . args) in (core-function-operations core) do
        (unless (or active (eq op :label)) (error "Unreachable instruction ~D" id))
        (let* ((contract (egcl.abi::core-contract op))
               (control (egcl.abi::core-contract-control contract))
               (kind (egcl.abi::core-contract-effect contract)))
          (when (member (egcl.abi::core-contract-support contract) '(:t1 :general))
            (error "No SSA lowering for ~S at ~D" op id))
          (multiple-value-bind (inputs dst outputs immediate failure)
              (egcl.abi::decode-operands contract args size)
            (when (eq control :label)
              (let ((j (gethash immediate joins)))
                (when active (edge-to immediate :fallthrough))
                (setf depth (or (gethash immediate depths) (error "Missing packet depth"))
                      slots (copy-seq (join-phis j))
                      effect (join-effect j) active t
                      (ssa-node-before n) (snapshot id :before))))
            (setf previous id
                  (ssa-node-immediate n) immediate
                  (ssa-node-failure n) failure
                  (ssa-node-inputs n) (mapcar #'operand inputs))
            ;; Checked arithmetic branches before committing its result.
            (when (eq control :miss) (edge-to immediate :miss))
            (case kind
              (:pure)
              (:consume (setf (ssa-node-prior-effect n) effect))
              (otherwise
               (setf (ssa-node-before n) (snapshot id :before)
                     (ssa-node-prior-effect n) effect
                     effect (value nil :effect n)
                     (ssa-node-next-effect n) effect)))
            (setf depth (egcl.abi::packet-depth-after contract args depth))
            (when dst
              (setf (aref slots dst) (value dst :tagged n)
                    (ssa-node-output n) (aref slots dst)))
            (setf (ssa-node-packet-outputs n)
                  (loop for h in outputs collect (setf (aref slots h) (value h :tagged n))))
            (when (egcl.abi::after-call-p contract (egcl.abi::core-safepoint contract args))
              (setf (ssa-node-after n) (snapshot id :after-call)))
            (ecase control
              ((:label :next :miss))
              ((:exit :eq :nil) (edge-to immediate control))
              (:jump (edge-to immediate :jump) (setf active nil))
              ((:return :transfer) (setf active nil))))))
      (when active (error "Core falls off end")))
    (maphash (lambda (name j)
               (unless (join-edges j) (error "No incoming edge at ~S" name))
               (setf (join-edges j) (nreverse (join-edges j))))
             joins)
    (make-graph :definition definition :revision revision :core core :nodes nodes
                :entry entry :joins joins)))

(defun reachable-definitions (g)
  "Mark SSA uses including values visible only to a recovery state."
  (let ((live (make-hash-table)) (queue nil))
    (labels ((enqueue (n)
               (unless (gethash n live)
                 (setf (gethash n live) t)
                 (push n queue)))
             (need (v) (when v (enqueue (ssa-value-producer v))))
             (recovery (state)
               (when state
                 (need (frame-state-effect state))
                 (map nil #'need (frame-state-homes state)))))
      (dolist (n (graph-nodes g))
        (when (or (ssa-node-next-effect n)
                  (not (eq :next (egcl.abi::core-contract-control
                                   (egcl.abi::core-contract (ssa-node-op n))))))
          (enqueue n)))
      (loop while queue for n = (pop queue) do
        (mapc #'need (ssa-node-inputs n))
        (need (ssa-node-prior-effect n))
        (recovery (ssa-node-before n))
        (recovery (ssa-node-after n))
        (when (eq (ssa-node-op n) :label)
          (let ((j (gethash (ssa-node-immediate n) (graph-joins g))))
            (dolist (e (join-edges j))
              (need (edge-effect e))
              (map nil #'need (edge-homes e)))))))
    live))

(defun allocate-homes (g live)
  "First allocator coalesces versions of each home, including its phis.
Cold paths can resume at the canonical baseline slot without parallel moves."
  (let ((locations (make-hash-table)) (recipes nil))
    (labels ((locate (v)
               (unless (gethash (ssa-value-producer v) live)
                 (error "Missing live SSA producer"))
               (unless (eq (ssa-value-kind v) :tagged)
                 (error "Unrepresentable live home ~S" (ssa-value-kind v)))
               (setf (gethash v locations) (- (* 8 (1+ (ssa-value-home v))))))
             (capture (state)
               (when state
                 (push (cons (frame-state-key state)
                             (map 'vector #'locate (frame-state-homes state)))
                       recipes))))
      (dolist (n (graph-nodes g))
        (when (gethash n live)
          (mapc #'locate (ssa-node-inputs n))
          (mapc #'locate (ssa-node-packet-outputs n))
          (when (ssa-node-output n) (locate (ssa-node-output n)))
          (capture (ssa-node-before n))
          (capture (ssa-node-after n)))))
    (allocation locations (nreverse recipes))))

(defun allocated-core (g)
  "Select templates from live SSA definitions. Never fold through a call."
  (let* ((live (reachable-definitions g))
         (plan (allocate-homes g live))
         (facts (make-hash-table))
         (result nil))
    (flet ((home (v)
             (1- (/ (- (or (gethash v (allocation-locations plan))
                            (error "Unallocated SSA input"))) 8))))
      (dolist (n (graph-nodes g))
        (when (gethash n live)
          (let* ((op (ssa-node-op n)) (out (ssa-node-output n))
                 (dst (and out (home out))) (imm (ssa-node-immediate n))
                 (in (ssa-node-inputs n)) (args (mapcar #'home in))
                 (id (ssa-node-id n)))
            (when (eq op :constant) (setf (gethash out facts) imm))
            (when (eq op :copy)
              (setf (gethash out facts) (gethash (first in) facts)))
            (when (eq op :fixnum-add)
              (let ((a (gethash (first in) facts)) (b (gethash (second in) facts)))
                (when (and a b (typep (+ a b) '(signed-byte 63)))
                  (setf op :constant imm (+ a b) (gethash out facts) imm))))
            (push (list* id op
                         (egcl.abi::encode-operands
                          (egcl.abi::core-contract op) args dst
                          (mapcar #'home (ssa-node-packet-outputs n)) imm (ssa-node-failure n)))
                  result)))))
    (values (nreverse result) plan)))

(defun optimize-body (core definition revision)
  (let ((g (build-ssa core definition revision)))
    (multiple-value-bind (ops plan) (allocated-core g)
      (values (egcl.abi::emit-baseline definition revision
                                       (core-function-arity core)
                                       (core-function-homes core) ops (core-function-minimum core) (core-function-rest-p core))
              plan g))))
