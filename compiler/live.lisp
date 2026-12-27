;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Physical allocation deals in selected tagged operands. Effect and
;;; packet names still belong to the source graph and recovery states.
(in-package #:egcl.xc)

(defstruct (live-use (:constructor live-use (point kind owner weight)))
  point kind owner weight)
(defstruct live-segment block start end uses stay-home)
(defstruct live-interval name segments)
(defstruct live-block start exit segments barriers weight)
(defstruct live-plan blocks intervals by-name positions reservations)

(defun machine-block-weights (machine)
  ;; Observed branch counts are relative costs, never reachability.
  (let ((weights (make-array (length (machine-function-blocks machine)) :initial-element 1)))
    (dolist (region (machine-function-regions machine))
      (dolist (b (natural-loop-blocks region))
        (let ((i (bb-index b)))
          (setf (aref weights i) (min 4096 (* 8 (aref weights i)))))))
    ;; Propagate only along a unique normal continuation. In RPO an
    ;; unknown backedge leaves its join at the static estimate. Keep
    ;; inferred costs separate from observations used for speculation.
    (let ((flow (make-array (length weights) :initial-element nil)))
      (dolist (b (cfg-blocks (machine-function-cfg machine)))
        (let* ((out (remove :transfer (bb-outgoing b) :key #'arc-kind))
               (in (bb-incoming b))
               (samples
                 (cond ((and out (every #'arc-samples out))
                        (loop for e in out sum (arc-samples e)))
                       (in
                        (loop for e in in
                              for n = (or (arc-samples e)
                                          (and (member (arc-kind e) '(:next :jump :after-call))
                                               (aref flow (bb-index (arc-from e)))))
                              unless n return nil
                              sum n)))))
          (when samples
            (setf (aref weights (bb-index b)) (1+ samples))
            (when (and out (null (rest out)))
              (setf (aref flow (bb-index b)) samples))))))
    weights))

(defun recovery-names (state)
  (when state (tagged-operands (resume-state-bindings state))))

(defun recovery-inputs (names op)
  ;; Preserve the original T1 homes. A forwarded comparison can read
  ;; both homes from the same live SSA definition, even after a poll.
  (when (and names op (eq :template (machine-op-opcode op))
             (member (instruction-op (machine-op-source op)) '(:branch-real-ge :exit-ge))
             (equal '(:flags) (machine-op-clobbers op)))
    (let ((original (first (instruction-inputs (machine-op-source op))))
          (index (first (machine-op-inputs op))))
      (unless (eq original index)
        (assert (eq index (copy-source original (ssa-name-block original))))
        (return-from recovery-inputs
          (loop for name in names collect (if (eq name original) index name))))))
  names)

(defun compute-live-plan (machine)
  ;; Number in RPO, with an explicit entry and exit even in empty
  ;; preheaders. Each SSA name owns disjoint half-open segments. Keep
  ;; adjacent blocks separate so edge-specific moves remain possible.
  (let* ((weights (machine-block-weights machine))
         (blocks (make-array (length weights)))
         (positions (make-hash-table))
         (by-name (make-hash-table))
         (point 0) intervals reservations)
    (dolist (b (cfg-blocks (machine-function-cfg machine)))
      (let* ((index (bb-index b)) (weight (aref weights index))
             (current (make-hash-table))
             (block (make-live-block :start point :weight weight)))
        (labels ((start (name)
                   (assert (not (gethash name current)))
                   (let ((range (or (gethash name by-name)
                                    (let ((new (make-live-interval :name name)))
                                      (push new intervals)
                                      (setf (gethash name by-name) new))))
                         (part (make-live-segment :block b :stay-home (bb-canonical b) :start point :end (1+ point))))
                     (push part (live-interval-segments range))
                     (push (cons name part) (live-block-segments block))
                     (setf (gethash name current) part)))
                 (use (name kind owner cost)
                   (let ((part (gethash name current)))
                     (assert part)
                     (setf (live-segment-end part) (1+ point))
                     (push (live-use point kind owner cost) (live-segment-uses part))))
                 (recover (state &optional op)
                   (dolist (name (recovery-inputs (recovery-names state) op))
                     (use name :recovery state 0))))
          (setf (aref blocks index) block)
          (mapc #'start (tagged-operands (bb-parameters b)))
          (incf point)
          (dolist (op (aref (machine-function-blocks machine) index))
            (let ((inst (machine-op-source op)))
              (setf (gethash op positions) point)
              (let ((fixed (member :fixed (machine-op-clobbers op))))
                (when fixed (push (cons point (cdr fixed)) reservations)))
              (recover (instruction-before inst) op)
              (dolist (name (machine-op-inputs op)) (use name :input op weight))
              (incf point)
              (when (member :all (machine-op-clobbers op))
                (push point (live-block-barriers block)))
              (incf point)
              (mapc #'start (machine-op-outputs op))
              (recover (instruction-after inst))
              (incf point)))
          (setf (live-block-exit block) point)
          (dolist (edge (bb-outgoing b))
            (loop for name in (arc-arguments edge) for dst in (bb-parameters (arc-to edge))
                  when (eq :tagged (ssa-name-kind name)) do
                    (if (eq dst name)
                        (use name :carry edge 0)
                        (use name :phi edge (if (arc-samples edge)
                                                (1+ (arc-samples edge)) weight)))))
          (incf point)
          (setf (live-block-barriers block) (nreverse (live-block-barriers block))
                (live-block-segments block) (nreverse (live-block-segments block)))
          (dolist (entry (live-block-segments block))
            (let ((part (cdr entry)))
              (setf (live-segment-uses part) (nreverse (live-segment-uses part))))))))
    (dolist (range intervals)
      (setf (live-interval-segments range) (nreverse (live-interval-segments range))))
    (make-live-plan :blocks blocks :intervals (nreverse intervals)
                    :by-name by-name :positions positions :reservations reservations)))

(defun verify-live-plan (machine plan)
  ;; Reverse replay from outgoing edge arguments. A last use fixes
  ;; the exclusive end independently of forward segment construction.
  (let ((seen (make-hash-table)) (next 0))
    (dolist (b (cfg-blocks (machine-function-cfg machine)))
      (let* ((index (bb-index b))
             (block (aref (live-plan-blocks plan) index))
             (ops (aref (machine-function-blocks machine) index))
             (parts (make-hash-table)) (ends (make-hash-table))
             (cursor (live-block-exit block)) barriers)
        (assert (= next (live-block-start block)))
        (setf next (1+ cursor))
        (dolist (entry (live-block-segments block))
          (assert (and (eq b (live-segment-block (cdr entry)))
                       (not (gethash (car entry) parts))))
          (setf (gethash (car entry) parts) (cdr entry)))
        (labels ((read-names (names)
                   (dolist (name names)
                     (unless (gethash name ends) (setf (gethash name ends) (1+ cursor)))))
                 (define (name)
                   (let ((part (gethash name parts)))
                     (assert (and part (= cursor (live-segment-start part))
                                  (= (gethash name ends (1+ cursor)) (live-segment-end part))))
                     (remhash name parts)
                     (remhash name ends)
                     (setf (gethash part seen) name))))
          (dolist (edge (bb-outgoing b)) (read-names (tagged-operands (arc-arguments edge))))
          (dolist (op (reverse ops))
            (let ((inst (machine-op-source op)))
              (decf cursor)
              (read-names (recovery-names (instruction-after inst)))
              (mapc #'define (machine-op-outputs op))
              (decf cursor)
              (when (member :all (machine-op-clobbers op)) (push cursor barriers))
              (decf cursor)
              (assert (= cursor (gethash op (live-plan-positions plan))))
              (read-names (machine-op-inputs op))
              (read-names (recovery-inputs (recovery-names (instruction-before inst)) op))))
          (assert (equal barriers (live-block-barriers block)))
          (assert (= (decf cursor) (live-block-start block)))
          (mapc #'define (tagged-operands (bb-parameters b)))
          (assert (zerop (+ (hash-table-count parts) (hash-table-count ends)))))))
    (dolist (range (live-plan-intervals plan))
      (let ((name (live-interval-name range)) (end 0))
        (assert (eq range (gethash name (live-plan-by-name plan))))
        (dolist (part (live-interval-segments range))
          (assert (and (eq name (gethash part seen)) (<= end (live-segment-start part))))
          (setf end (live-segment-end part))
          (remhash part seen))))
    (assert (zerop (hash-table-count seen))))
  plan)

(defun mark-loop-homes (machine plan)
  ;; Leave unchanged values in one GC-visible home across the entire
  ;; loop when they are carried through calls solely for recovery or exit.
  (dolist (region (machine-function-regions machine))
    (let ((candidates (make-hash-table))
          (header (natural-loop-header region)))
      (dolist (name (tagged-operands (bb-parameters header)))
        (unless (eq (ssa-name-block name) header)
          (setf (gethash name candidates) :unseen)))
      (dolist (b (natural-loop-blocks region))
        (let* ((index (bb-index b))
               (block (aref (live-plan-blocks plan) index))
               (calls (loop for op in (aref (machine-function-blocks machine) index)
                            for inst = (machine-op-source op)
                            when (eq :call (egcl.abi::core-safepoint
                                            (instruction-contract inst) (instruction-args inst)))
                              collect (1+ (gethash op (live-plan-positions plan))))))
          (loop for (name . part) in (live-block-segments block)
                when (gethash name candidates) do
                  (cond ((some (lambda (u) (member (live-use-kind u) '(:input :phi)))
                               (live-segment-uses part))
                         (remhash name candidates))
                        ((loop for point in calls
                               thereis (< (live-segment-start part) point (live-segment-end part)))
                         (setf (gethash name candidates) :crosses-call))))))
      (dolist (b (natural-loop-blocks region))
        (loop for (name . part) in (live-block-segments
                                    (aref (live-plan-blocks plan) (bb-index b)))
              when (eq :crosses-call (gethash name candidates))
                do (setf (live-segment-stay-home part) t)))))
  plan)

(defun fixnum-entry-seeds (machine block)
  ;; A vector layout check has a nonempty tail in the entry contract.
  ;; Ranged entry also supplies a tagged copy of the checked count.
  ;; Only the initial SSA name has this guarantee, not later writes.
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (count-home (and (eq (machine-function-target machine) :x64)
                          (core-function-minimum core) (1- (core-function-arity core)))))
    (loop for name in (bb-parameters block)
          for home = (ssa-name-variable name)
          for check = (assoc home (machine-function-entry-checks machine))
          when (and (eq (ssa-name-kind name) :tagged)
                    (or (and check (null (cdr check))) (eql home count-home)))
            collect name)))

(defun fixnum-primitive-p (op)
  (let ((inst (machine-op-source op)))
    (and (member (machine-op-opcode op) '(:leaf :template))
         (case (instruction-op inst)
           ((:array-size :divide-immediate :bit-measure :fixnum-divide :literal-test) t)
           ((:rational-product :integer-product :ash-right) (eq (machine-op-opcode op) :leaf))
           (:key-call (key-hash-instruction-p inst))
           (:vector-call (egcl.abi::vector-length-mode-p (instruction-immediate inst)))))))

(defun svref-leaf-p (op)
  (and (eq (machine-op-opcode op) :leaf)
       (eq (instruction-op (machine-op-source op)) :svref)))

(defun indexed-leaf-p (op)
  (or (svref-leaf-p op)
      (and (eq (machine-op-opcode op) :leaf)
           (member (instruction-op (machine-op-source op)) '(:char :schar)))
      (and (eq (machine-op-opcode op) :leaf)
           (eq (instruction-op (machine-op-source op)) :vector-call)
           (eq (instruction-immediate (machine-op-source op)) :try-octet))))

(defun checked-index-p (op)
  (or (indexed-leaf-p op)
      (member (machine-op-opcode op) '(:guard-aref :guard-octet-store :guard-u16-store :guard-vector-store))))

(defun signed-loop-comparison-p (op)
  (and (eq (machine-op-opcode op) :template)
       (equal (machine-op-clobbers op) '(:flags))
       (member (instruction-op (machine-op-source op)) '(:exit-ge :exit-lt))))

(defun bounded-integer-result-p (op facts)
  ;; A bignum input can take the returning helper. A nonnegative
  ;; fixnum mask still bounds every successful result. A negative
  ;; mask preserves high bits, so require a fixnum input in that case.
  (when (eq (machine-op-opcode op) :generic-arithmetic)
    (let ((args (machine-op-inputs op)) (imm (machine-op-immediate op)))
      (case (instruction-op (machine-op-source op))
        (:logand
         (if imm
             (and (typep imm '(signed-byte 31))
                  (or (not (minusp imm)) (member (first args) facts)))
             (and (member (first args) facts) (member (second args) facts))))
        ((:logior :logxor)
         ;; Both operations preserve arbitrary high bits from a bignum.
         (every (lambda (arg) (member arg facts)) args))
        (:ash-right
         (and (typep imm '(integer 0 62)) (member (first args) facts)))))))

(defun guardable-step-p (op facts)
  (and (eq (machine-op-opcode op) :generic-arithmetic)
       (member (instruction-op (machine-op-source op)) '(:add :sub))
       (every (lambda (arg) (member arg facts)) (machine-op-inputs op))))

(defun fixnum-success (op facts block &optional guard-steps)
  ;; Facts are about SSA definitions, never reusable frame slot numbers.
  ;; Only the normal edge sees the result and the checked operands.
  (let ((code (machine-op-opcode op)) (args (machine-op-inputs op))
        (dst (first (machine-op-outputs op))))
    ;; A normal continuation witnesses the checked input as well as
    ;; its exact source. Stop at the block boundary because an OSR
    ;; entry may supply the two homes independently.
    (flet ((checked (arg)
             (pushnew arg facts)
             (pushnew (copy-source arg block) facts)))
      (case code
        ((:guard-add :guard-sub :guard-product)
         (dolist (arg args) (checked arg)))
        ((:guard-aref :guard-vector-store :guard-octet-store :guard-u16-store)
         (checked (second args))
         (when (member code '(:guard-octet-store :guard-u16-store))
           (checked (third args))
           (when dst (pushnew dst facts))))))
    ;; A masked return or checked product proves only the result.
    ;; An unused argument, for example, can still be an arbitrary object.
    (when (and dst (or (member code '(:literal :guard-add :guard-sub :guard-word :guard-product :add :sub :logand :logior :logxor))
                       (and (eq code :guard-field) (checked-field-bounds (machine-op-immediate op)))
                       (and (member code '(:guard-aref :octet-read :u16-read))
                            (member (machine-op-immediate op)
                                    (list egcl.abi::+octet-vector-layout+ egcl.abi::+u16-vector-layout+ egcl.abi::+bit-vector-layout+)))
                       (fixnum-primitive-p op)
                       (and guard-steps (guardable-step-p op facts))
                       (bounded-integer-result-p op facts)
                       (and (eq code :copy) (member (first args) facts))))
      (pushnew dst facts)))
  facts)

(defun edge-tested-fixnums (edge)
  ;; FIXNUM-TEST returns NIL on failure. Its truth operand may itself
  ;; be NIL, so only the non-NIL successor provides a witness. Keep
  ;; the exact SSA input, even if a later write reused its frame slot.
  (when (eq (arc-kind edge) :next)
    (let* ((from (arc-from edge))
           (branch (car (last (bb-instructions from)))))
      (when (and branch (eq (instruction-op branch) :branch-nil))
        (let* ((flag (copy-source (first (instruction-inputs branch)) from))
               (test (ssa-name-origin flag)))
          (when (and (eq (ssa-name-block flag) from) (instruction-p test)
                     (eq flag (first (instruction-results test))))
            (case (instruction-op test)
              (:fixnum-test (list (copy-source (first (instruction-inputs test)) from)))
              ;; Only a successful shift proves both operands and the
              ;; result. Zero is a valid, non-NIL result.
              (:try-ash
               (list flag (copy-source (first (instruction-inputs test)) from)
                     (copy-source (second (instruction-inputs test)) from))))))))))

(defun incoming-fixnums (machine block exits)
  ;; Start with the first reachable predecessor. A newly reached
  ;; backedge can remove a fact, so don't change any checks until the
  ;; solution stabilizes.
  (cond ((eq block (cfg-entry (machine-function-cfg machine)))
         (fixnum-entry-seeds machine block))
        ((member block (machine-function-osr-headers machine)) nil)
        (t
         (let ((result :unseen))
           (dolist (edge (bb-incoming block))
             (when (member (arc-kind edge) '(:attempt :transfer :unwind :landing))
               (return-from incoming-fixnums nil))
             (let ((out (aref exits (bb-index (arc-from edge)))))
               (unless (eq out :unseen)
                 (let ((tested (edge-tested-fixnums edge))
                       (from (arc-from edge)))
                   (setf result
                         (loop for param in (bb-parameters block)
                               for arg in (arc-arguments edge)
                               ;; An earlier copy can outlive the original
                               ;; and the sibling checked by a later guard.
                               when (and (or (member arg out)
                                             (let ((source (copy-source arg from)))
                                               (or (member source out) (member source tested))))
                                         (or (eq result :unseen) (member param result)))
                                 collect param)))
                 (unless result (return-from incoming-fixnums nil)))))
           result))))

(defun local-integer-literal (name block)
  (let ((origin (ssa-name-origin name)))
    (when (and (eq block (ssa-name-block name))
               (instruction-p origin) (eq (instruction-op origin) :constant))
      (instruction-immediate origin))))

(defun compared-fixnum-range (edge arg)
  ;; A real comparison against a fixnum literal constrains ARG *if*
  ;; it is a fixnum. Never feed this interval into tag elimination.
  (let* ((test (car (last (bb-instructions (arc-from edge)))))
         (kind (arc-kind edge)))
    (when (and test (member kind '(:next :exit))
               (member (instruction-op test) '(:branch-real-ge :exit-ge :exit-lt)))
      (let* ((inputs (instruction-inputs test))
             (left (eq arg (first inputs)))
             (other (cond (left (second inputs)) ((eq arg (second inputs)) (first inputs))))
             (n (and other (local-integer-literal other (arc-from edge)))))
        (when n
          (let ((literal (fix-range n n)))
            (multiple-value-bind (a b)
                (comparison-ranges (comparison-edge (instruction-op test) kind)
                                   (unless left literal) (when left literal) nil)
              (if left a b))))))))

(defun guarded-range-safe-p (machine op use-block)
  ;; Trace each incoming SSA value back to a sufficient bound. Reject
  ;; unknown definitions, OSR imports and unproved cycles. No facts
  ;; from a different call result or a reused slot can enter the proof.
  (let* ((args (machine-op-inputs op))
         ;; A guard may carry its literal right operand as an immediate.
         (right (if (rest args)
                    (local-integer-literal (second args) use-block)
                    (machine-op-immediate op)))
         (n (or right (and (rest args) (local-integer-literal (first args) use-block))))
         (code (instruction-op (machine-op-source op))))
    (unless (and n (member code '(:add :sub))) (return-from guarded-range-safe-p nil))
    (let ((lit (fix-range n n))
          (pending (list (cons use-block (if right (first args) (second args)))))
          (seen (make-hash-table)))
      (flet ((safe (range)
               (and range (nth-value 1 (numeric-range code (if right range lit)
                                                      (if right lit range))))))
        ;; Pruned SSA shares the same name across straight-line blocks.
        ;; A bound belongs to the incoming edge, not to its definition.
        (loop while pending for (block . name) = (pop pending)
              for origin = (ssa-name-origin name)
              unless (member name (gethash block seen)) do
                (push name (gethash block seen))
                (cond
                  ((and (eq (ssa-name-block name) block)
                        (instruction-p origin) (eq (instruction-op origin) :copy))
                   (push (cons block (first (instruction-inputs origin))) pending))
                  ((and (member name (bb-parameters block)) (bb-incoming block)
                        (not (member block (machine-function-osr-headers machine))))
                   (let ((i (position name (bb-parameters block))))
                     (dolist (edge (bb-incoming block))
                       (unless (member (arc-kind edge) '(:next :exit :jump :after-call :eq :nil))
                         (return-from guarded-range-safe-p nil))
                       (let ((arg (nth i (arc-arguments edge))))
                         (unless (safe (compared-fixnum-range edge arg))
                           (when (>= (bb-index (arc-from edge)) (bb-index block))
                             (return-from guarded-range-safe-p nil))
                           (push (cons (arc-from edge) arg) pending))))))
                  (t (return-from guarded-range-safe-p nil))))
        t))))

(defun list-only-path-p (block owner)
  ;; The non-NIL arm of a LIST test cannot reach a successful SVREF
  ;; on the same object. Require the edge itself to dominate this path.
  (loop for child = block then parent
        for parent = (bb-idom child)
        for edge = (first (bb-incoming child))
        for test = (and parent (car (last (bb-instructions parent))))
        while parent
        thereis
        (and edge (null (rest (bb-incoming child))) (eq (arc-kind edge) :next)
             test (eq (instruction-op test) :branch-nil)
             (let ((tag (ssa-name-origin (first (instruction-inputs test)))))
               (and (instruction-p tag) (eq (instruction-op tag) :tag-test)
                    (eq (fourth (instruction-args tag)) :list)
                    (eq owner (copy-source (first (instruction-inputs tag)))))))))

(defun vector-length-bound-p (bound owner)
  ;; On success the retained layout check proves a fixed-size simple
  ;; vector. Therefore LENGTH is its physical size. A generic LENGTH
  ;; joins that value with a list walk, excluded by the same check.
  (flet ((size-p (name)
           (let ((inst (ssa-name-origin (copy-source name))))
             (and (instruction-p inst)
                  (or (eq (instruction-op inst) :array-size)
                      (and (eq (instruction-op inst) :vector-call)
                           (egcl.abi::vector-length-mode-p (instruction-immediate inst))))
                  (eq (copy-source (first (instruction-inputs inst))) owner)))))
    (let* ((source (copy-source bound)) (block (ssa-name-block source))
           (i (position source (bb-parameters block))))
      (or (size-p source)
          (and (eq (ssa-name-origin source) :phi) i
               (loop for edge in (bb-incoming block)
                     always (or (size-p (nth i (arc-arguments edge)))
                                (list-only-path-p (arc-from edge) owner))))))))

(defun vector-exit-minimum (edge index owner preheader latch block unit-from-zero)
  ;; The fallthrough of an ordered test proves index < limit. Equality
  ;; needs the stronger proof that the counter cannot skip the limit.
  (let* ((from (arc-from edge))
         (test (car (last (bb-instructions from))))
         (next (find :next (bb-outgoing from) :key #'arc-kind)))
    (when (and test next (null (rest (bb-incoming (arc-to next))))
               (dominates-block-p (arc-to next) block)
               (dominates-block-p (arc-to next) (arc-from latch))
               (or (and (eq (arc-kind edge) :exit)
                        (member (instruction-op test) '(:exit-ge :branch-real-ge)))
                   (and unit-from-zero (eq (arc-kind edge) :eq)
                        (eq (instruction-op test) :branch-eq))))
      (let* ((args (instruction-inputs test))
             (x (copy-source (first args))) (y (copy-source (second args)))
             (bound (cond ((eq x index) y)
                          ((and (eq (arc-kind edge) :eq) (eq y index)) x))))
        (when bound
          (let ((size (literal-step bound)))
            ;; A literal can be loaded inside the loop. A computed
            ;; length must already be available at the preheader.
            (cond ((typep size '(integer 1 #x3fffffff)) size)
                  ((and (dominates-block-p (ssa-name-block bound) preheader)
                        (vector-length-bound-p bound owner))
                   0))))))))

(defun record-vector-induction (proofs edge index update step)
  ;; The exit proof covers the test, including the final overshoot.
  ;; The update itself may precede the test even when the backedge
  ;; follows it. Require the continuing edge to dominate that operation.
  (let* ((from (arc-from edge))
         (test (car (last (bb-instructions from))))
         (next (find :next (bb-outgoing from) :key #'arc-kind)))
    (when (eq (arc-kind edge) :exit)
      (setf (gethash test proofs) :compare))
    (when (and (eq (instruction-op update) :add)
               (dominates-block-p (arc-to next)
                                  (ssa-name-block (first (instruction-results update)))))
      (let ((args (instruction-inputs update)))
        (setf (gethash update proofs)
              (cons (if (eq index (copy-source (first args))) (first args) (second args))
                    (ash step 1)))))))

(defun vector-index-minimum (regions block args &optional proofs invariant)
  (let ((owner (copy-source (first args)))
        (index (copy-source (second args))))
    (and (or (eq (ssa-name-origin owner) :entry) (eq owner invariant))
         (eq (ssa-name-origin index) :phi)
         (let* ((head (ssa-name-block index))
                (region (find head regions :key #'natural-loop-header))
                (backs (and region (natural-loop-backedges region)))
                (slot (position index (bb-parameters head))))
           (when (and slot backs (null (rest backs)))
             (let* ((pre (natural-loop-preheader region))
                    (entry (first (bb-outgoing pre)))
                    (latch (first backs))
                    (seed (literal-step (nth slot (arc-arguments entry)))))
               ;; On the checked vector layout even the last index plus
               ;; this positive step fits a fixnum. The test dominates
               ;; both the use and every trip back to the header.
               (multiple-value-bind (step update)
                   (latch-stride index (nth slot (arc-arguments latch)))
                 (when (and (typep seed '(integer 0 #x3fffffff))
                            (typep step '(integer 1 #x3fffffff)))
                   (loop for edge in (natural-loop-exits region)
                         for size = (vector-exit-minimum edge index owner pre latch block
                                                         (and (zerop seed) (= step 1)))
                         when size do
                           (when proofs (record-vector-induction proofs edge index update step))
                           (return size))))))))))

(defun vector-loop-minimum (machine block op &optional proofs)
  ;; Independent OSR imports could bypass the length and induction seed.
  (and (eq (machine-function-target machine) :x64)
       (not (machine-function-osr-headers machine))
       (not (cfg-origins (machine-function-cfg machine)))
       (vector-index-minimum (machine-function-regions machine) block
                             (machine-op-inputs op) proofs)))

(defun vector-induction-proofs (machine)
  ;; A local layout check at a read cannot protect the earlier loop
  ;; comparison. Only use reads covered by a function entry guard.
  (let ((checks (machine-function-entry-checks machine)) proofs)
    (when (and checks (eq :x64 (machine-function-target machine)))
      (dolist (block (cfg-blocks (machine-function-cfg machine)))
        (dolist (op (aref (machine-function-blocks machine) (bb-index block)))
          (when (or (member (machine-op-opcode op) '(:octet-read :u16-read))
                    (and (eq :vector-read (machine-op-opcode op))
                         (or (eq :svref (instruction-op (machine-op-source op)))
                             (and (consp (cdar checks)) (eq :vector (second (first checks)))))))
            (unless proofs (setf proofs (make-hash-table)))
            (vector-loop-minimum machine block op proofs)))))
    proofs))

(defun select-vector-inductions (machine)
  (let ((proofs (vector-induction-proofs machine)) forwarded)
    (when proofs
      (dolist (block (cfg-blocks (machine-function-cfg machine)))
        (dolist (op (aref (machine-function-blocks machine) (bb-index block)))
          (let* ((inst (machine-op-source op)) (proof (gethash inst proofs)))
            (cond ((eq proof :compare)
                   (let* ((args (machine-op-inputs op))
                          (index (copy-source (first args) block)))
                     (unless (eq index (first args))
                       (setf (machine-op-inputs op) (list index (second args))
                             forwarded t)))
                   (setf (machine-op-clobbers op) '(:flags)
                         (machine-op-fixnum-mask op) 3))
                  ((and proof (member (machine-op-opcode op) '(:generic-arithmetic :guard-add))
                        (member (instruction-op inst) '(:add :sub)))
                   (setf (machine-op-opcode op) :add
                         (machine-op-inputs op) (list (car proof))
                         (machine-op-immediate op) (cdr proof)
                         (machine-op-tie op) (two-address-tie (machine-function-target machine))
                         (machine-op-clobbers op) '(:flags)
                         (machine-op-fixnum-mask op) 0
                         (machine-op-no-overflow op) :induction
                         (gethash (instruction-id inst) (machine-function-sites machine)) op)))))))
    forwarded))

(defun svref-bounds-proved-p (machine block op)
  (eql 0 (vector-loop-minimum machine block op)))

(defun plain-loop-entry-p (machine)
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg)))
    (and (machine-function-regions machine)
         (member (machine-function-target machine) '(:x64 :s390x))
         (not (or (cfg-origins cfg) (machine-function-osr-headers machine)
                  (machine-function-entry-checks machine)
                  (core-function-minimum core) (core-function-rest-p core)))
         ;; Lowered kernels have synthetic homes and PCs without a
         ;; matching T1 body.
         (not (loop for form in (core-function-operations core)
                    thereis (member (second form)
                                    '(:double-reduce :double-map :double-run :octet-sum)))))))

(defun guard-entry-limits (machine)
  ;; A counted loop over an unchanged argument needs one tag test.
  ;; Copy chains stop at phis. Only a matching T1 entry can recover
  ;; from a miss before the first effect.
  (when (and *hoist-loop-tests* *allocated-tests*)
    (let ((arity (core-function-arity (cfg-core (machine-function-cfg machine)))))
      (dolist (region (machine-function-regions machine))
        (let* ((iv (counted-induction region))
               (bound (and iv (copy-source (induction-bound iv)))))
          (when (and bound (eq (ssa-name-origin bound) :entry)
                     (< (ssa-name-variable bound) arity))
            (pushnew (list (ssa-name-variable bound))
                     (machine-function-entry-checks machine) :test #'equal)))))))

(defun guard-loop-arguments (machine declared-p)
  ;; Declarations guide speculation. Only the entry check proves the tag.
  (let ((core (cfg-core (machine-function-cfg machine))))
    (when (plain-loop-entry-p machine)
      (loop for (home . spec) in (core-function-types core)
            when (and declared-p (< home (core-function-arity core)) (eq spec 'fixnum))
              do (pushnew (list home) (machine-function-entry-checks machine) :test #'equal))
      ;; A bound alone does not authorize speculative arithmetic steps.
      (unless (machine-function-entry-checks machine)
        (return-from guard-loop-arguments (guard-entry-limits machine)))
      ;; Extend a guarded loop entry with one sampled array layout.
      ;; No length or index is implied by this check. The s390x entry
      ;; encoder has no sampled layouts.
      (loop for ops across (if (eq (machine-function-target machine) :x64) (machine-function-blocks machine) #())
            do
        (dolist (op ops)
          (when (or (eq (machine-op-opcode op) :guard-octet-store)
                    (and (eq (machine-op-opcode op) :guard-aref)
                         (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+)))
            (let* ((owner (copy-source (first (machine-op-inputs op))))
                   (home (ssa-name-variable owner)))
              (when (and (eq (ssa-name-origin owner) :entry)
                         (< home (core-function-arity core))
                         (not (assoc home (machine-function-entry-checks machine))))
                (push (list home :octets 0 (instruction-id (machine-op-source op)))
                      (machine-function-entry-checks machine))
                (return-from guard-loop-arguments (machine-function-entry-checks machine)))))))
      (machine-function-entry-checks machine))))

(defun discharge-fixnum-guards (machine &optional helper)
  (let* ((guard-steps (and helper (guard-loop-arguments machine t)))
         (forwarded nil)
         (blocks (machine-function-blocks machine))
         (order (cfg-blocks (machine-function-cfg machine)))
         (entries (make-array (length blocks) :initial-element :unseen))
         (exits (make-array (length blocks) :initial-element :unseen))
         (changed t))
    (loop while changed do
      (setf changed nil)
      (dolist (block order)
        (let* ((i (bb-index block)) (facts (incoming-fixnums machine block exits)))
          (unless (equal facts (aref entries i))
            (setf (aref entries i) facts changed t)
            (dolist (op (aref blocks i)) (setf facts (fixnum-success op facts block guard-steps)))
            (setf (aref exits i) facts)))))
    (setf (machine-function-fixnum-entries machine) entries)
    (loop for block in order for ops = (aref blocks (bb-index block))
          for entry = (aref entries (bb-index block)) do
      (let ((facts entry))
        (assert (not (eq facts :unseen)))
        (dolist (op ops)
          ;; Commit exactly the transfers used by the fixed point. Overflow
          ;; resumes in baseline before the operation can produce a bignum.
          (when (and guard-steps (guardable-step-p op facts))
            (let ((inst (machine-op-source op)))
              (setf (machine-op-opcode op) (if (eq (instruction-op inst) :add) :guard-add :guard-sub)
                    (machine-op-clobbers op) '(:flags)
                    (gethash (instruction-id inst) (machine-function-sites machine)) op)))
          ;; An exiting arithmetic guard proves a fixnum only on its
          ;; normal continuation. Use the converged facts so a join
          ;; or an OSR entry cannot inherit a bypassed guard.
          (when (and (eq (machine-function-target machine) :x64)
                     (or (and (eq (machine-op-opcode op) :leaf)
                              (eq (instruction-op (machine-op-source op)) :fixnum-test))
                         (and (eq (machine-op-opcode op) :guard-field)
                              (field-write-bounds (machine-op-immediate op))))
                     (null (machine-op-interval-proof op))
                     (member (first (machine-op-inputs op)) facts))
            (setf (machine-op-fixnum-mask op) 1))
          ;; A real comparison needs the returning numeric helper unless
          ;; both original operands are proven fixnums on every path.
          (when (and (member (machine-function-target machine) '(:x64 :s390x))
                     (eq (machine-op-opcode op) :template)
                     (eq (instruction-op (machine-op-source op)) :branch-real-ge)
                     (zerop (machine-op-fixnum-mask op))
                     (= 2 (length (machine-op-inputs op)))
                     (every (lambda (arg) (member arg facts)) (machine-op-inputs op)))
            (setf (machine-op-clobbers op) '(:flags)
                  (machine-op-fixnum-mask op) 3)
            ;; A proven comparison needs no returning helper. Keep the
            ;; source live for both the comparison and the T1 copy home.
            (let* ((args (machine-op-inputs op)) (source (copy-source (first args) block)))
              (when (and (not (eq source (first args))) (member source facts)
                         (not (machine-function-osr-headers machine))
                         (not (cfg-origins (machine-function-cfg machine))))
                (setf (machine-op-inputs op) (list source (second args))
                      forwarded t))))
          ;; Otherwise compare fixnums inline and reach the noncollecting
          ;; numeric helper from a cold stub that saves live registers,
          ;; as GENERIC-ARITHMETIC does, instead of clobbering everything.
          (when (and (member (machine-function-target machine) '(:x64 :s390x))
                     (eq (machine-op-opcode op) :template)
                     (eq (instruction-op (machine-op-source op)) :branch-real-ge)
                     (member :all (machine-op-clobbers op))
                     (= 2 (length (machine-op-inputs op)))
                     (instruction-before (machine-op-source op))
                     (fourth (instruction-args (machine-op-source op)))
                     ;; The stack-only SSA preview has no assigned emitter
                     ;; or cold stub. Keep the template's full clobber set.
                     (or (eq (machine-function-target machine) :s390x)
                         (and (fboundp 'x64-entry-test-id)
                              (not (eql (instruction-id (machine-op-source op))
                                        (x64-entry-test-id (cfg-core (machine-function-cfg machine))))))))
            (setf (machine-op-clobbers op) '(:slow-arithmetic :flags)
                  (machine-op-fixnum-mask op)
                  (loop for arg in (machine-op-inputs op) for bit from 0
                        sum (if (member arg facts) (ash 1 bit) 0))))
          ;; A tag fact alone cannot remove the unsigned bounds check.
          (when (checked-index-p op)
            (let ((bounded (and (svref-leaf-p op) (svref-bounds-proved-p machine block op))))
              (when (or bounded (member (second (machine-op-inputs op)) facts))
                (setf (machine-op-fixnum-mask op) 2
                      (machine-op-in-bounds op) bounded))))
          (when (or (signed-loop-comparison-p op)
                    (and (eq (machine-op-opcode op) :leaf)
                         (eq (instruction-op (machine-op-source op)) :try-ash))
                    (member (machine-op-opcode op) '(:guard-add :guard-sub :guard-product :generic-arithmetic)))
            (loop for arg in (machine-op-inputs op) for bit from 0
                  when (member arg facts) do
                    (setf (machine-op-fixnum-mask op)
                          (logior (ash 1 bit) (machine-op-fixnum-mask op))))
            ;; Generic +/- may return a bignum through the helper.
            ;; Only guarded operations can drop the overflow edge.
            (when (and (member (machine-op-opcode op) '(:guard-add :guard-sub))
                       (eq (machine-function-target machine) :x64)
                       (not (cfg-origins (machine-function-cfg machine)))
                       (guarded-range-safe-p machine op block))
              (setf (machine-op-no-overflow op) t)))
          (setf facts (fixnum-success op facts block)))))
    forwarded))

(defun bounded-index-minimum (machine op)
  ;; Use the joined interval at this access. A masked backedge alone
  ;; says nothing about the initial value. Leave strided loops to the
  ;; induction proof, which also reasons about the update.
  (let* ((ranges (machine-function-index-ranges machine))
         (index (copy-source (second (machine-op-inputs op))))
         (source (ssa-name-origin index))
         (bounds (and ranges (not (cfg-origins (machine-function-cfg machine)))
                      (second (gethash (machine-op-source op) ranges)))))
    (when (and (integer-fact-p bounds) (<= 0 (car bounds) (cdr bounds) #x3ffffffe)
               (or (and (instruction-p source) (eq :word-inline (instruction-op source)))
                   (and (eq :phi source)
                        (let* ((head (ssa-name-block index))
                               (slot (position index (bb-parameters head))))
                          (and slot (some (lambda (edge)
                                            (masked-index-minimum (nth slot (arc-arguments edge))))
                                          (bb-incoming head)))))))
      (1+ (cdr bounds)))))

(defun sampled-index-minimum (machine block op)
  (let ((args (machine-op-inputs op)))
    (when (and (not (machine-function-osr-headers machine))
               (eq (ssa-name-origin (copy-source (first args))) :entry))
      (or (and (or (eq (instruction-op (machine-op-source op)) :aref)
                   (member (machine-op-opcode op) '(:guard-u16-store :u16-write)))
               (masked-index-minimum (second args)))
          (and (eq (instruction-op (machine-op-source op)) :aref)
               (vector-loop-minimum machine block op))
          (bounded-index-minimum machine op)))))

(defun guard-helper-arrays (machine)
  ;; Each owner gets its own failure site. The most demanding
  ;; access supplies the length check. An unbounded store only
  ;; contributes layout evidence and retains its local index check.
  (let* ((cfg (machine-function-cfg machine))
         (arity (core-function-arity (cfg-core cfg)))
         (blocks (machine-function-blocks machine))
         (checks nil))
    (dolist (block (cfg-blocks cfg))
      (dolist (op (aref blocks (bb-index block)))
        (when (or (member (machine-op-opcode op) '(:guard-aref :guard-vector-store))
                  (and (eq (machine-op-opcode op) :guard-u16-store)
                       (eq (machine-op-interval-proof op) :range)
                       (machine-function-index-ranges machine)))
          (let* ((layout (machine-op-immediate op))
                 (kind (cond ((eql layout egcl.abi::+octet-vector-layout+) :octets)
                             ((eql layout egcl.abi::+u16-vector-layout+) :u16s)
                             ((eql layout egcl.abi::+simple-vector-layout+) :vector)))
                 (owner (copy-source (first (machine-op-inputs op))))
                 (home (ssa-name-variable owner))
                 (check (assoc home checks))
                 (size (and kind (sampled-index-minimum machine block op))))
            (when (and kind (eq (ssa-name-origin owner) :entry) (< home arity)
                       (or size (eq (machine-op-opcode op) :guard-vector-store))
                       (or (not check) (eq kind (second check))))
              (cond ((not check)
                     (push (list home kind (or size 0) (instruction-id (machine-op-source op))) checks))
                    ((and size (or (> size (third check)) (zerop (third check))))
                     (setf (third check) size (fourth check) (instruction-id (machine-op-source op)))))
              (when size
                (setf (machine-op-opcode op)
                      (cond ((eq kind :octets) :octet-read)
                            ((eq kind :u16s)
                             (if (eq (machine-op-opcode op) :guard-u16-store) :u16-write :u16-read))
                            ((eq (machine-op-opcode op) :guard-vector-store) :vector-write)
                            (t :vector-read)))))))))
    (when checks (setf (machine-function-entry-checks machine) checks))))

(defun guard-helper-vectors (machine)
  ;; Only a promoted helper has the matching baseline for an entry
  ;; miss. Length is proved separately, so zero is a valid minimum.
  (let* ((core (cfg-core (machine-function-cfg machine)))
         (arity (core-function-arity core)))
    (when (and (eq (machine-function-target machine) :x64)
               (not (or (core-function-minimum core) (core-function-rest-p core)
                        (machine-function-entry-checks machine)
                        (machine-function-osr-headers machine))))
      (loop for block in (cfg-blocks (machine-function-cfg machine))
            for ops = (aref (machine-function-blocks machine) (bb-index block)) do
        (dolist (op ops)
          (when (and (svref-leaf-p op) (svref-bounds-proved-p machine block op))
            (let* ((owner (copy-source (first (machine-op-inputs op))))
                   (home (ssa-name-variable owner))
                   (id (instruction-id (machine-op-source op))))
              (when (< home arity)
                (pushnew (cons home 0) (machine-function-entry-checks machine) :key #'car)
                (setf (machine-op-opcode op) :vector-read
                      (machine-op-in-bounds op) t
                      (machine-op-fixnum-mask op) 2
                      (machine-op-clobbers op) nil
                      (gethash id (machine-function-sites machine)) op))))))
      (unless (machine-function-entry-checks machine)
        (guard-helper-arrays machine)))))

(defun vector-read-epochs (blocks)
  ;; Don't allocate memory state for a function without two reads.
  (let ((reads 0))
    (loop for ops across blocks do
      (dolist (op ops)
        (when (and (svref-leaf-p op) (= 2 (incf reads)))
          (return-from vector-read-epochs (make-array (length blocks) :initial-element nil)))))))

(defun incoming-read-epoch (block epochs)
  ;; A backedge without a known outgoing state also breaks the proof.
  (let ((incoming (bb-incoming block)))
    (when incoming
      (let ((value (aref epochs (bb-index (arc-from (first incoming))))))
        (and value
             (loop for edge in (rest incoming)
                   always (eql value (aref epochs (bb-index (arc-from edge)))))
             value)))))

(defun number-machine-expressions (machine)
  ;; Equal value numbers describe the same tagged value on successful
  ;; paths. Only a reaching name can supply it. Never extend a live range
  ;; across an edge that did not already carry the result (including GC).
  (let* ((numbers (make-hash-table)) (expressions (make-hash-table :test #'equal))
         (next 0) (blocks (machine-function-blocks machine))
         (epochs (vector-read-epochs blocks)) (epoch nil))
    (labels ((value-id (name)
               (or (gethash name numbers) (setf (gethash name numbers) (incf next))))
             (key (inst)
               (let* ((op (instruction-op inst))
                      (args (tagged-operands (instruction-inputs inst)))
                      (a (value-id (first args))) (b (value-id (second args))))
                 (assert (= 2 (length args)))
                 (cond ((eq op :svref) (list op a b epoch))
                       ((and (member op '(:add :logand :logior :logxor)) (> a b)) (list op b a))
                       (t (list op a b))))))
      (dolist (block (cfg-blocks (machine-function-cfg machine)))
        (when epochs (setf epoch (or (incoming-read-epoch block epochs) (incf next))))
        (let ((available (bb-parameters block)))
          (dolist (op (aref blocks (bb-index block)))
            (let* ((inst (machine-op-source op))
                   (dst (first (machine-op-outputs op))))
              (cond
                ((eq (machine-op-opcode op) :copy)
                 (setf (gethash dst numbers) (value-id (first (machine-op-inputs op))))
                 (push dst available))
                ((or (member (machine-op-opcode op) '(:guard-add :guard-sub :add :sub :logand :logior :logxor))
                     (and epochs (svref-leaf-p op)))
                 (let* ((key (key inst)) (old (gethash key expressions))
                        (source (and old (find old available :key (lambda (n) (gethash n numbers))))))
                   (when source
                     (assert (dominates-block-p (ssa-name-block source) block))
                     (pushnew block (machine-function-reused-blocks machine))
                     ;; Retain the original resume state and result name.
                     ;; An SVREF leaf normally bypasses the site table.
                     ;; Its replacement uses the assigned copy emitter.
                     (setf (gethash (instruction-id inst) (machine-function-sites machine)) op
                           (machine-op-opcode op) :copy
                           (machine-op-inputs op) (list source)
                           (machine-op-immediate op) nil
                           (machine-op-clobbers op) nil
                           (machine-op-tie op) nil))
                   (setf (gethash dst numbers)
                         (or old (setf (gethash key expressions) (incf next))))
                   (push dst available)))
                ;; Treat every store as an alias. Even a returning
                ;; numeric helper or poll may invalidate a read.
                ((and epochs (not (member (instruction-op inst)
                                          '(:label :jump :branch-nil :branch-eq :constant :nil))))
                 (setf epoch (incf next)))))))
        (when epochs (setf (aref epochs (bb-index block)) epoch))))))

(defun prune-unused-results (machine)
  ;; Keep the Core instruction and its PC for recovery. Only the selected
  ;; computation disappears, before it can create register or spill demand.
  (let ((needed (make-hash-table)) (blocks (machine-function-blocks machine)))
    (flet ((keep (names)
             (dolist (name names) (setf (gethash name needed) t))))
      (dolist (block (cfg-blocks (machine-function-cfg machine)))
        (clrhash needed)
        (dolist (edge (bb-outgoing block)) (keep (arc-arguments edge)))
        (dolist (op (reverse (aref blocks (bb-index block))))
          (let* ((inst (machine-op-source op)) (results (machine-op-outputs op)))
            (keep (recovery-names (instruction-after inst)))
            (when (and results (null (rest results)) (not (gethash (first results) needed)))
              (case (machine-op-opcode op)
                ((:copy :literal :add :sub :logand :logior :logxor)
                 ;; Only proven arithmetic is pure. A guard or generic
                 ;; helper can still signal a condition.
                 (setf (machine-op-opcode op) :dead
                       (machine-op-inputs op) nil (machine-op-outputs op) nil
                       (machine-op-immediate op) nil (machine-op-tie op) nil
                       (machine-op-clobbers op) nil))
                ((:guard-octet-store :guard-u16-store :guard-vector-store :vector-write :u16-write :guard-field)
                 ;; The miss resumes before the mutation. Neither exit
                 ;; needs a destination for the unused assignment value.
                 (setf (machine-op-outputs op) nil))
                (:template
                 ;; SETF still performs the checked mutation and barrier.
                 ;; Only its redundant return to a frame home disappears.
                 (when (member (instruction-op inst) '(:store :svstore :char-store :schar-store))
                   (unless (machine-function-unused-store-results machine)
                     (setf (machine-function-unused-store-results machine) (make-hash-table)))
                   (setf (gethash (instruction-id inst) (machine-function-unused-store-results machine)) t
                         (machine-op-outputs op) nil)))
                (:leaf
                 ;; Keep the checking operation, including its error
                 ;; edge. Only the field load and result store disappear.
                 (when (member (instruction-op inst) '(:car :cdr :svref :svstore :schar-store))
                   (setf (machine-op-outputs op) nil)))))
            (keep (machine-op-inputs op))
            (keep (recovery-inputs (recovery-names (instruction-before inst)) op))))))))

(defun attach-liveness (machine &optional helper)
  (when (and (eq (machine-function-target machine) :x64)
             (null (machine-function-osr-headers machine))
             (null (cfg-origins (machine-function-cfg machine))))
    (number-machine-expressions machine)
    (prune-unused-results machine))
  ;; Select proven increments before the fixnum dataflow pass so that
  ;; declarations see the exact result of ADD, including across blocks.
  (when helper
    (guard-helper-vectors machine)
    (when (select-vector-inductions machine)
      (prune-unused-results machine)))
  (when (loop for ops across (machine-function-blocks machine)
              thereis (loop for op in ops
                            thereis (or (plusp (machine-op-fixnum-mask op))
                                        (checked-index-p op)
                                        (signed-loop-comparison-p op)
                                        (and (member (machine-function-target machine) '(:x64 :s390x))
                                             (eq (instruction-op (machine-op-source op)) :branch-real-ge))
                                        (member (machine-op-opcode op) '(:guard-add :guard-sub :guard-product :generic-arithmetic)))))
    (when (discharge-fixnum-guards machine helper)
      (prune-unused-results machine)))
  (setf (machine-function-liveness machine)
        (mark-loop-homes machine (verify-live-plan machine (compute-live-plan machine))))
  machine)

(defun build-live-machine (core definition revision &key (target egcl.abi::*machine-target*) (optimize t) guard-fixnums rotate group)
  (let* ((helper (eq guard-fixnums :helper))
         (forced (eq guard-fixnums :assigned))
         (machine (build-selected-ssa core definition revision :target target :optimize optimize
                                      :guard-fixnums (cond (helper :counters) (forced t) (t guard-fixnums))
                                      :rotate rotate :group group)))
    (when (and forced optimize) (guard-loop-arguments machine nil))
    (attach-liveness machine (and helper optimize))))
