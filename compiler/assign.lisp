;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Tagged and single-float register allocation for selected T2 operations.
(in-package #:egcl.xc)

(defstruct fragment name segment start end location (weight 0))
(defstruct frame-recipe point depth sources)
(defstruct fragment-index pieces (cursor 0))
(defstruct assignment bank single-bank singles fragments splits edges indexes
  (fixed (make-hash-table))
  (recipes (make-hash-table :test #'equal)) (spill-count 0))

(defvar *direct-operands* t "Use allocated inputs for vector reads and guarded arithmetic.")

(defun guard-result-register (target kind dst lhs rhs recipe)
  "Return a result register and the input to restore on overflow.
A tag miss always sees both inputs untouched. A distinct second input
lets the overflow edge invert an in-place operation modulo word size."
  (cond ((or (not *direct-operands*) (not (eq :reg (first dst)))) 0)
        ((and (equal lhs rhs) (equal dst lhs)) 0)
        ((equal dst lhs) (values (second dst) :left))
        ((equal dst rhs)
         ;; Two-operand SUB cannot reuse its right input as the result.
         ;; AArch64 SUBS has a separate destination.
         (if (and (target-capable-p target :two-address) (eq kind :guard-sub)) 0
             (values (second dst) :right)))
        ((find dst (frame-recipe-sources recipe) :key #'second :test #'equal) 0)
        (t (second dst))))

(defun canonical-location (name)
  (list :slot (ssa-name-variable name)))

(defun index-fragments (allocation name parts)
  ;; Small ranges keep the list alone. Boundaries are final at this point,
  ;; but locations are still being assigned, so share the fragments.
  (when (nthcdr 8 parts)
    (loop for (a b) on parts while b
          do (assert (<= (fragment-end a) (fragment-start b))))
    (unless (assignment-indexes allocation)
      (setf (assignment-indexes allocation) (make-hash-table)))
    (setf (gethash name (assignment-indexes allocation))
          (make-fragment-index :pieces (coerce parts 'simple-vector)))))

(defun indexed-fragment-at (index point)
  (let* ((v (fragment-index-pieces index))
         (i (fragment-index-cursor index))
         (piece (aref v i))
         (lo 0) (hi (length v)))
    ;; Nearby uses usually stay in this piece or advance one. A new
    ;; pass can jump backwards and a point may fall in a lifetime hole.
    (cond ((< point (fragment-start piece)) (setf hi i))
          ((< point (fragment-end piece)) (return-from indexed-fragment-at piece))
          (t (setf lo (1+ i))
             (when (< lo hi)
               (let ((next (aref v lo)))
                 (when (< point (fragment-end next))
                   (when (<= (fragment-start next) point)
                     (setf (fragment-index-cursor index) lo)
                     (return-from indexed-fragment-at next))
                   (return-from indexed-fragment-at nil)))
               (incf lo))))
    (loop while (< lo hi)
          for mid = (ash (+ lo hi) -1)
          for f = (aref v mid) do
            (cond ((< point (fragment-start f)) (setf hi mid))
                  ((>= point (fragment-end f)) (setf lo (1+ mid)))
                  (t (setf (fragment-index-cursor index) mid)
                     (return f))))))

(defun fragment-at (allocation name point)
  (let* ((indexes (assignment-indexes allocation))
         (index (and indexes (gethash name indexes))))
    (or (if index (indexed-fragment-at index point)
            (loop for f in (gethash name (assignment-fragments allocation))
                  when (and (<= (fragment-start f) point) (< point (fragment-end f)))
                    return f))
        (error "No live location for home ~D at ~D" (ssa-name-variable name) point))))

(defun assigned-location (allocation name point)
  (fragment-location (fragment-at allocation name point)))

;; S and XMM registers carry an unboxed copy of a checked single.
;; The tagged assignment remains valid at every recovery point, so
;; dropping a copy never requires another spill slot or a root map.
(defstruct single-placement op inputs loads result)

(defun single-register-count (target)
  (ecase target (:x64 16) ((:arm64 :aarch64) 32) (:s390x 16)
    (:ppc64le 32)
    ;; Singles stay in 64-bit locals. No unboxed bank yet.
    (:wasm64 2)))

(defun single-register-bank (target)
  ;; Reserve registers 0 and 1 for checked inputs. Each scalar occupies
  ;; the entire architectural vector register, including upper lanes.
  (loop for i from 2 below (single-register-count target) collect i))

(defstruct single-demand reg uses)

(defun allocate-single-run (ops bank table)
  ;; Index demand by SSA name and by physical register. A missing
  ;; input or a result with another use can request a register.
  (let ((demands (make-hash-table)) (resident (make-array 32 :initial-element nil)))
    (loop for op in (reverse ops) for p downfrom (length ops) do
      (dolist (name (machine-op-inputs op))
        (let ((demand (or (gethash name demands)
                          (setf (gethash name demands) (make-single-demand)))))
          (push p (single-demand-uses demand)))))
    (labels ((reserve (demand &optional locked)
               ;; A later input cannot evict the first before the ALU
               ;; reads it. An unread second input has next use P, so
               ;; it cannot lose to any future use of the first.
               (let* ((next (and demand (first (single-demand-uses demand))))
                      (dst (when next
                             (loop with farthest = next with victim
                                   for r in bank
                                   for old = (aref resident r)
                                   for needed = (and old (first (single-demand-uses old)))
                                   unless (eql r locked) do
                                     (unless needed (return r))
                                     (when (> needed farthest)
                                       (setf farthest needed victim r))
                                   finally (return victim)))))
                 (when dst
                   (let ((old (aref resident dst)))
                     (when old (setf (single-demand-reg old) nil))
                     (setf (aref resident dst) demand (single-demand-reg demand) dst)))))
             (consume (demand p)
               (assert (= p (pop (single-demand-uses demand))))))
      (loop for op in ops for p from 1
            for (left right) = (machine-op-inputs op)
            for a = (gethash left demands) for b = (gethash right demands)
            for same = (eq a b)
            for loads = 0 do
        (consume a p)
        (when same (consume a p))
        (let* ((x (or (single-demand-reg a)
                      (progn (setf loads 1) (or (reserve a) 0))))
               (y (if same x
                      (progn
                        (consume b p)
                        (or (single-demand-reg b)
                            (progn (incf loads 2) (or (reserve b x) 1))))))
               (dst (reserve (gethash (first (machine-op-outputs op)) demands))))
          (setf (gethash (instruction-id (machine-op-source op)) table)
                (make-single-placement :op op :inputs (list x y) :loads loads :result dst)))))))

(defun verify-single-registers (machine plan)
  (let ((limit (single-register-count (machine-function-target machine)))
        (table (assignment-singles plan)) (count 0) (mask 0))
    (dolist (r (assignment-single-bank plan))
      (assert (and (integerp r) (<= 2 r) (< r limit) (not (logbitp r mask))))
      (setf mask (logior mask (ash 1 r))))
    (dolist (run (machine-function-single-runs machine))
      (let ((state (make-array limit :initial-element nil)))
        (dolist (op run)
          (let* ((id (instruction-id (machine-op-source op)))
                 (choice (gethash id table))
                 (dst (single-placement-result choice)))
            (incf count)
            (assert (and (eq op (single-placement-op choice))
                         (= 2 (length (single-placement-inputs choice)))))
            (setf (aref state 0) nil (aref state 1) nil)
            (let ((loads (single-placement-loads choice)))
              (assert (typep loads '(unsigned-byte 2)))
              (loop for reg in (single-placement-inputs choice)
                    for name in (machine-op-inputs op) for i from 0
                    when (logbitp i loads) do
                      (assert (or (= reg i) (logbitp reg mask)))
                      (setf (aref state reg) name)))
            ;; Both reads occur after both loads. Check for accidental
            ;; aliasing even when each load was individually legal.
            (loop for reg in (single-placement-inputs choice)
                  for name in (machine-op-inputs op)
                  do (assert (eq name (aref state reg))))
            (when dst
              (assert (logbitp dst mask))
              (setf (aref state dst) (first (machine-op-outputs op))))))))
    (assert (= count (hash-table-count table)))))

(defun single-locations (machine choice)
  (let* ((op (single-placement-op choice))
         (plan (machine-function-assignment machine))
         (at (gethash op (live-plan-positions (machine-function-liveness machine)))))
    (values (loop for name in (machine-op-inputs op)
                  collect (assigned-location plan name at))
            (assigned-location plan (first (machine-op-outputs op)) (+ at 2)))))

;;; A language frontend can list an indirect SAVE-INVOKE whose results all
;;; return through an adjacent RETURN-SAVED. Only such a site takes its
;;; arguments in registers like INVOKE. Every other SAVE-INVOKE keeps the
;;; template's canonical homes, as all of them did before.
(defun call-kind (machine inst)
  (if (and (eq (instruction-op inst) :save-invoke)
           (member (instruction-id inst)
                   (core-function-tail-calls (cfg-core (machine-function-cfg machine)))))
      :tail-invoke
      (instruction-op inst)))

(defvar *register-call-arguments* t
  "Let x64 register arguments that die at their call stay in registers.")

;;; An x64 CALL reads its register arguments in the fixed prefix,
;;; before anything is clobbered. Map each such barrier to those inputs.
(defun call-argument-barriers (machine)
  (let ((table (make-hash-table)))
    (when (and *register-call-arguments* (eq (machine-function-target machine) :x64))
      (let ((positions (live-plan-positions (machine-function-liveness machine)))
            (count (length (argument-registers :x64))))
        (loop for block across (machine-function-blocks machine) do
          (dolist (op block)
            (let ((kind (call-kind machine (machine-op-source op))))
              (when (and (member kind '(:call :invoke :tail-invoke))
                         (member :all (machine-op-clobbers op)))
                (setf (gethash (1+ (gethash op positions)) table)
                      ;; The template reads an indirect callee from its
                      ;; home. Passing it as an argument as well, as in
                      ;; (funcall f f), must not keep it in a register.
                      ;; NIL holds the position of that argument.
                      (loop with callee = (and (member kind '(:invoke :tail-invoke))
                                               (first (machine-op-inputs op)))
                            for name in (transfer-inputs kind (machine-op-inputs op))
                            repeat count collect (if (eq name callee) nil name)))))))))
    table))

(defvar *call-spill-slots* t
  "Let values live across an x64 call use any stack slot, not only their home.")

;;; A call template reads its stack arguments and INVOKE's callable from
;;; their homes and commits its result to the result's home. Every other
;;; value live across the call only needs some traced stack slot. Map each
;;; such barrier position to the names that must still use their homes.
;;; Other full-clobber templates keep the complete window in homes.
(defconstant +call-spill-homes+ 48
  "Largest home count that still leaves sparse map bits for call spills.")

(defvar *unpin-call-results* nil
  "Let an x64 call result go straight to its assigned location. The
emitter must then use the result-register path, so callers bind this
only for bodies emitted without OSR entries, forced exits or inline
encoders.")

(defun unpinned-call-results-p (machine)
  ;; The emitter's result-register path also requires these. Decide once
  ;; at allocation, so that verification sees the same windows.
  (unless (machine-function-free-call-results machine)
    (setf (machine-function-free-call-results machine)
          (if (and *unpin-call-results*
                   (not (machine-function-entry-checks machine))
                   (not (cfg-origins (machine-function-cfg machine)))
                   (not egcl.abi::*profile-t1*))
              :yes :no)))
  (eq :yes (machine-function-free-call-results machine)))

(defun call-home-pins (machine)
  ;; Spill slots follow the homes. Sparse root maps name only slots
  ;; below 64, so a large frame keeps its call-crossing values in homes.
  (let ((table (make-hash-table)))
    (when (and *call-spill-slots* (eq (machine-function-target machine) :x64)
               (<= (core-function-homes (cfg-core (machine-function-cfg machine)))
                   +call-spill-homes+))
      (let ((positions (live-plan-positions (machine-function-liveness machine)))
            (unpinned (unpinned-call-results-p machine)))
        (loop for block across (machine-function-blocks machine) do
          (dolist (op block)
            (let ((kind (call-kind machine (machine-op-source op))))
              (when (and (member kind '(:call :invoke :tail-invoke))
                         (member :all (machine-op-clobbers op)))
                (setf (gethash (1+ (gethash op positions)) table)
                      (list (append (when (member kind '(:invoke :tail-invoke))
                                      (list (first (machine-op-inputs op))))
                                    (nthcdr (length (argument-registers :x64))
                                            (transfer-inputs kind (machine-op-inputs op)))
                                    (unless unpinned (machine-op-outputs op)))
                            (machine-op-inputs op)
                            ;; A free result starts after the clobber
                            ;; and needs no window at all.
                            (when unpinned (machine-op-outputs op))))))))))
    table))

(defun free-call-result-p (pins name barrier)
  (member name (third (gethash barrier pins))))

(defun home-window-p (pins name barrier end)
  ;; True when NAME, whose segment ends at END, must sit in its canonical
  ;; home across BARRIER. An input that dies at the call does not cross
  ;; it. It stays in its home, where call shortcuts expect it.
  ;; An argument already owns its home, so it gains nothing elsewhere.
  (let ((entry (gethash barrier pins)))
    (or (null entry)
        (eq :entry (ssa-name-origin name))
        (member name (first entry))
        (and (member name (second entry)) (<= end barrier)))))

(defun register-argument-p (barriers name barrier end)
  ;; Dying at the call: its value is not needed once the prefix has run.
  (and (<= end barrier) (member name (gethash barrier barriers))))

(defun split-interval (range live &optional (barriers (make-hash-table))
                                             (pins (make-hash-table)))
  ;; Shared templates consume and commit homes. Reserve the complete
  ;; input/clobber/output window. Empty gaps and recovery-only portions
  ;; can stay in their homes without a register round trip. A register
  ;; argument that dies at its call needs no window.
  (let ((name (live-interval-name range)) parts)
    (dolist (segment (live-interval-segments range))
      (let* ((b (live-segment-block segment))
             (block (aref (live-plan-blocks live) (bb-index b)))
             (cursor (live-segment-start segment))
             (end (live-segment-end segment))
             (uses (live-segment-uses segment)))
        (flet ((emit-until (limit fixed)
                 (let ((stop (min limit end)))
                   (when (< cursor stop)
                     (let ((cost 0))
                       (loop while (and uses (< (live-use-point (first uses)) stop))
                             for use = (pop uses)
                             when (and (eq :input (live-use-kind use))
                                       (not (eq :return (instruction-op
                                                         (machine-op-source (live-use-owner use))))))
                               do (incf cost (live-use-weight use)))
                       (push (make-fragment :name name :segment segment :start cursor :end stop
                                            :weight (if fixed 0 cost)
                                            :location (case fixed
                                                        ((nil) nil)
                                                        (:stack (list :stack))
                                                        (t (canonical-location name))))
                             parts))
                     (setf cursor stop)))))
          (unless (live-segment-stay-home segment)
            (loop for barrier in (live-block-barriers block) while (< cursor end) do
              (cond
                ((free-call-result-p pins name barrier))
                ((register-argument-p barriers name barrier end)
                 (emit-until end nil))
                (t
                  (progn (emit-until (1- barrier) nil)
                         (emit-until (+ barrier 2)
                                     (if (home-window-p pins name barrier end) t :stack)))))))
          (emit-until end (live-segment-stay-home segment)))))
    (nreverse parts)))

(defun fragments-conflict-p (a b)
  (and (< (fragment-start a) (fragment-end b))
       (< (fragment-start b) (fragment-end a))))

(defvar *coalesce-phis* t "Carry register demand through SSA joins.")

(defvar *coalesce-copies* t
  "Join a copy's source and result into one allocation family when their
live ranges are disjoint, so both can share a register.")

(defun coalesce-copy-links (machine links)
  ;; Union phi families first, then each copy whose families never
  ;; overlap. A family shares a register only if all its pieces are
  ;; disjoint, so check every segment of both families before joining.
  (let* ((live (machine-function-liveness machine))
         (parent (make-hash-table)) (members (make-hash-table)))
    (labels ((find-root (name)
               (let ((up (gethash name parent)))
                 (if (or (null up) (eq up name)) name
                     (setf (gethash name parent) (find-root up)))))
             (segments (root)
               (loop for name in (or (gethash root members) (list root))
                     for range = (gethash name (live-plan-by-name live))
                     when range append (live-interval-segments range)))
             (overlap-p (a b)
               (let ((sa (segments a)) (sb (segments b)))
                 (loop for x in sa thereis
                   (loop for y in sb thereis
                     (and (eq (live-segment-block x) (live-segment-block y))
                          (< (live-segment-start x) (live-segment-end y))
                          (< (live-segment-start y) (live-segment-end x)))))))
             (join (a b)
               (let ((ra (find-root a)) (rb (find-root b)))
                 (unless (eq ra rb)
                   (setf (gethash rb parent) ra
                         (gethash ra members) (append (or (gethash ra members) (list ra))
                                                      (or (gethash rb members) (list rb))))
                   t))))
      (maphash (lambda (name others) (dolist (o others) (join name o))) links)
      (loop for block across (machine-function-blocks machine) do
        (dolist (op block)
          (when (eq :copy (machine-op-opcode op))
            (let ((src (first (machine-op-inputs op))) (dst (first (machine-op-outputs op))))
              (when (and src dst (eq :tagged (ssa-name-kind src)) (eq :tagged (ssa-name-kind dst))
                         (gethash src (live-plan-by-name live))
                         (gethash dst (live-plan-by-name live))
                         (not (eq (find-root src) (find-root dst)))
                         (not (overlap-p (find-root src) (find-root dst))))
                (join src dst)
                (push dst (gethash src links))
                (push src (gethash dst links))))))))
    links))

(defun allocation-families (machine)
  ;; SSA construction guarantees each phi argument is the reaching
  ;; definition of the same Core variable. Connect only those names,
  ;; leaving unrelated definitions of a reused home independent.
  ;; Copies may also join families when their live ranges are disjoint.
  (let ((links (make-hash-table)) (seen (make-hash-table))
        (live (machine-function-liveness machine)))
    (when *coalesce-phis*
      (dolist (b (cfg-blocks (machine-function-cfg machine)))
        (dolist (edge (bb-incoming b))
          (loop for name in (bb-parameters b) for arg in (arc-arguments edge)
                when (and (eq :tagged (ssa-name-kind name)) (not (eq name arg)))
                  do (assert (= (ssa-name-variable name) (ssa-name-variable arg)))
                     (push arg (gethash name links))
                     (push name (gethash arg links))))))
    (when (and *coalesce-copies* (eq :x64 (machine-function-target machine)))
      (coalesce-copy-links machine links))
    ;; Iterate in interval order, independent of host hash iteration.
    (loop for range in (live-plan-intervals live)
          for root = (live-interval-name range)
          unless (gethash root seen)
            collect (loop with pending = (list root)
                          while pending for name = (pop pending)
                          unless (gethash name seen)
                            do (setf (gethash name seen) t)
                               (dolist (other (gethash name links)) (push other pending))
                            and collect (gethash name (live-plan-by-name live))))))

(defun extend-register-demand (parts live)
  ;; Each family has at most one reaching value at a block exit.
  ;; Walk backward from real uses, stopping at forced home windows.
  (let ((exits (make-hash-table)) work)
    (dolist (f parts)
      (let* ((b (live-segment-block (fragment-segment f)))
             (block (aref (live-plan-blocks live) (bb-index b))))
        (when (and (bb-incoming b) (not (fragment-location f))
                   (< (fragment-start f) (live-block-exit block))
                   (= (1- (fragment-end f)) (live-block-exit block)))
          (assert (not (gethash b exits)))
          (setf (gethash b exits) f))
        (when (plusp (fragment-weight f)) (push f work))))
    (loop while work for f = (pop work)
          for b = (live-segment-block (fragment-segment f))
          when (= (fragment-start f) (live-block-start (aref (live-plan-blocks live) (bb-index b))))
            do (dolist (edge (bb-incoming b))
                 (let ((pred (gethash (arc-from edge) exits)))
                   (when (and pred (zerop (fragment-weight pred)))
                     (setf (fragment-weight pred) (if (arc-samples edge)
                                                     (1+ (arc-samples edge)) 1))
                     (push pred work))))))
  parts)

(defun immediate-use (op)
  "How OP reads a literal right operand: :ADD for the addend of returning
+ or -, :COMPARE for the right operand of a fixnum comparison that
clobbers only the flags, :REAL-COMPARE for that of a :BRANCH-REAL-GE on
two fixnums, :OTHER for any other returning arithmetic or comparison,
or NIL when it cannot take one."
  (let ((inst (machine-op-source op)) (clobbers (machine-op-clobbers op)))
    (case (machine-op-opcode op)
      (:generic-arithmetic
       (case (instruction-op inst)
         ;; A shift count can be out of range.
         (:ash-right nil)
         ;; The mixed single-float stub reads two registers.
         ((:add :sub) (if (instruction-tag-hint inst) :other :add))
         (t :other)))
      (:template
       (when (member clobbers '((:flags) (:slow-arithmetic :flags)) :test #'equal)
         (let ((fast (equal clobbers '(:flags))))
           (case (instruction-op inst)
             ((:exit-ge :exit-lt :branch-eq) (if fast :compare :other))
             (:branch-real-ge
              (if (and fast (= (machine-op-fixnum-mask op) 3)) :real-compare :other)))))))))

(defun immediate-operand-p (target use tagged)
  "True when TARGET's assigned T2 encodes the tagged fixnum TAGGED as an
immediate for USE, an IMMEDIATE-USE or :MOVE for the input of a copy
or of a return that needs no register."
  (case target
    ;; A sign-extended imm32, and any literal for a move. s390x also
    ;; accepts one in its other assigned tests and returning arithmetic
    ;; when the negated literal, which AGFI may subtract, is one too.
    ((:x64 :s390x)
     (case use
       (:move t)
       ((:add :real-compare) (typep tagged '(signed-byte 32)))
       ((:compare :other) (and (eq target :s390x) (typep tagged '(signed-byte 32))
                               (typep (- tagged) '(signed-byte 32))))))
    ;; ADDS and SUBS take a 12-bit magnitude, optionally shifted by 12.
    ;; CMP and CMN take an unshifted one.
    (:aarch64 (let ((n (abs tagged)))
                (case use
                  (:add (or (< n 4096) (and (zerop (logand n 4095)) (< n (ash 1 24)))))
                  (:compare (< n 4096)))))
    ;; CMPDI takes a signed 16-bit immediate. Every Power path to the
    ;; :NUMERIC phase forces guards today, so no addend is accepted.
    (:ppc64le (and (eq use :compare) (typep tagged '(signed-byte 16))))))

(defun immediate-arithmetic-use-p (machine name use)
  ;; The literal right operand of returning arithmetic (the :NUMERIC
  ;; phase) or of a register comparison (the :COMPARE phase).
  (when (eq (live-use-kind use) :input)
    (let ((op (live-use-owner use)) (value (instruction-immediate (ssa-name-origin name))))
      (and (integerp value)
           (eq name (second (machine-op-inputs op)))
           (not (eq name (first (machine-op-inputs op))))
           (immediate-operand-p (machine-function-target machine) (immediate-use op)
                                (ash value 1))))))

(defun recovery-literal (machine range)
  ;; A local literal needs no storage if every use can materialize it.
  ;; Keep both SSA operands for fixnum proofs and the original snapshot.
  (let* ((name (live-interval-name range)) (origin (ssa-name-origin name))
         (segments (live-interval-segments range)) (part (first segments)))
    (when (and (instruction-p origin) (eq :constant (instruction-op origin))
               (gethash (instruction-id origin) (machine-function-sites machine))
               (null (rest segments)) (not (live-segment-stay-home part))
               (every (lambda (u)
                        (or (eq (live-use-kind u) :recovery)
                            (immediate-arithmetic-use-p machine name u)
                            ;; Copies and register-only returns use a
                            ;; move encoder.
                            (and (eq :input (live-use-kind u))
                                 (let ((op (live-use-owner u)))
                                   (or (eq :copy (machine-op-opcode op))
                                       (and (eq :return (instruction-op (machine-op-source op)))
                                            (null (machine-op-clobbers op)))))
                                 (immediate-operand-p (machine-function-target machine) :move
                                                      (ash (instruction-immediate origin) 1)))))
                      (live-segment-uses part))
               (let* ((blocks (live-plan-blocks (machine-function-liveness machine)))
                      (block (aref blocks (bb-index (live-segment-block part)))))
                 (not (loop for p in (live-block-barriers block)
                            thereis (and (< (live-segment-start part) (+ p 2))
                                         (< (1- p) (live-segment-end part)))))))
      (list :immediate (instruction-immediate origin) (instruction-id origin)))))

(defvar *prefer-ties* nil "Try a common register for copies and two-address chains.")

(defun tie-preferences (machine allocation groups)
  ;; Keep the original coloring units and priorities for fallback. A chain
  ;; is only a preference, and must never make overlapping fragments alias.
  (let ((owner (make-hash-table)) result-ties
        (positions (live-plan-positions (machine-function-liveness machine))))
    (dolist (group groups)
      (let ((chain (cons (length (rest group)) (copy-list (rest group)))))
        (dolist (f (rest group)) (setf (gethash f owner) chain))))
    (loop for block across (machine-function-blocks machine) do
      (dolist (op block)
        (when (or (eq :copy (machine-op-opcode op))
                  (machine-op-tie op)
                  (and (target-capable-p (machine-function-target machine) :two-address)
                       (or (member (machine-op-opcode op) '(:guard-add :guard-sub))
                           (and (eq (machine-op-opcode op) :generic-arithmetic)
                                (member (instruction-op (machine-op-source op)) '(:add :sub))))
                       (not (eq (first (machine-op-inputs op)) (second (machine-op-inputs op))))))
          (let* ((p (gethash op positions))
                 (input (fragment-at allocation (first (machine-op-inputs op)) p))
                 (result (fragment-at allocation (first (machine-op-outputs op)) (+ p 2)))
                 (a (gethash input owner)) (b (gethash result owner)))
            ;; A return-only output has no coloring group. Remember the
            ;; input fragment until real demand has been assigned.
            (when (and a (null b) (member (machine-op-opcode op) '(:generic-arithmetic :copy)))
              (unless result-ties (setf result-ties (make-hash-table)))
              (setf (gethash (fragment-name result) result-ties) input))
            (when (and a b (not (eq a b))
                       (not (loop for x in (rest a) thereis
                              (some (lambda (y) (fragments-conflict-p x y)) (rest b)))))
              ;; Relabel only the smaller chain, even for long reductions.
              (when (< (car a) (car b)) (rotatef a b))
              (dolist (f (rest b)) (setf (gethash f owner) a))
              (incf (car a) (car b))
              (setf (cdr a) (nconc (rest b) (rest a))))))))
    (values owner result-ties)))

(defun live-through-home-p (piece blocks)
  ;; A register lost to a fixed scratch may be carrying a value that
  ;; the preceding call already saved. Prefer its canonical slot for
  ;; the entire block, so edge resolution can reuse the earlier store.
  ;; Never share that slot with a different SSA definition in the block.
  (let* ((seg (fragment-segment piece))
         (block (aref blocks (bb-index (live-segment-block seg))))
         (name (fragment-name piece)))
    (and (= (fragment-start piece) (live-block-start block))
         (= (fragment-end piece) (1+ (live-block-exit block)))
         (loop for (other) in (live-block-segments block)
               always (or (eq other name)
                          (/= (ssa-name-variable other) (ssa-name-variable name)))))))

(defun color-spills (allocation blocks spills)
  ;; Process spills in start order. Only the latest end at each slot
  ;; can interfere. Prefer incoming slots before placing fresh spills
  ;; at the same position to avoid extra edge moves.
  (let ((ends (make-array 4 :adjustable t :fill-pointer 0)))
    (labels ((incoming-slot (piece)
               (let* ((b (live-segment-block (fragment-segment piece)))
                      (start (fragment-start piece))
                      (name (fragment-name piece)))
                 (when (= start (live-block-start (aref blocks (bb-index b))))
                   (loop for edge in (bb-incoming b)
                         for exit = (live-block-exit (aref blocks (bb-index (arc-from edge))))
                         when (and (< exit start) (member name (arc-arguments edge))) do
                           (let ((src (assigned-location allocation name exit)))
                             (when (and (eq :spill (first src)) (<= (aref ends (second src)) start))
                               (return (second src))))))))
             (previous-slot (piece)
               ;; The same name's preceding piece, when it ends here in a
               ;; spill slot that nothing else has claimed since.
               (let* ((start (fragment-start piece))
                      (before (find start (gethash (fragment-name piece)
                                                   (assignment-fragments allocation))
                                    :key #'fragment-end)))
                 (when before
                   (progn
                     (when (eq :spill (first (fragment-location before)))
                       (let ((i (second (fragment-location before))))
                         (when (<= (aref ends i) start) i)))))))
             (place (piece i)
               (setf (aref ends i) (fragment-end piece)
                     (fragment-location piece) (list :spill i))))
      (loop with pending = (stable-sort spills #'< :key #'fragment-start)
            while pending for start = (fragment-start (first pending))
            do (let (fresh)
                 (loop while (and pending (= start (fragment-start (first pending))))
                       for piece = (pop pending)
                       for slot = (or (previous-slot piece) (incoming-slot piece))
                       do (if slot (place piece slot) (push piece fresh)))
                 (dolist (piece (nreverse fresh))
                   (place piece (or (position-if (lambda (end) (<= end start)) ends)
                                    (vector-push-extend 0 ends)))))))
    (setf (assignment-spill-count allocation) (length ends))))

(defun result-registers (target)
  (ecase target
    (:x64 (list egcl.abi::+x64-results-0+ egcl.abi::+x64-results-1+ egcl.abi::+x64-results-2+))
    ((:arm64 :aarch64) (list egcl.abi::+arm64-results-0+ egcl.abi::+arm64-results-1+ egcl.abi::+arm64-results-2+))
    (:s390x (list egcl.abi::+s390x-results-0+ egcl.abi::+s390x-results-1+ egcl.abi::+s390x-results-2+))
    (:ppc64le (list egcl.abi::+ppc64le-results-0+ egcl.abi::+ppc64le-results-1+
                    egcl.abi::+ppc64le-results-2+))
    ;; Working locals outside the register bank.
    (:wasm64 (list 0 25 26))))

(defun higher-priority-p (a b)
  ;; Compare weight per live position without allocating ratios.
  (> (* (car a) (cdr b)) (* (car b) (cdr a))))

(defun valid-register-bank-p (machine bank)
  (let ((allowed (register-bank (machine-function-target machine))))
    (every (lambda (r) (member r allowed)) bank)))

(defun retain-edge-registers (candidates allocation blocks available place)
  ;; After coloring real uses, carry a register through a pass-through
  ;; block or a join only if every predecessor already supplies it.
  (dolist (b candidates)
    (let* ((edges (bb-incoming b))
           (start (live-block-start (aref blocks (bb-index b)))))
      (flet ((incoming (edge arg)
               (assigned-location allocation arg
                 (live-block-exit (aref blocks (bb-index (arc-from edge)))))))
        (when edges
          (loop for name in (bb-parameters b) for arg in (arc-arguments (first edges))
                for i from 0 when (eq :tagged (ssa-name-kind name)) do
            (let ((piece (fragment-at allocation name start)))
              (when (and (zerop (fragment-weight piece)) (null (fragment-location piece))
                         (= (fragment-end piece) (live-segment-end (fragment-segment piece))))
                (let ((loc (incoming (first edges) arg)))
                  (when (and (eq (first loc) :reg)
                             (every (lambda (e) (equal loc (incoming e (nth i (arc-arguments e)))))
                                    (rest edges))
                             (funcall available loc (list piece)))
                    (funcall place loc piece)))))))))))

(defun fragment-free-p (bits piece)
  (or (null bits)
      (not (position 1 #+egcl bits #-egcl (the simple-bit-vector bits)
                     :start (fragment-start piece) :end (fragment-end piece)))))

(defun partial-family-register (pieces registers occupied)
  ;; One conflict in a cold fragment need not split the hot path.
  ;; Favor the register covering the greatest total use weight,
  ;; retaining bank order for ties. All pieces are disjoint.
  (let ((best nil) (weight 0))
    (dolist (loc registers)
      (let* ((bits (aref occupied (second loc)))
             (score (loop for piece in pieces when (fragment-free-p bits piece)
                            sum (fragment-weight piece))))
        (when (> score weight)
          (setf best loc weight score))))
    best))

(defun assign-fragments (machine bank)
  ;; Prefer a single register across profitable pieces connected by
  ;; phis. Split at existing cuts when no one register covers them.
  (let* ((live (machine-function-liveness machine))
         (blocks (live-plan-blocks live))
         (width (1+ (live-block-exit (aref blocks (1- (length blocks))))))
         (occupied (make-array 32 :initial-element nil))
         (registers (loop for r in bank collect (list :reg r)))
         (incoming (when (and *prefer-ties* (eq (machine-function-target machine) :x64))
                     (argument-registers :x64)))
         (table (make-hash-table))
         (allocation (make-assignment :bank bank :fragments table
                                      :splits (make-hash-table) :edges (make-hash-table)))
         (results (result-registers (machine-function-target machine)))
         (retain (machine-function-reused-blocks machine))
         (limits (when incoming
                   (loop for region in (machine-function-regions machine)
                         for iv = (counted-induction region)
                         when iv collect (induction-bound iv))))
         (barriers (call-argument-barriers machine))
         (pins (call-home-pins machine))
         ;; A name passed as register argument I of a call, where it
         ;; dies, prefers argument register I: the prefix move vanishes.
         (hints (let ((table (make-hash-table))
                      (regs (argument-registers (machine-function-target machine))))
                  (maphash (lambda (barrier names)
                             (declare (ignore barrier))
                             (loop for name in names for r in regs
                                   do (setf (gethash name table) r)))
                           barriers)
                  table))
         groups spills returns forwarding)
    (assert (and (valid-register-bank-p machine bank)
                 (= (length bank) (length (remove-duplicates bank)))))
    ;; Priority order is unrelated to program order. Index each used
    ;; register by live position, including holes between family members.
    (labels ((available (location pieces)
               (let ((bits (aref occupied (second location))))
                 (or (null bits)
                     (loop for piece in pieces always (fragment-free-p bits piece)))))
             (place (location piece)
               (let* ((r (second location))
                      (bits (or (aref occupied r)
                                (setf (aref occupied r)
                                      (make-array width #-egcl :element-type #-egcl 'bit :initial-element 0)))))
                 ;; The bootstrap vector library has no packed bits yet.
                 #+egcl
                 (loop for i from (fragment-start piece) below (fragment-end piece)
                       do (setf (aref bits i) 1))
                 #-egcl
                 (fill (the simple-bit-vector bits) 1
                       :start (fragment-start piece) :end (fragment-end piece))
                 (setf (fragment-location piece) location)))
             (choose (pieces)
               ;; A register already holding an argument needs no entry
               ;; move. Demand and interference still take precedence.
               (or (and incoming
                        (loop for piece in pieces for name = (fragment-name piece)
                              when (eq :entry (ssa-name-origin name)) do
                                (let* ((r (nth (ssa-name-variable name) incoming))
                                       (loc (and r (find r registers :key #'second))))
                                  (when (and loc (available loc pieces)) (return loc)))))
                   (loop for piece in pieces
                         for r = (gethash (fragment-name piece) hints)
                         for loc = (and r (find r registers :key #'second))
                         when (and loc (available loc pieces)) return loc)
                   (find-if (lambda (loc) (available loc pieces)) registers)))
             (try-result (name &optional hint)
               ;; Restrict promotion to computed names whose entire
               ;; range is free of forced homes and ordinary demand.
               (let ((pieces (gethash name table)))
                 (when (and (instruction-p (ssa-name-origin name))
                            (loop for f in pieces always
                              (and (zerop (fragment-weight f)) (null (fragment-location f)))))
                   (let ((loc (if hint
                                  (let ((reg (find hint registers :key #'second)))
                                    (and reg (available reg pieces) reg))
                                  (choose pieces))))
                     (when loc (dolist (piece pieces) (place loc piece))))))))
      ;; A fixed scratch may be overwritten before the last input is
      ;; read. Reserve both input and execution positions. The output
      ;; can use that register as soon as the operation finishes.
      (dolist (reservation (live-plan-reservations live))
        (let* ((start (car reservation))
               (piece (make-fragment :start start :end (+ start 2))))
          (dolist (r (cdr reservation))
            (place (list :reg r) piece))))
      ;; Terminal returns can consume existing homes directly. Give
      ;; computed results spare registers only after ordinary uses have
      ;; been colored. Try secondary and tertiary ABI registers first,
      ;; including when one value also supplies the primary result.
      (loop for b in (cfg-blocks (machine-function-cfg machine))
            for block = (aref (machine-function-blocks machine) (bb-index b))
            for op = (car (last block))
            when (and op (eq :return (instruction-op (machine-op-source op)))
                      (null (machine-op-clobbers op)))
              do (push (machine-op-inputs op) returns)
            ;; Do not push a store through another fork. Both arms
            ;; could then need their own copy of the same root.
            when (and incoming
                      (every (lambda (x) (member (instruction-op (machine-op-source x))
                                                 '(:label :jump :return))) block))
              do (push b forwarding))
      (dolist (family (allocation-families machine))
        (let* ((parts (loop for range in family
                            for pieces = (split-interval range live barriers pins)
                            for literal = (recovery-literal machine range)
                            do (setf (gethash (live-interval-name range) table) pieces)
                               (index-fragments allocation (live-interval-name range) pieces)
                               (when literal
                                 (assert (null (rest pieces)))
                                 (setf (fragment-weight (first pieces)) 0
                                       (fragment-location (first pieces)) literal))
                            append pieces))
               (active (loop for part in (extend-register-demand parts live)
                             when (plusp (fragment-weight part)) collect part)))
          ;; A family shares a register only if all live pieces are disjoint.
          (when (rest family)
            (setf active (stable-sort active #'< :key #'fragment-start))
            (loop for (a b) on active while b do (assert (not (fragments-conflict-p a b)))))
          (when active
            (push (cons (cons (loop for f in active sum (fragment-weight f))
                           (loop for f in active sum (- (fragment-end f) (fragment-start f))))
                        active)
                  groups))))
      (multiple-value-bind (ties result-ties)
          (when *prefer-ties* (tie-preferences machine allocation groups))
        (loop for (priority . pieces) in (stable-sort (nreverse groups) #'higher-priority-p :key #'car)
              unless (fragment-location (first pieces)) do
                (let* ((chain (and ties (gethash (first pieces) ties)))
                       (try (and chain (> (car chain) (length pieces))))
                       (shared (and try (choose (rest chain))))
                       (common (or shared (choose pieces)))
                       (partial (and incoming (not common) (rest pieces)
                                     (partial-family-register pieces registers occupied))))
                  ;; Occupancy only grows. A failed chain cannot fit later.
                  (when try (setf (car chain) 0))
                  (dolist (piece (if shared (rest chain) pieces))
                    ;; A fragmented loop limit can stay in its root
                    ;; slot through the loop, even at the comparison.
                    (let ((loc (unless (and partial (member (fragment-name piece) limits)
                                            (live-through-home-p piece blocks))
                                 (or common
                                     (and partial (fragment-free-p (aref occupied (second partial)) piece)
                                          partial)
                                     (choose (list piece))))))
                      (cond (loc (place loc piece))
                            ((and incoming (live-through-home-p piece blocks))
                             (setf (fragment-location piece) (canonical-location (fragment-name piece))))
                            (t (push piece spills)))))))
        (dolist (args returns)
          (loop for name in (rest args) for r in (rest results) do (try-result name r)))
        (when result-ties
          (dolist (args returns)
            (dolist (name args)
              (let* ((input (gethash name result-ties)) (loc (and input (fragment-location input))))
                (when (eq (first loc) :reg) (try-result name (second loc)))))))
        (dolist (args returns) (mapc #'try-result args)))
      (when (or forwarding retain)
        (retain-edge-registers (nreconc forwarding retain)
                               allocation blocks #'available #'place))
      ;; Visit names in interval order, independent of host hash order,
      ;; so that spill slots are reproducible.
      ;; A name that crosses a call in a spill slot keeps its other
      ;; demand-free pieces there too, instead of moving through its home.
      (dolist (range (live-plan-intervals live))
        (let ((name (live-interval-name range)))
          (let* ((parts (gethash name table))
                 (entry (cfg-entry (machine-function-cfg machine)))
                        (first-entry
                          (lambda (part)
                            (and (eq (live-segment-block (fragment-segment part)) entry)
                                 (= (fragment-start part) (live-block-start (aref blocks 0))))))
                        (stack (find '(:stack) parts :key #'fragment-location :test #'equal)))
                   ;; A name that already uses its home somewhere, such as an
                   ;; argument the prologue stored or a template result, keeps
                   ;; it at every call. A spill slot would only add moves.
                   (when (and stack
                              (find :slot parts :key (lambda (part) (first (fragment-location part)))))
                     (dolist (part parts)
                       (when (equal (fragment-location part) '(:stack))
                         (setf (fragment-location part) (canonical-location name))))
                     (setf stack nil))
                   (dolist (part parts)
                     (cond ((equal (fragment-location part) '(:stack))
                            (setf (fragment-location part) nil)
                            (push part spills))
                           ((and (zerop (fragment-weight part)) (not (fragment-location part)))
                            ;; Entry arguments start in the homes the prologue writes.
                            (if (and stack (not (funcall first-entry part)))
                                (push part spills)
                                (setf (fragment-location part) (canonical-location name)))))))))
      ;; Color the spill pool independently of the canonical root slots.
      ;; Spill slots are traced in place across slow polls.
      (when spills
        (color-spills allocation blocks spills)))
    allocation))

(defun count-register (target)
  (ecase target (:x64 egcl.abi::+x64-count+) ((:arm64 :aarch64) egcl.abi::+arm64-count+)
    (:s390x egcl.abi::+s390x-count+)
    (:ppc64le egcl.abi::+ppc64le-count+)
    (:wasm64 27)))

(defstruct fixed-transfer prefix tail count-register count result)

(defun transfer-inputs (kind inputs)
  ;; INVOKE's first input is the callable, which stays in its home for
  ;; the template. Only the arguments take part in the register transfer.
  ;; A listed tail SAVE-INVOKE (CALL-KIND) has the same shape.
  (if (member kind '(:invoke :tail-invoke)) (rest inputs) inputs))

(defun fixed-prefix (target op)
  (case op
    ((:call :save-call :forward-call) (argument-registers target))
    ((:invoke :tail-invoke) (and (eq target :x64) (argument-registers target)))
    ((:return :save-values :inline-publish) (result-registers target))))

(defun assign-fixed-transfers (machine allocation)
  ;; Materialize the tail before loading the fixed prefix. Register
  ;; arguments may repeat a source. Only normal primary calls commit.
  (let ((target (machine-function-target machine))
        (positions (live-plan-positions (machine-function-liveness machine))))
    (loop for block across (machine-function-blocks machine) do
      (dolist (op block)
        (let* ((inst (machine-op-source op)) (kind (call-kind machine inst))
               (regs (fixed-prefix target kind)) (point (gethash op positions)))
          (when regs
            (let ((sources (loop for name in (transfer-inputs kind (machine-op-inputs op))
                                 collect (assigned-location allocation name point))))
              (setf (gethash (instruction-id inst) (assignment-fixed allocation))
                    (make-fixed-transfer
                     :prefix (parallel-moves
                              (loop for r in regs for src in sources collect (list (list :reg r) src)))
                     :tail (nthcdr (length regs) sources)
                     :count-register (count-register target) :count (length sources)
                     :result (when (member kind '(:call :invoke))
                               (list (assigned-location allocation (first (machine-op-outputs op))
                                                        (+ point 2))
                                     (list :reg (first (result-registers target)))))))))))))
  allocation)

(defun assign-recipes (machine allocation)
  ;; Sources are read into staging storage before writing any T1 slot.
  ;; Packet values remain on the execution's traced packet stack.
  (let ((positions (live-plan-positions (machine-function-liveness machine)))
        (recipes (assignment-recipes allocation)))
    (flet ((record-state (snapshot point &optional op)
             (when snapshot
               (let ((key (resume-state-key snapshot)) (names (recovery-names snapshot)))
                 (assert (not (gethash key recipes)))
                 (setf (gethash (copy-list key) recipes)
                       (make-frame-recipe
                        :point point :depth (resume-state-depth snapshot)
                        :sources (loop for name in names
                                       for input in (recovery-inputs names op)
                                       collect (list (ssa-name-variable name)
                                                     (copy-list (assigned-location allocation input point))))))))))
      (loop for block across (machine-function-blocks machine) do
        (loop for op in block for inst = (machine-op-source op)
              for at = (gethash op positions) do
                (record-state (instruction-before inst) at op)
                (record-state (instruction-after inst) (+ at 2))))))
  allocation)

(defun stage-tagged-frame (recipe physical)
  (loop for (home location) in (frame-recipe-sources recipe)
        collect (list home (or (gethash location physical)
                               (error "Missing recovery source ~S" location)))))

;;; Home facts map a location to the one SSA name whose value it holds.
;;; BLOCK-FACTS replays a block exactly as VERIFY-ASSIGNMENT does, minus
;;; its checks. Facts flow across edges by renaming each argument to its
;;; parameter, so a home written in one iteration still counts in the next.
(defvar *elide-held-moves* t)
(defvar *check-held-moves* nil)
(defvar *held-check-count* 0)
(defvar *print-held-checks* nil)

(defun replay-facts (state moves)
  ;; Like REPLAY-SHUFFLE, but an unknown source makes its destination unknown.
  (remhash '(:scratch) state)
  (loop for (dst src) in moves
        for name = (gethash src state)
        do (if name (setf (gethash dst state) name) (remhash dst state))))

(defun home-writing-leaf-p (op)
  ;; The loader requires a linked function-cell load to be followed by a
  ;; store of RAX to the result's home. That leaf writes the home as well
  ;; as the result's assigned location.
  (and (eq :leaf (machine-op-opcode op))
       (eq :function (instruction-op (machine-op-source op)))))

(defun slow-path-survivors (state allocation inst op at)
  ;; A cold poll or arithmetic stub stores each register-resident
  ;; recovery input to its home, calls a helper that can relocate
  ;; roots, and reloads. The fast path writes nothing. A location keeps
  ;; its fact only if it holds the same value on both paths and the
  ;; recipe makes it a root: the input's home when saved from a
  ;; register, or its own slot otherwise.
  (let* ((names (recovery-names (instruction-before inst)))
         (kept (make-hash-table :test #'equal)))
    (loop for name in names
          for input in (recovery-inputs names op)
          for src = (assigned-location allocation input at)
          for root = (if (eq :reg (first src)) (list :slot (ssa-name-variable name)) src)
          when (and (member (first root) '(:slot :spill)) (eq input (gethash root state)))
            do (setf (gethash root kept) input))
    kept))

(defun block-facts (machine allocation b state &optional before-splits)
  ;; BEFORE-SPLITS sees the facts just before the split moves at each
  ;; operation and may rewrite those moves.
  (let* ((live (machine-function-liveness machine))
         (block (aref (live-plan-blocks live) (bb-index b)))
         (splits (assignment-splits allocation)))
    (let ((previous nil))
    (flet ((put (name point)
             (setf (gethash (assigned-location allocation name point) state) name)))
      (dolist (op (aref (machine-function-blocks machine) (bb-index b)))
        (let ((at (gethash op (live-plan-positions live)))
              (prior previous))
          (setf previous op)
          (when before-splits (funcall before-splits at state))
          (replay-facts state (gethash at splits))
          (dolist (r (cdr (member :fixed (machine-op-clobbers op))))
            (remhash (list :reg r) state))
          (when (or (member :slow-poll (machine-op-clobbers op))
                    (member :slow-arithmetic (machine-op-clobbers op)))
            (let ((kept (slow-path-survivors state allocation (machine-op-source op) op at)))
              (clrhash state)
              (maphash (lambda (k v) (setf (gethash k state) v)) kept))
            (loop for (name . seg) in (live-block-segments block)
                  when (<= (live-segment-start seg) at (1- (live-segment-end seg)))
                    do (put name at)))
          (when (member :all (machine-op-clobbers op))
            ;; A moving collection leaves only current roots in their homes.
            ;; X64-READER-TRANSFERS can skip the home store of a copy made
            ;; just before a call when a guarded reader hits, so that copy
            ;; is not a fact.
            (clrhash state)
            (let ((copied (and prior (eq :copy (instruction-op (machine-op-source prior)))
                               (machine-op-outputs prior))))
              (loop for (name . seg) in (live-block-segments block)
                    when (and (< (live-segment-start seg) (1+ at) (live-segment-end seg))
                              (not (member name copied)))
                      do (setf (gethash (assigned-location allocation name (1+ at)) state)
                               name))))
          ;; Emitter shortcuts can skip the home write VERIFY-ASSIGNMENT
          ;; assumes for an output: a call result handed straight to its
          ;; register (X64-RESULT-REGISTERS), a copy forwarded past a reader
          ;; (X64-READER-TRANSFERS) or folded into a call prefix. Only a
          ;; register result is certain.
          (dolist (name (machine-op-outputs op))
            (let ((loc (assigned-location allocation name (+ at 2))))
              (when (home-writing-leaf-p op)
                (setf (gethash (canonical-location name) state) name))
              (if (and (eq :reg (first loc)) (not (member :all (machine-op-clobbers op))))
                  (setf (gethash loc state) name)
                  (unless (and (home-writing-leaf-p op) (equal loc (canonical-location name)))
                    (remhash loc state)))))))
      (replay-facts state (gethash (live-block-exit block) splits))
      state))))

(defun rename-facts (state edge)
  ;; Keep a location only when its name is the argument of exactly one
  ;; tagged parameter. Every other name is dead in the successor.
  (let ((next (make-hash-table :test #'equal))
        (pairs (loop for arg in (arc-arguments edge)
                     for param in (bb-parameters (arc-to edge))
                     when (eq :tagged (ssa-name-kind param)) collect (cons arg param))))
    (maphash (lambda (loc name)
               (let ((params (loop for (arg . param) in pairs when (eq arg name) collect param)))
                 (when (and params (null (rest params)))
                   (setf (gethash loc next) (first params)))))
             state)
    next))

(defun meet-facts (a b)
  (let ((out (make-hash-table :test #'equal)))
    (maphash (lambda (loc name) (when (eq name (gethash loc b)) (setf (gethash loc out) name))) a)
    out))

(defun facts-equal-p (a b)
  (and (= (hash-table-count a) (hash-table-count b))
       (loop for loc being the hash-keys of a using (hash-value name)
             always (eq name (gethash loc b)))))

(defun home-fact-entries (machine allocation)
  ;; Forward must-analysis of the frame and register locations that
  ;; hold each tagged name. T1 can enter an OSR header and non-local
  ;; transfers bypass edges, so those blocks start with their
  ;; parameters alone. The entry starts with nothing: its argument
  ;; homes may not be written yet. Moves, renames, the meet and
  ;; BLOCK-FACTS are monotone over finitely many location facts, so the
  ;; solution needs no pass bound.
  (let* ((cfg (machine-function-cfg machine))
         (blocks (live-plan-blocks (machine-function-liveness machine)))
         (edges (assignment-edges allocation))
         (bases (make-hash-table))
         (entries (make-hash-table)) (exits (make-hash-table)))
    (flet ((base (b)
             (or (gethash b bases)
                 (setf (gethash b bases)
                       (let ((state (make-hash-table :test #'equal))
                             (start (live-block-start (aref blocks (bb-index b)))))
                         (dolist (name (tagged-operands (bb-parameters b)) state)
                           (setf (gethash (assigned-location allocation name start) state) name)))))))
      (multiple-value-bind (ins outs)
          (solve-dataflow
           cfg
           (lambda (b in)
             (let ((copy (make-hash-table :test #'equal)))
               (maphash (lambda (k v) (setf (gethash k copy) v)) in)
               (block-facts machine allocation b copy)))
           #'meet-facts
           :test #'facts-equal-p
           :boundary (lambda (b)
                       (cond
                         ;; A fused register entry moves arguments straight to
                         ;; their registers and delays the argument homes.
                         ((eq b (cfg-entry cfg)) (values (make-hash-table :test #'equal) t))
                         ((or (member b (machine-function-osr-headers machine))
                              (null (bb-incoming b))
                              (loop for e in (bb-incoming b)
                                    thereis (member (arc-kind e) '(:entry :transfer :attempt :unwind :landing))))
                          (values (base b) t))))
           :edge (lambda (e exit)
                   (let ((facts (rename-facts exit e)))
                     (replay-facts facts (gethash e edges))
                     ;; Every edge contract places the parameters.
                     (maphash (lambda (loc name) (setf (gethash loc facts) name)) (base (arc-to e)))
                     facts)))
        (dolist (b (cfg-blocks cfg) (values entries exits))
          (let ((in (aref ins (bb-index b))) (out (aref outs (bb-index b))))
            (setf (gethash b entries) (if (eq in :unseen) (base b) in))
            (unless (eq out :unseen) (setf (gethash b exits) out))))))))

(defun elide-held-edge-moves (machine allocation raw)
  ;; Drop an edge move into a frame slot that already holds the value
  ;; of its parameter. The slot's content is unchanged, so the facts
  ;; derived from the full moves remain valid without it.
  (multiple-value-bind (entries exits) (home-fact-entries machine allocation)
    (declare (ignore entries))
    (maphash (lambda (edge pairs)
               (let* ((exit (gethash (arc-from edge) exits))
                      (held (and exit (rename-facts exit edge)))
                      (kept (loop for (dst src param) in pairs
                                  unless (and held (member (first dst) '(:slot :spill))
                                              (eq param (gethash dst held)))
                                    collect (list dst src))))
                 (when (< (length kept) (length pairs))
                   (setf (gethash edge (assignment-edges allocation))
                         (append (when *check-held-moves*
                                   (loop for (dst src) in pairs
                                         unless (or (equal dst src)
                                                    (find dst kept :key #'first :test #'equal))
                                           collect (let ((id (incf *held-check-count*)))
                                                     (when *print-held-checks* (format *error-output* "~&HELDCHECK ~D ~S edge ~D->~D ~S dst ~S src ~S~%"
                                                             id (core-function-name (cfg-core (machine-function-cfg machine)))
                                                             (bb-index (arc-from edge)) (bb-index (arc-to edge)) (arc-kind edge) dst src))
                                                     (list (list :check dst id) src))))
                                 (parallel-moves kept))))))
             raw)))

(defun elide-held-split-moves (machine allocation raw)
  ;; The in-block twin of ELIDE-HELD-EDGE-MOVES. A value stored back to
  ;; its home before a barrier is dropped when the home still holds it,
  ;; such as a loop invariant saved before every call in the body.
  (let ((entries (home-fact-entries machine allocation))
        (splits (assignment-splits allocation)))
    (dolist (b (cfg-blocks (machine-function-cfg machine)))
      (let ((state (make-hash-table :test #'equal)))
        (maphash (lambda (k v) (setf (gethash k state) v)) (gethash b entries))
        (block-facts machine allocation b state
                     (lambda (at facts)
                       (let* ((pairs (gethash at raw))
                              (kept (loop for (dst src name) in pairs
                                          unless (and (member (first dst) '(:slot :spill))
                                                      (eq name (gethash dst facts)))
                                            collect (list dst src))))
                         (when (< (length kept) (length pairs))
                           (setf (gethash at splits) (parallel-moves (reverse kept)))))))))))

(defun spill-slot-free-p (allocation slot name from to)
  ;; Colored spill slots are shared. No other name may occupy SLOT
  ;; anywhere between FROM and TO.
  (loop for other being the hash-keys of (assignment-fragments allocation)
          using (hash-value parts)
        never (and (not (eq other name))
                   (some (lambda (part)
                           (and (equal slot (fragment-location part))
                                (<= (fragment-start part) to)
                                (>= (fragment-end part) from)))
                         parts))))

(defun spill-shared-homes (machine allocation)
  ;; Save a newly computed register once if every successor needs it in
  ;; the same memory slot: its home, or a spill slot no other name holds
  ;; until the fork. The same fragment must reach the fork without a
  ;; barrier. Let the ordinary home facts prove each redundant edge store.
  (let* ((live (machine-function-liveness machine))
         (edges (assignment-edges allocation))
         (splits (assignment-splits allocation)))
    (dolist (b (cfg-blocks (machine-function-cfg machine)))
      (let ((out (bb-outgoing b)))
        (when (and (rest out) (every (lambda (e) (gethash e edges)) out))
          (let* ((index (bb-index b))
                 (exit (live-block-exit (aref (live-plan-blocks live) index))))
            (loop for (op next) on (aref (machine-function-blocks machine) index)
                  for name = (first (machine-op-outputs op))
                  when (and next name (not (member (instruction-op (machine-op-source next))
                                                   '(:label :commit)))) do
              (let* ((at (gethash next (live-plan-positions live)))
                     (part (fragment-at allocation name (1- at)))
                     (loc (fragment-location part)))
                (when (and (eq :reg (first loc)) (> (fragment-end part) exit)
                           (not (gethash at splits)))
                  (let* ((spill (find-if (lambda (pair)
                                           (and (equal loc (second pair))
                                                (eq :spill (first (first pair)))))
                                         (gethash (first out) edges)))
                         (move (if (and spill (spill-slot-free-p allocation (first spill)
                                                                 name at exit))
                                   spill
                                   (list (canonical-location name) loc))))
                    (when (every (lambda (e) (member move (gethash e edges) :test #'equal)) out)
                      (setf (gethash at splits) (list move)))))))))))))

(defun assign-moves (machine allocation)
  (let* ((live (machine-function-liveness machine))
         (blocks (live-plan-blocks live))
         (splits (assignment-splits allocation))
         (raw (make-hash-table)) (raw-splits (make-hash-table)))
    (dolist (range (live-plan-intervals live))
      (loop for (a b) on (gethash (live-interval-name range) (assignment-fragments allocation))
            when (and b (eq (fragment-segment a) (fragment-segment b))
                      (not (equal (fragment-location a) (fragment-location b)))) do
              (push (list (fragment-location b) (fragment-location a))
                    (gethash (fragment-start b) splits))
              (push (list (fragment-location b) (fragment-location a) (live-interval-name range))
                    (gethash (fragment-start b) raw-splits))))
    (maphash (lambda (point pairs)
               (setf (gethash point splits) (parallel-moves (reverse pairs)))) splits)
    (dolist (b (cfg-blocks (machine-function-cfg machine)))
      (let ((exit (live-block-exit (aref blocks (bb-index b)))))
        (dolist (edge (bb-outgoing b))
          (let* ((target (arc-to edge))
                 (start (live-block-start (aref blocks (bb-index target))))
                 (pairs (loop for arg in (arc-arguments edge) for param in (bb-parameters target)
                              when (eq :tagged (ssa-name-kind arg))
                                collect (list (assigned-location allocation param start)
                                              (assigned-location allocation arg exit)
                                              param))))
            (setf (gethash edge raw) pairs)
            (setf (gethash edge (assignment-edges allocation))
                  (parallel-moves (mapcar #'butlast pairs)))))))
    ;; Guided and inlined bodies have entry checks, OSR entries and
    ;; recovery paths whose home writes the facts do not model.
    (when (and *elide-held-moves*
               (null (machine-function-entry-checks machine))
               (null (machine-function-osr-headers machine))
               (null (cfg-origins (machine-function-cfg machine))))
      (when (and *prefer-ties* (eq :x64 (machine-function-target machine)))
        (spill-shared-homes machine allocation))
      (elide-held-edge-moves machine allocation raw)
      (elide-held-split-moves machine allocation raw-splits))
    (assign-fixed-transfers machine allocation)
    (assign-recipes machine allocation)))

(defun check-physical-ranges (machine allocation)
  ;; Require a complete, non-overlapping partition of each live segment.
  ;; Scan per physical location as an independent interference check.
  (let* ((live (machine-function-liveness machine))
         (occupied (make-hash-table :test #'equal))
         (barriers (call-argument-barriers machine))
         (pins (call-home-pins machine))
         (bank (assignment-bank allocation)))
    (assert (valid-register-bank-p machine bank))
    (dolist (range (live-plan-intervals live))
      (let* ((name (live-interval-name range))
             (parts (gethash name (assignment-fragments allocation))))
        (dolist (segment (live-interval-segments range))
          (let* ((cursor (live-segment-start segment))
                 (block (aref (live-plan-blocks live) (bb-index (live-segment-block segment)))))
            (loop while (< cursor (live-segment-end segment))
                  for part = (pop parts) for location = (fragment-location part) do
              (assert (and (eq name (fragment-name part)) (eq segment (fragment-segment part))
                           (= cursor (fragment-start part))
                           (< cursor (fragment-end part))))
              (destructuring-bind (kind index &optional site) location
                (assert (or (eq kind :immediate) (null site)))
                (ecase kind
                  (:immediate (assert (equal location (recovery-literal machine range))))
                  (:reg (assert (member index bank)))
                  (:slot (assert (= index (ssa-name-variable name))))
                  (:spill (assert (and (typep index '(integer 0 *))
                                       (< index (assignment-spill-count allocation)))))))
              (when (or (live-segment-stay-home segment)
                        (loop for p in (live-block-barriers block)
                              thereis (and (< cursor (+ p 2)) (< (1- p) (fragment-end part))
                                           (not (free-call-result-p pins name p))
                                           (not (register-argument-p barriers name p
                                                                     (live-segment-end segment)))
                                           (home-window-p pins name p
                                                          (live-segment-end segment)))))
                (assert (equal location (canonical-location name))))
              ;; Any other window across a call needs a traced stack slot.
              (when (loop for p in (live-block-barriers block)
                          thereis (and (< cursor (+ p 2)) (< (1- p) (fragment-end part))
                                       (not (free-call-result-p pins name p))
                                       (not (register-argument-p barriers name p
                                                                 (live-segment-end segment)))))
                (assert (member (first location) '(:slot :spill))))
              (push part (gethash location occupied))
              (setf cursor (fragment-end part)))
            (assert (= cursor (live-segment-end segment)))))
        (assert (null parts))))
    (maphash (lambda (loc parts)
               (declare (ignore loc))
               (loop for (a b) on (sort parts #'< :key #'fragment-start)
                     when b do (assert (<= (fragment-end a) (fragment-start b)))))
             occupied)))

(defun replay-shuffle (state moves)
  (remhash '(:scratch) state)
  (loop for (dst src) in moves do
    (setf (gethash dst state) (or (gethash src state) (error "Uninitialized move source ~S" src)))))

(defun verify-fixed-transfer (target inst state allocation point
                              &optional (kind (instruction-op inst)))
  (let* (
         (regs (fixed-prefix target kind))
         (plan (gethash (instruction-id inst) (assignment-fixed allocation))))
    (when regs
      (let* ((inputs (tagged-operands (instruction-inputs inst)))
             (args (transfer-inputs kind inputs))
             (prefix (make-hash-table :test #'equal)))
        ;; The INVOKE template loads its callable from the canonical home.
        (when (member kind '(:invoke :tail-invoke))
          (assert (eq (first inputs) (gethash (canonical-location (first inputs)) state))))
        (assert (= (length args) (fixed-transfer-count plan)))
        (assert (= (count-register target) (fixed-transfer-count-register plan)))
        (assert (equal (fixed-transfer-tail plan)
                       (mapcar #'canonical-location (nthcdr (length regs) args))))
        (loop for name in args for i from 0 do
          (let ((src (if (or (and (eq kind :return) (<= (length args) (length regs)))
                             ;; x64 register arguments may stay in registers.
                             (and (member kind '(:call :invoke :tail-invoke)) (eq target :x64)
                                  (< i (length regs))))
                         (assigned-location allocation name point)
                         (canonical-location name))))
            (setf (gethash src prefix) (gethash src state))))
        (replay-shuffle prefix (fixed-transfer-prefix plan))
        (loop for r in regs for name in args do
          (assert (eq (gethash (list :reg r) prefix) name)))
        ;; The result goes from the primary register to its location after
        ;; the call: its home, or wherever a free result was assigned.
        (assert (equal (fixed-transfer-result plan)
                       (when (member kind '(:call :invoke))
                         (let ((name (first (tagged-operands (instruction-results inst)))))
                           (list (if (eq :slot (first (first (fixed-transfer-result plan))))
                                     (canonical-location name)
                                     (assigned-location allocation name (+ point 2)))
                                 (list :reg (first (result-registers target))))))))))))

(defun verify-fixnum-guards (machine)
  ;; Check an inductive invariant instead of trusting the optimizer's
  ;; fixed point. Every claimed block input needs a witness on EVERY
  ;; edge. A skipped check can never serve as its own witness.
  (let* ((cfg (machine-function-cfg machine))
         (entries (machine-function-fixnum-entries machine))
         (inductions (vector-induction-proofs machine))
         (checks (machine-function-entry-checks machine)))
    (dolist (block (cfg-blocks cfg))
      (let* ((i (bb-index block)) (known (and entries (aref entries i))))
        (dolist (name known)
          (assert (and (member name (bb-parameters block)) (eq :tagged (ssa-name-kind name))))
          (assert (not (member block (machine-function-osr-headers machine))))
          (when (eq block (cfg-entry cfg))
            (assert (and (eq :entry (ssa-name-origin name))
                         (or (member (list (ssa-name-variable name)) checks :test #'equal)
                             (and (eq (machine-function-target machine) :x64)
                                  (core-function-minimum (cfg-core cfg))
                                  (= (ssa-name-variable name)
                                     (1- (core-function-arity (cfg-core cfg))))))))))
        (dolist (op (aref (machine-function-blocks machine) i))
          (let* ((code (machine-op-opcode op)) (args (machine-op-inputs op))
                 (mask (machine-op-fixnum-mask op)) (dst (first (machine-op-outputs op)))
                 (proof (and inductions (gethash (machine-op-source op) inductions))))
            (when (or (eq proof :compare)
                      (and (eq :branch-real-ge (instruction-op (machine-op-source op)))
                           (equal '(:flags) (machine-op-clobbers op))))
              (let ((original (tagged-operands (instruction-inputs (machine-op-source op)))))
                (assert (and (eq code :template) (= mask 3)
                             (if (eq proof :compare)
                                 (equal args (list (copy-source (first original) block)
                                                   (second original)))
                                 (and (target-capable-p (machine-function-target machine) :real-compare)
                                      (or (equal args original)
                                          (equal args (list (copy-source (first original) block)
                                                            (second original))))
                                      (every (lambda (arg) (member arg known)) args)))))))
            (case (machine-op-no-overflow op)
              (:induction
               (assert (and (consp proof) (eq code :add)
                            (equal args (list (car proof)))
                            (eql (machine-op-immediate op) (cdr proof)))))
              ((nil))
              (otherwise
               (assert (and (member code '(:guard-add :guard-sub))
                            (not (cfg-origins cfg))
                            (guarded-range-safe-p machine op block)))))
            (when (or (member code '(:octet-read :vector-write :u16-read :u16-write))
                      (and (eq code :vector-read) (or (null checks) (consp (cdar checks)))
                           (eq (instruction-op (machine-op-source op)) :aref)))
              (let* ((owner (copy-source (first args)))
                     (home (ssa-name-variable owner))
                     (size (sampled-index-minimum machine block op))
                     (check (assoc home checks)))
                (assert (and (eq (instruction-op (machine-op-source op))
                                 (if (member code '(:vector-write :u16-write)) :store :aref))
                             (eql (machine-op-immediate op)
                                  (case code
                                    (:octet-read egcl.abi::+octet-vector-layout+)
                                    ((:u16-read :u16-write) egcl.abi::+u16-vector-layout+)
                                    (otherwise egcl.abi::+simple-vector-layout+)))
                             (or (not (eq code :u16-write))
                                 (let ((value (third (gethash (machine-op-source op)
                                                             (machine-function-index-ranges machine)))))
                                   (and (eq :range (machine-op-interval-proof op))
                                        (integer-fact-p value) (<= 0 (car value) (cdr value) 65535))))
                             ;; Recompute the minimum from the mask,
                             ;; interval or induction, independently of the
                             ;; subscript tag facts used by selection.
                             (member mask '(0 2)) size
                             (not (or (core-function-minimum (cfg-core cfg))
                                      (core-function-rest-p (cfg-core cfg))))
                             (< home (core-function-arity (cfg-core cfg)))
                             check (= home (first check))
                             (let* ((site (gethash (fourth check) (machine-function-sites machine)))
                                    (codes (ecase (second check)
                                             (:octets '(:octet-read))
                                             (:u16s '(:u16-read :u16-write))
                                             (:vector '(:vector-read :vector-write)))))
                               (and site (member code codes) (member (machine-op-opcode site) codes)
                                    (eq owner (copy-source (first (machine-op-inputs site))))))
                             (<= size (third check) #x3fffffff)))))
            (when (and (eq code :vector-read) (eq (instruction-op (machine-op-source op)) :svref))
              (let* ((owner (copy-source (first args)))
                     (home (ssa-name-variable owner)))
                (assert (and (machine-op-in-bounds op)
                             (eq (ssa-name-origin owner) :entry)
                             (< home (core-function-arity (cfg-core cfg)))
                             (eql 0 (cdr (assoc home checks)))))))
            (when (machine-op-in-bounds op)
              (assert (and (= mask 2) (member code '(:leaf :vector-read))
                           (eq (instruction-op (machine-op-source op)) :svref)
                           (svref-bounds-proved-p machine block op))))
            (when (eq code :guard-product)
              (let* ((inst (machine-op-source op))
                     (original (tagged-operands (instruction-inputs inst))))
                (assert (and (member (instruction-op inst) '(:rational-product :integer-product))
                             (= 2 (length original)) (equal args (list (first original)))
                             (typep (machine-op-immediate op) '(signed-byte 32))
                             (eql (machine-op-immediate op) (literal-step (second original)))))))
            (unless (zerop mask)
              (assert (and (<= 1 mask 3)
                           (or (= 2 (length args))
                               (and (= 2 mask) (= 3 (length args))
                                    (member code '(:guard-octet-store :guard-u16-store :guard-vector-store)))
                               ;; A guard with a literal right operand (an immediate).
                               (and (= 1 mask) (= 1 (length args))
                                    (member code '(:guard-add :guard-sub :guard-product))
                                    (integerp (machine-op-immediate op)))
                               (and (= 1 mask) (= 1 (length args))
                                    (eq code :generic-arithmetic)
                                    (case (instruction-op (machine-op-source op))
                                      (:ash-right (typep (machine-op-immediate op) '(integer 0 62)))
                                      ((:logand :logior :logxor) (typep (machine-op-immediate op) '(signed-byte 31))))))
                           (or (member code '(:guard-add :guard-sub :guard-product :generic-arithmetic))
                               (and (eq code :leaf)
                                    (eq (instruction-op (machine-op-source op)) :try-ash))
                               (and (= mask 1) (eq code :leaf)
                                    (eq (instruction-op (machine-op-source op)) :fixnum-test))
                               (and (= mask 1) (eq code :guard-field)
                                    (field-write-bounds (machine-op-immediate op)))
                               (and (= mask 2) (or (checked-index-p op)
                                                   (member code '(:vector-read :octet-read :u16-read))))
                               (and (eq code :template)
                                    (member (instruction-op (machine-op-source op))
                                            '(:exit-lt :exit-ge :branch-real-ge))))))
              ;; The independently rechecked vector proof above covers
              ;; the subscript tag only under the retained layout guard.
              (loop for arg in args for bit from 0
                    when (logbitp bit mask) do
                      (assert (or (member arg known) (eq proof :compare)
                                  (and (= bit 1) (machine-op-in-bounds op))))))
            (case code
              ((:guard-add :guard-sub :guard-product)
               (dolist (arg args)
                 (pushnew arg known)
                 (pushnew (copy-source arg block) known))
               (pushnew dst known))
              ((:guard-aref :guard-vector-store :guard-octet-store :guard-u16-store :octet-read :u16-read)
               (unless (member code '(:octet-read :u16-read))
                 (pushnew (second args) known)
                 (pushnew (copy-source (second args) block) known))
               (cond ((member code '(:guard-octet-store :guard-u16-store))
                      (pushnew (third args) known)
                      (pushnew (copy-source (third args) block) known)
                      (when dst (pushnew dst known)))
                     ((and (member code '(:guard-aref :octet-read :u16-read))
                           (or (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+)
                               (eql (machine-op-immediate op) egcl.abi::+u16-vector-layout+)
                               (eql (machine-op-immediate op) egcl.abi::+bit-vector-layout+)))
                      (pushnew dst known))))
              ((:literal :add :sub :logand :logior :logxor :guard-word) (pushnew dst known))
              (:guard-field
               (when (and dst (checked-field-bounds (machine-op-immediate op))) (pushnew dst known)))
              (:generic-arithmetic (when (bounded-integer-result-p op known) (pushnew dst known)))
              ((:leaf :template) (when (and dst (fixnum-primitive-p op)) (pushnew dst known)))
              (:copy (when (member (first args) known) (pushnew dst known))))))
        (when entries
          (dolist (edge (bb-outgoing block))
            (let* ((to (arc-to edge)) (required (aref entries (bb-index to))))
              (when required
                (assert (not (member (arc-kind edge) '(:attempt :transfer :unwind :landing))))
                (loop with tested = (edge-tested-fixnums edge)
                      for param in (bb-parameters to) for arg in (arc-arguments edge)
                      when (member param required) do
                        (assert (or (member arg known)
                                    (member (copy-source arg block) known)
                                    (member (copy-source arg block) tested))))))))))))

(defun verify-assignment (machine allocation)
  ;; Symbolically execute moves and definition writes. Establish each
  ;; block's entry independently and prove each successor's contract
  ;; with the predecessor's actual arguments, including critical edges.
  (check-physical-ranges machine allocation)
  (verify-fixnum-guards machine)
  (if (machine-function-single-runs machine)
      (verify-single-registers machine allocation)
      (assert (null (assignment-singles allocation))))
  (let* ((cfg (machine-function-cfg machine))
         (live (machine-function-liveness machine))
         (blocks (live-plan-blocks live))
         (recipes (assignment-recipes allocation)) (checked 0)
         ;; Each block starts from the facts its replayed predecessors
         ;; agree on. Edge moves into slots that already hold a
         ;; parameter's value may be absent.
         (entries (home-fact-entries machine allocation)))
    (dolist (b (cfg-blocks cfg))
      (let* ((index (bb-index b)) (block (aref blocks index))
             (state (let ((copy (make-hash-table :test #'equal)))
                      (maphash (lambda (k v) (setf (gethash k copy) v)) (gethash b entries))
                      copy)))
        (labels ((location (name point) (assigned-location allocation name point))
                 (put (name point) (setf (gethash (location name point) state) name))
                 (require-names (names point)
                   (dolist (name names)
                     (unless (eq name (gethash (location name point) state))
                       (error "Lost home ~D at ~D" (ssa-name-variable name) point))))
                 (check-frame (snapshot point &optional op)
                   (when snapshot
                     (let* ((recipe (gethash (resume-state-key snapshot) recipes))
                            (names (recovery-names snapshot))
                            (inputs (recovery-inputs names op)))
                       (incf checked)
                       (assert (= point (frame-recipe-point recipe)))
                       (assert (= (resume-state-depth snapshot) (frame-recipe-depth recipe)))
                       (assert (equal (loop for name in names for input in inputs
                                            collect (list (ssa-name-variable name) input))
                                      (stage-tagged-frame recipe state)))
                       ;; Even a stale copy of the right name can be invalid
                       ;; after relocation. Only read its live location.
                       (loop for name in inputs for (home src) in (frame-recipe-sources recipe)
                             do (assert (equal src (location name point)))))))
                 (shuffle (point)
                   (replay-shuffle state (gethash point (assignment-splits allocation)))))
          (dolist (name (tagged-operands (bb-parameters b)))
            (let ((start (live-block-start block)))
              (when (eq b (cfg-entry cfg))
                (assert (equal (canonical-location name) (location name start))))
              (put name start)))
          (dolist (op (aref (machine-function-blocks machine) index))
            (let* ((inst (machine-op-source op))
                   (at (gethash op (live-plan-positions live)))
                   (out (+ at 2)))
              (shuffle at)
              ;; Invalidate early clobbers before verifying inputs. This
              ;; also catches an unrelated live value left in a scratch.
              (dolist (r (cdr (member :fixed (machine-op-clobbers op))))
                (remhash (list :reg r) state))
              (require-names (machine-op-inputs op) at)
              (check-frame (instruction-before inst) at op)
              (verify-fixed-transfer (machine-function-target machine) inst state allocation at
                                     (call-kind machine inst))
              (when (or (member :slow-poll (machine-op-clobbers op))
                        (member :slow-arithmetic (machine-op-clobbers op)))
                ;; Cold calls preserve every register in the input snapshot.
                ;; A poll can relocate the saved values.
                (assert (if (member :slow-poll (machine-op-clobbers op))
                            (member (instruction-op inst) '(:poll :cons))
                            (or (member (instruction-op inst) '(:add :sub :logand :logior :logxor))
                                (and (member (instruction-op inst)
                                             '(:rational-product :integer-product :branch-real-ge :read-special :aref))
                                     (eq (machine-function-target machine) :x64))
                                ;; The s390x numeric stub reloads its saves.
                                (and (member (instruction-op inst) '(:rational-product :ash-right :branch-real-ge))
                                     (eq (machine-function-target machine) :s390x))
                                ;; Helpers leave WebAssembly locals alone.
                                (and (eq (instruction-op inst) :rational-product)
                                     (eq (machine-function-target machine) :wasm64))
                                (and (eq (instruction-op inst) :ash-right)
                                     (eq (machine-function-target machine) :x64)
                                     (= (length (machine-op-inputs op)) 1)
                                     (typep (machine-op-immediate op) '(integer 0 62))))))
                (let ((names (recovery-names (instruction-before inst)))
                      (kept (slow-path-survivors state allocation inst op at)))
                  (assert (= (length names)
                             (length (remove-duplicates names :key #'ssa-name-variable))))
                  (clrhash state)
                  (maphash (lambda (k v) (setf (gethash k state) v)) kept)
                  (loop for (name . seg) in (live-block-segments block)
                        when (<= (live-segment-start seg) at (1- (live-segment-end seg)))
                          do (assert (member name names))
                             (put name at))))
              (when (member :all (machine-op-clobbers op))
                ;; Keep only current roots. Neither stale stack copies nor
                ;; register copies can be used after a moving collection.
                (loop for (name . seg) in (live-block-segments block)
                      when (and (<= (live-segment-start seg) at)
                                (< at (live-segment-end seg)))
                        do (require-names (list name) at))
                (let ((roots (make-hash-table :test #'equal)))
                  (loop for (name . seg) in (live-block-segments block)
                        when (< (live-segment-start seg) (1+ at) (live-segment-end seg))
                          do (let ((root (location name (1+ at))))
                               (assert (member (first root) '(:slot :spill)))
                               (setf (gethash root roots) name)))
                  (setf state roots)))
              (dolist (name (machine-op-outputs op))
                (when (home-writing-leaf-p op)
                  (setf (gethash (canonical-location name) state) name))
                (put name out))
              (check-frame (instruction-after inst) out)))
          (let ((exit (live-block-exit block)))
            (shuffle exit)
            (dolist (edge (bb-outgoing b))
              (let* ((to (arc-to edge))
                     (start (live-block-start (aref blocks (bb-index to))))
                     (next (rename-facts state edge)))
                (dolist (name (tagged-operands (arc-arguments edge)))
                  (require-names (list name) exit))
                ;; An argument shared by several parameters is absent from
                ;; the renamed facts. Its own name stands for each of them
                ;; on this edge.
                (loop for name in (tagged-operands (arc-arguments edge))
                      unless (gethash (location name exit) next)
                        do (setf (gethash (location name exit) next) name))
                (replay-shuffle next (gethash edge (assignment-edges allocation)))
                (loop for name in (arc-arguments edge) for dst in (bb-parameters to)
                      when (eq :tagged (ssa-name-kind dst))
                        do (assert (member (gethash (location dst start) next) (list dst name))))))))))
    (assert (= checked (hash-table-count recipes))))
  allocation)

(defun assign-machine (machine &key (bank (register-bank (machine-function-target machine)))
                                   (single-bank (and (machine-function-single-runs machine)
                                                     (single-register-bank (machine-function-target machine)))))
  (let ((plan (assign-moves machine (assign-fragments machine bank))))
    (when (machine-function-single-runs machine)
      (setf (assignment-single-bank plan) single-bank
            (assignment-singles plan) (make-hash-table)))
    (dolist (run (machine-function-single-runs machine))
      (allocate-single-run run single-bank (assignment-singles plan)))
    (verify-assignment machine plan)))

(defun attach-assignment (machine bank)
  (setf (machine-function-assignment machine) (assign-machine machine :bank bank))
  machine)

(defun build-assigned-machine (core definition revision &key (target egcl.abi::*machine-target*) (optimize t) guard-fixnums rotate group
                                                         (bank (register-bank target)))
  (attach-assignment (build-live-machine core definition revision :target target :optimize optimize
                                         :guard-fixnums guard-fixnums :rotate rotate :group group)
                     bank))

(defun assign-helper-cfg (cfg regions observations)
  ;; A failed guess in a loop retires a lot of warm-up. Guess unsampled
  ;; sites only in loop-free bodies.
  (let ((*speculate-unsampled* (and *speculate-unsampled* (null regions))))
    (assign-helper-cfg-1 cfg regions observations)))

(defun guard-numeric-field-reads (cfg regions)
  ;; A setter suggests an interval, but only a guard on the particular
  ;; read proves it. Other reads of the same mutable field stay unknown.
  (when (and (not (cfg-origins cfg))
             (some (lambda (op) (or (eq (second op) :try-ash)
                                    (and regions (member (second op) '(:aref :store)))))
                   (core-function-operations (cfg-core cfg))))
    (let (counts indices values writers)
      (dolist (block (cfg-blocks cfg))
        (dolist (inst (bb-instructions block))
          (case (instruction-op inst)
            (:try-ash
             (pushnew (copy-source (first (instruction-inputs inst))) values)
             (pushnew (copy-source (second (instruction-inputs inst))) counts))
            ((:aref :store)
             (when (and regions (instruction-layout-hint inst))
               (pushnew (copy-source (second (instruction-inputs inst))) indices)))
            (:field-inline
             (let* ((imm (instruction-immediate inst)) (bounds (field-write-bounds imm)))
               (when (and bounds (zerop (first bounds)))
                 (push (second imm) writers)))))))
      (when writers
        (dolist (value (union values (union counts indices)))
          ;; For an induction variable check the initial read. Range
          ;; analysis still has to prove the update on every backedge.
          (let* ((head (ssa-name-block value))
                 (region (and (eq :phi (ssa-name-origin value))
                              (find head regions :key #'natural-loop-header)))
                 (slot (and region (position value (bb-parameters head))))
                 (edge (and slot (first (bb-outgoing (natural-loop-preheader region)))))
                 (read (ssa-name-origin (if edge (copy-source (nth slot (arc-arguments edge))) value))))
            (when (and (instruction-p read) (eq :field-inline (instruction-op read))
                       (instruction-before read)
                       (or edge (member value values) (member value counts)))
              (destructuring-bind (link (kind index ((layout bounds)))) (instruction-immediate read)
                (when (and (eq kind :read) (null bounds))
                  (dolist (writer writers)
                    (destructuring-bind (op field ((type range))) writer
                      (declare (ignore op))
                      (when (and (= index field) (= layout type)
                                 (or (member value values) (member value indices)
                                     (<= (second range) 62)))
                        (setf (instruction-immediate read) (list link (list :read index (third writer))))
                        (return)))))))))))))

(defun assign-helper-cfg-1 (cfg regions observations)
  ;; Unsampled + and - sites are guessed fixnum even without any rows.
  (when (or observations *speculate-unsampled*)
    (let (writers)
      ;; When a loop stores through the same argument, its layout
      ;; guard can also protect reads with independently checked indices.
      (when (and regions (not (cfg-origins cfg)))
        (dolist (block (cfg-blocks cfg))
          (dolist (inst (bb-instructions block))
            (when (eq (instruction-op inst) :store)
              (pushnew (copy-source (first (instruction-inputs inst))) writers)))))
      (apply-operand-observations
       cfg (or observations #())
       (lambda (block args)
         (or (eq :s390x egcl.abi::*machine-target*)
             (masked-index-minimum (second args))
             (and regions (not (cfg-origins cfg))
                  (let ((owner (copy-source (first args))))
                    (or (member owner writers)
                        (not (eq (ssa-name-origin owner) :entry))
                        (vector-index-minimum regions block args)))))))))
  (guard-numeric-field-reads cfg regions)
  (let* ((target egcl.abi::*machine-target*)
         (analysis (analyze-ranges cfg :regions regions :guard-counters t
                                   :guard-products (and *split-arithmetic* observations)))
         (low (and (not (cfg-origins cfg)) (masked-arithmetic-sites cfg analysis (null regions))))
         ;; The x86-64 loop matchers still expect two-input guards.
         (machine (let ((*guard-immediates* (or (null regions) (eq target :s390x))))
                    (select-machine-function cfg regions analysis target
                                           (and (or observations *speculate-unsampled*) :profile)
                                           low))))
    (when regions
      (setf (machine-function-index-ranges machine) (range-analysis-inputs analysis)))
    (attach-assignment (attach-liveness machine t) (register-bank target))))

(defun build-helper-machine (core observations)
  (unless (member egcl.abi::*machine-target* '(:x64 :s390x))
    (return-from build-helper-machine (build-assigned-machine core 1 1 :guard-fixnums :helper)))
  (multiple-value-bind (cfg regions) (build-loop-ssa core 1 1)
    (when (and regions (eq :x64 egcl.abi::*machine-target*)
               (loop for form in (core-function-operations core)
                             thereis (and (eq (second form) :vector-call)
                                          (egcl.abi::vector-length-mode-p (fourth form)))))
      (multiple-value-bind (new owner) (hoist-helper-length cfg regions)
        (when new
          (multiple-value-bind (moved loops) (build-loop-ssa new 1 1)
            (let* ((candidate (assign-helper-cfg moved loops observations))
                   (guard (assoc owner (machine-function-entry-checks candidate))))
              (when (and guard (or (eql (cdr guard) 0)
                                   (and (consp (cdr guard)) (member (second guard) '(:octets :u16s :vector)))))
                (return-from build-helper-machine candidate)))))))
    (assign-helper-cfg cfg regions observations)))

(defun retarget-branch (form target)
  ;; A checked branch may carry a failure link after its destination.
  (let* ((roles (egcl.abi::core-contract-roles (egcl.abi::core-contract (second form))))
         (copy (copy-list form)))
    (setf (nth (+ 2 (position :imm roles)) copy) target)
    copy))

(defstruct assigned-comparison left right fixnum-mask)

(defstruct assigned-leaf inputs output (fixnum-mask 0) interval-proof in-bounds mixed-add)

(defstruct move-schedule entry (leaves (make-hash-table)) (before (make-hash-table)) (after (make-hash-table))
  (targets (make-hash-table)) (comparisons (make-hash-table))
  (poll-saves (make-hash-table)) (numeric-saves (make-hash-table)) stubs)

(defun schedule-assignment (machine &key inline-jumps)
  (let* ((allocation (machine-function-assignment machine))
         (live (machine-function-liveness machine))
         (schedule (make-move-schedule))
         (splits (assignment-splits allocation)))
    (labels ((edge-moves (edge)
               ;; Preheaders with no Core operation join incoming names
               ;; before the final shuffle into the loop header.
               (loop for e = edge then (first (bb-outgoing to))
                     for to = (arc-to e)
                     append (gethash e (assignment-edges allocation))
                     while (and (null (bb-instructions to)) (bb-outgoing to))
                     do (assert (null (rest (bb-outgoing to))))))
             (after (id moves)
               (when moves
                 (setf (gethash id (move-schedule-after schedule))
                       (append (gethash id (move-schedule-after schedule)) moves)))))
      (dolist (b (cfg-blocks (machine-function-cfg machine)))
        (let* ((index (bb-index b))
               (ops (aref (machine-function-blocks machine) index))
               (last (when ops (machine-op-source (car (last ops)))))
               (id (when last (instruction-id last))))
          (dolist (op ops)
            (let* ((inst (machine-op-source op))
                   (moves (gethash (gethash op (live-plan-positions live)) splits)))
              (when (member (machine-op-opcode op) '(:leaf :generic-arithmetic))
                (let ((at (gethash op (live-plan-positions live)))
                      (dst (first (machine-op-outputs op))))
                  (assert (null (rest (machine-op-outputs op))))
                  (setf (gethash (instruction-id inst) (move-schedule-leaves schedule))
                        (make-assigned-leaf
                         :mixed-add (and (eq (instruction-op inst) :add)
                                         (equal (instruction-tag-hint inst)
                                                (list (list 0 egcl.abi::+single-tag+)
                                                      (list egcl.abi::+single-tag+ 0))))
                         :interval-proof
                         (or (machine-op-interval-proof op)
                             (when (and (eq (instruction-op inst) :fixnum-test)
                                        (= 1 (machine-op-fixnum-mask op)))
                               (let ((args (instruction-args inst)))
                                 (if (and (= (fourth args) +fix-low+)
                                          (= (fifth args) +fix-high+))
                                     :range :tag))))
                         :in-bounds (machine-op-in-bounds op)
                         :fixnum-mask (machine-op-fixnum-mask op)
                         :inputs (append (loop for name in (machine-op-inputs op)
                                               collect (assigned-location allocation name at))
                                         (when (machine-op-immediate op)
                                           (list (list :immediate (machine-op-immediate op)))))
                         :output (and dst (assigned-location allocation dst (+ at 2)))))))
              (when (and (eq :template (machine-op-opcode op))
                         (or (equal '(:flags) (machine-op-clobbers op))
                             (and (equal '(:slow-arithmetic :flags) (machine-op-clobbers op))
                                  (eq :branch-real-ge (instruction-op inst)))))
                (assert (member (instruction-op inst) '(:exit-ge :exit-lt :short-group :full-group :branch-eq :branch-real-ge)))
                (destructuring-bind (left right) (machine-op-inputs op)
                  (let ((at (gethash op (live-plan-positions live))))
                    (setf (gethash (instruction-id inst) (move-schedule-comparisons schedule))
                          (make-assigned-comparison
                           :left (assigned-location allocation left at)
                           :right (assigned-location allocation right at)
                           :fixnum-mask (machine-op-fixnum-mask op))))))
              ;; A resolved tail jump can close a cycle. Its request check
              ;; precedes argument moves and uses the same snapshot as POLL.
              (when (or (member (instruction-op inst) '(:save-invoke :forward-call))
                        (member :slow-poll (machine-op-clobbers op))
                        (member :slow-arithmetic (machine-op-clobbers op)))
                (let* ((key (resume-state-key (instruction-before inst)))
                       (recipe (gethash key (assignment-recipes allocation))))
                  (setf (gethash (instruction-id inst)
                                 (if (member (instruction-op inst) '(:poll :save-invoke :forward-call :cons))
                                     (move-schedule-poll-saves schedule)
                                     (move-schedule-numeric-saves schedule)))
                        (loop for (home src) in (frame-recipe-sources recipe)
                              when (eq :reg (first src)) collect (list (list :slot home) src)))))
              (when moves
                (assert (not (member (instruction-op inst) '(:commit :label))))
                (setf (gethash (instruction-id inst) (move-schedule-before schedule)) moves))))
          ;; Splits after a full clobber end in homes already. All
          ;; nontrivial exit moves belong to an individual CFG edge.
          (assert (not (gethash (live-block-exit (aref (live-plan-blocks live) index)) splits)))
          (when (or ops (eq b (cfg-entry (machine-function-cfg machine))))
            (dolist (edge (bb-outgoing b))
              (let ((moves (edge-moves edge)))
                (ecase (arc-kind edge)
                  (:entry (setf (move-schedule-entry schedule) moves))
                  ((:transfer :attempt :unwind :landing) (assert (null moves)))
                  ((:next :success :after-call) (after id moves))
                  ((:eq :nil :exit :jump :miss)
                   (when moves
                     (if (and inline-jumps (eq (arc-kind edge) :jump))
                         ;; The jump has no operands or alternate successor.
                         ;; Its edge reads the locations established by splits.
                         (let ((before (move-schedule-before schedule)))
                           (setf (gethash id before) (append (gethash id before) moves)))
                         (let ((stub (gensym)))
                           (setf (gethash id (move-schedule-targets schedule)) stub)
                           (push (list stub moves (instruction-immediate last))
                                 (move-schedule-stubs schedule)))))))))))))
    schedule))

;;; Speculate on the interior of a flat vector scan. Interpret a trip
;;; from poll to poll symbolically. A leaf commits stores and advances
;;; two cursors. Every other outcome can run the existing scalar trip
;;; from its original state. No user code or safepoint may be skipped.
(defun scan-offset-p (x)
  (and (consp x) (eq (first x) :offset)))

(defun scan-base (x)
  (and (scan-offset-p x) (zerop (third x)) (second x)))

(defun scan-offset (x n)
  (let ((k (+ (third x) n)))
    (and (<= -8 k 8) (list :offset (second x) k))))

(defun scan-expr (x)
  (if (integerp x) x (fourth x)))

(defun scan-expression-fits-p (expr)
  ;; Cap both code expansion (including repeated uses of a subtree)
  ;; and the number of simultaneously live intermediates. The left
  ;; operand occupies one register while evaluating the right.
  (let ((budget 32))
    (labels ((fits (x n)
               (and (plusp n) (plusp (decf budget))
                    (or (integerp x) (member (car x) '(:char :byte :word))
                        (and (fits (second x) n)
                             (or (integerp (third x)) (fits (third x) (1- n))))))))
      (fits expr 4))))

(defun scan-number (lo hi expr)
  (when (<= -2147483648 lo hi 2147483647)
    (cond ((= lo hi) lo)
          ((scan-expression-fits-p expr) (list :number lo hi expr)))))

(defun scan-math (op x y)
  ;; Integer leaves are constants. Offsets are used only for indices,
  ;; loop limits and increments. Payload arithmetic fits signed dwords.
  (cond ((and (member op '(:add :sub)) (scan-offset-p x) (typep y '(integer -8 8)))
         (scan-offset x (if (eq op :sub) (- y) y)))
        ((and (eq op :add) (scan-offset-p y) (typep x '(integer -8 8)))
         (scan-offset y x))
        ((and (or (integerp x) (and (consp x) (eq (car x) :number)))
              (or (integerp y) (and (consp y) (eq (car y) :number))))
         (let* ((a (if (integerp x) x (second x))) (b (if (integerp x) x (third x)))
                (u (if (integerp y) y (second y))) (v (if (integerp y) y (third y)))
                (left (scan-expr x)) (right (scan-expr y)) (expr (list op left right)))
           (case op
             (:add (scan-number (+ a u) (+ b v) expr))
             (:sub (scan-number (- a v) (- b u) expr))
             (:integer-product
              (when (typep y '(integer 1 1048576))
                (scan-number (* a y) (* b y) expr)))
             (:ash-right
              (when (typep y '(integer 0 30))
                (scan-number (ash a (- y)) (ash b (- y)) expr)))
             (:logand
              (cond ((and (integerp x) (not (integerp y))) (scan-math op y x))
                    ((and (integerp y) (>= y 0))
                     (if (and (>= a 0) (<= b y) (zerop (logand y (1+ y))))
                         x (scan-number 0 y expr)))))
             ((:logior :logxor)
              (when (and (>= a 0) (>= u 0))
                ;; Adjacent high and low octets can use a single load.
                (if (and (eq op :logior) (consp left) (eq (car left) :integer-product)
                         (eql (third left) 256) (consp (second left)) (eq (caadr left) :byte)
                         (consp right) (eq (car right) :byte)
                         (= (second (second left)) (1+ (second right))))
                    (scan-number 0 65535 (list :word (second right)))
                    (scan-number 0 (1- (ash 1 (integer-length (max b v)))) expr)))))))))

(defun scan-interior (ops header homes count)
  ;; Offset expressions may refer to a live home only. The chosen trip
  ;; starts at least 16 positions before END, with eight free output
  ;; positions. Reject any path that needs a larger lookahead.
  (let ((labels (make-hash-table)) (env (make-array count :initial-element nil))
        (fuel 5000) (leaves 0) roles numeric)
    (loop for tail on ops when (eq (second (car tail)) :label)
          do (setf (gethash (third (car tail)) labels) tail))
    (labels
        ((role (key home)
           (let ((old (assoc key roles)))
             (cond (old (eql home (cdr old)))
                   ((and home (not (rassoc home roles)))
                    (push (cons key home) roles)))))
         (input (x)
           (when (scan-offset-p x)
             (pushnew (second x) numeric)
             (second x)))
         (limit-test (x y)
           ;; Infer the advancing index and its upper bound from
           ;; I >= END or END-k >= I. Subsequent tests must agree.
           (when (and (scan-offset-p x) (scan-offset-p y))
             (let ((i (input x)) (j (input y)))
               (when (/= i j)
                 (when (and (not (assoc :i roles)) (minusp (third x))) (role :i j))
                 (if (eql j (cdr (assoc :i roles)))
                     (and (role :end i) (> (- (third x) (third y)) -16) :above)
                     (and (role :i i) (or (role :end j) (role :mirror j))
                          (< (- (third x) (third y)) 16) :below))))))
         (finish (state writes)
           (let ((i (cdr (assoc :i roles))) di dj)
             (dolist (home homes)
               (let ((x (aref state home)))
                 (cond ((eql home (scan-base x)))
                       ((and (eq x :nil) (role :flag home)))
                       ((and (scan-offset-p x) (= home (second x)) (<= 1 (third x) 8))
                        (cond ((eql i home) (setf di (third x)))
                              ((role :j home) (setf dj (third x)))
                              (t (return-from finish nil))))
                       (t (return-from finish nil)))))
             (when (and di dj (assoc :src roles) (assoc :end roles) (< leaves 40))
               (incf leaves)
               (list :advance di dj (reverse writes)))))
         (split (test x cut left right state writes depth)
           ;; Refine every copy of X on both edges. An equality test can
           ;; refine only the matching edge to a contiguous interval.
           (let* ((other (copy-seq state)) (expr (scan-expr x))
                  (eqp (eq test :equal))
                  (lo (if eqp x (scan-number (second x) (1- cut) expr)))
                  (hi (if eqp cut (scan-number cut (third x) expr))))
             (dotimes (i (length state))
               (when (eq (aref state i) x)
                 (setf (aref state i) lo (aref other i) hi)))
             (let ((l (walk left state writes (1+ depth)))
                   (r (walk right other writes (1+ depth))))
               (if (equal l r) l (list test expr cut l r)))))
         (walk (pc state writes depth)
           (when (> depth 32) (return-from walk nil))
           (loop while (and pc (plusp (decf fuel))) do
             (let* ((row (pop pc)) (op (second row)) (dst (third row))
                    (a (fourth row)) (b (fifth row)) (k (sixth row)))
               (flet ((getv (n) (or (aref state n) (return-from walk nil)))
                      (put (v) (setf (aref state dst) (or v (return-from walk nil)))))
                 (case op
                   (:label (when (eq dst header) (return (finish state writes))))
                   (:jump (setf pc (gethash dst labels)))
                   (:copy (put (getv a)))
                   (:constant (put (and (typep a '(signed-byte 32)) a)))
                   (:nil (put :nil))
                   ;; Core represents NIL separately. Only truth is observable here.
                   (:symbol (put :true))
                   (:fixnum-test
                    (let ((x (getv a)) (truth (getv b)) (hi (seventh row)))
                      (unless (and (eq truth :true)
                                   (cond ((input x) (<= k -8 4294967304 hi))
                                         ((integerp x) (<= k x hi))
                                         ((and (consp x) (eq (car x) :number))
                                          (<= k (second x) (third x) hi))))
                        (return nil))
                      (put truth)))
                   (:branch-nil
                    (let ((x (getv dst)))
                      (cond ((or (eq x :nil) (role :flag (scan-base x)))
                             (setf pc (gethash a labels)))
                            ((eq x :true))
                            (t (return nil)))))
                   ((:add :sub :integer-product :logand :logior :logxor :ash-right)
                    (let ((x (getv a)) (y (getv b)))
                      (input x) (input y)
                      (put (scan-math op x y))))
                   ((:branch-real-ge :exit-ge :branch-eq)
                    (let* ((x (getv dst)) (y (getv a)) (target (gethash b labels))
                           (cmp (limit-test x y)) (eqp (eq op :branch-eq)))
                      (cond
                        ;; I and END are strictly separated in the interior.
                        (cmp (when (and (not eqp) (eq cmp :above)) (setf pc target)))
                        ((and (not eqp) (eql x 0) (role :maximum (scan-base y)))
                         (setf pc target))
                        ((and (integerp x) (integerp y))
                         (when (if eqp (= x y) (>= x y)) (setf pc target)))
                        (t
                         (when (integerp x)
                           (rotatef x y)
                           ;; C >= X is the complement of X >= C+1.
                           (unless eqp (incf y) (rotatef pc target)))
                         (unless (and (integerp y) (consp x) (eq (car x) :number))
                           (return nil))
                         (cond (eqp
                                (when (<= (second x) y (third x))
                                  (return (split :equal x y pc target state writes depth))))
                               ((< (third x) y))
                               ((>= (second x) y) (setf pc target))
                               (t (return (split :split x y pc target state writes depth))))))))
                   ((:schar :aref)
                    (let ((owner (scan-base (getv a))) (index (getv b)))
                      (unless (and (not writes) (role :src owner) (role :i (input index))
                                   (<= 0 (third index) 7) (role :read-kind op))
                        (return nil))
                      (put (if (eq op :schar) (list :char (third index))
                               (scan-number 0 255 (list :byte (third index)))))))
                   (:char-code
                    (let ((x (getv a)))
                      (unless (and (consp x) (eq (first x) :char)) (return nil))
                      (put (scan-number 0 1114111 x))))
                   (:code-char
                    (let ((x (getv a)))
                      (unless (or (and (integerp x) (<= 0 x #x10ffff) (not (<= #xd800 x #xdfff)))
                                  (and (consp x) (eq (car x) :number)
                                       (<= 0 (second x) (third x) #x7fffffff)))
                        (return nil))
                      (unless (or (integerp x)
                                  (and (<= (third x) #x10ffff)
                                       (or (< (third x) #xd800) (>= (second x) #xe000))))
                        (unless (eq (second (car pc)) :schar-store) (return nil))
                        (unless (and (eql (sixth (car pc)) dst) (not writes)) (return nil)))
                      (put (list :code x))))
                   ((:store :schar-store)
                    (let ((owner (scan-base (getv a))) (index (getv b)) (x (getv k)))
                      (unless (and (< (length writes) 8) (role :dst owner) (role :j (input index))
                                   (<= 0 (third index) 7) (role :write-kind op)
                                   (if (eq op :store)
                                       (or (and (integerp x) (<= 0 x 255))
                                           (and (consp x) (eq (car x) :number)
                                                (<= 0 (second x) (third x) 255)))
                                       (and (null writes) (consp x) (eq (car x) :code))))
                        (return nil))
                      (push (list (third index) (if (eq op :store) x (second x))) writes)
                      (setf (aref state dst) nil)))
                   (otherwise (return nil))))))))
      (let ((start (gethash header labels)))
        (dolist (h homes) (setf (aref env h) (list :offset h 0)))
        (let ((tree (walk (cddr start) env nil 0)))
          (when (and tree (plusp leaves)
                     (every (lambda (h) (member (car (rassoc h roles)) '(:i :end :mirror :j))) numeric))
            (list tree roles)))))))

(defun assigned-scan-loop (machine schedule region location)
  (let* ((head (natural-loop-header region)) (instructions (bb-instructions head))
         (poll (second instructions)) (plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine))) (ops (core-function-operations core)))
    (when (and poll (eq (instruction-op (first instructions)) :label)
               (eq (instruction-op poll) :poll)
               (not (gethash (instruction-id poll) (move-schedule-before schedule)))
               (or (find :aref ops :key #'second) (find :schar ops :key #'second)))
      (let* ((frame (gethash (resume-state-key (instruction-before poll)) (assignment-recipes plan)))
             (sources (and frame (frame-recipe-sources frame)))
             (start (member (instruction-id poll) ops :key #'first))
             (header (first (instruction-args (first instructions))))
             (trace (and sources (eq (second (car start)) :poll)
                         (eq start (cdr (member (instruction-id (first instructions)) ops :key #'first)))
                         (scan-interior ops header (mapcar #'first sources) (core-function-homes core)))))
        (when trace
          (let* ((roles (second trace)) (changed (list (cdr (assoc :i roles)) (cdr (assoc :j roles))))
                 (regs (loop for (key . home) in roles
                             collect (cons key (if (integerp home)
                                                   (funcall location (second (assoc home sources)))
                                                   home)))))
            ;; The recipe must be the only live copy of each cursor.
            (when (and (every #'cdr regs)
                       (loop for h in changed for loc = (second (assoc h sources))
                             always (= 1 (count loc sources :key #'second :test #'equal)))
                       (loop for loc being the hash-keys of (gethash head (home-fact-entries machine plan))
                             using (hash-value name) for home = (ssa-name-variable name)
                             always (or (not (member home changed))
                                        (equal loc (second (assoc home sources))))))
              (list (instruction-id poll) (first trace) regs))))))))

(defun bounded-octet-scan (core sites)
  ;; Prove one full iteration symbolically. All three exits must return
  ;; the current count. The only loop-carried changes are unit advances
  ;; of both indices and the count, optionally masked at the boundary.
  (unless (and (= 4 (core-function-arity core)) (null (core-function-minimum core))
               (not (core-function-rest-p core)))
    (return-from bounded-octet-scan nil))
  (multiple-value-bind (body checks) (integer-entry-checks core)
    (let* ((init (first body)) (head (second body)) (poll (third body))
           (a (fourth body)) (b (fifth body))
           (vec (fourth a)) (x (fifth a)) (y (fifth b)) (n (third init))
           (mask (third (first checks))) (tail (nthcdr 5 body))
           (env (make-array (core-function-homes core) :initial-element nil))
           (fuel 128) end limit stopped)
      (labels ((require-scan (ok) (unless ok (return-from bounded-octet-scan nil)))
               (octet-read-p (row)
                 ;; Require the same layout evidence as scalar AREF.
                 (let ((op (and (eq (second row) :aref) (gethash (first row) sites))))
                   (and op (member (machine-op-opcode op) '(:octet-read :guard-aref))
                        (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+))))
               (value (i) (or (aref env i) (return-from bounded-octet-scan nil)))
               (target (label)
                 (or (member label body :key (lambda (op) (and (eq (second op) :label) (third op))))
                     (return-from bounded-octet-scan nil)))
               ;; Bound traversal even for an unrelated cyclic graph.
               (next (pc)
                 (require-scan (plusp (decf fuel)))
                 (case (second (car pc))
                   (:jump (next (target (third (car pc)))))
                   (:label (if (eq pc (cdr body)) pc (next (cdr pc))))
                   (t pc)))
               (exit-p (pc)
                 (let ((op (first (next pc))))
                   (and (eq (second op) :return) (= (length op) 3) (eq (value (third op)) :count))))
               (unit-step (key i)
                 (let ((v (value i)))
                   (require-scan (and (consp v) (eq (car v) key)
                                      (or (null (cdr v))
                                          (>= (cdr v) (if (eq key :count) limit mask))))))))
        (require-scan (and (eq (second init) :constant) (eql (fourth init) 0) (>= n 4)
                           (eq (second head) :label) (eq (second poll) :poll)
                           (octet-read-p a) (octet-read-p b) (eql vec (fourth b))
                           (= (length checks) 3) (typep mask '(unsigned-byte 29))
                           (zerop (logand mask (1+ mask)))
                           (every (lambda (i) (typep i '(integer 0 3))) (list x y vec))
                           (/= x y vec) (not (assoc vec checks))
                           (assoc x checks) (assoc y checks)
                           (every (lambda (item) (equal (cdr item) (list 0 mask))) checks)))
        (setf end (- 6 x y vec))
        (require-scan (assoc end checks))
        (setf (aref env vec) :vector (aref env x) :x (aref env y) :y
              (aref env end) :end (aref env n) :count)
        (require-scan (and (>= (third a) 4) (>= (third b) 4)))
        (setf (aref env (third a)) :left (aref env (third b)) :right)
        ;; Follow the continue edge of each comparison. The opposite
        ;; edge may contain jumps and labels but no work before RETURN.
        (let ((bytes nil))
          (loop
            (setf tail (next tail))
            (when (eq tail (cdr body)) (return))
            (let* ((op (pop tail)) (dst (third op)) (p (fourth op)) (q (fifth op)))
              (case (second op)
                (:copy (setf (aref env dst) (value p)))
                (:constant (require-scan (typep p '(unsigned-byte 30))) (setf (aref env dst) p))
                (:symbol (setf (aref env dst) :symbol))
                (:fixnum-test
                 ;; Follow only tests implied by the range checks at entry
                 ;; or the computation of a masked increment.
                 (let ((v (value p)) (test (pop tail)))
                   (require-scan
                    (and (eq (value q) :symbol)
                         (eq (second test) :branch-nil) (eql (third test) dst)
                         (<= (sixth op) 0)
                         (>= (seventh op)
                             (cond ((integerp v) v) ((member v '(:left :right)) 255)
                                   ((member v '(:x :y :end)) mask)
                                   ((eq v :count) 512) ((consp v) (or (cdr v) (1+ mask)))
                                   (t (return-from bounded-octet-scan nil)))))))
                 (setf (aref env dst) nil))
                (:branch-eq
                 (let ((l (value dst)) (r (value p)) (yes (target q)))
                   (cond ((and (not bytes) (eq l :left) (eq r :right) (exit-p tail))
                          (setf bytes t tail yes))
                         ((and (not limit) (eq l :count) (typep r '(integer 16 512)) (exit-p yes))
                          (setf limit r))
                         ((and (not stopped) (eq l :x) (eq r :end) (exit-p yes))
                          (setf stopped t))
                         (t (return-from bounded-octet-scan nil)))))
                (:add
                 (require-scan (and (member (value p) '(:x :y :count)) (eql (value q) 1)))
                 (setf (aref env dst) (cons (value p) nil)))
                (:logand
                 (let ((l (value p)) (r (value q)))
                   (when (integerp l) (rotatef l r))
                   (require-scan (and (consp l) (null (cdr l)) (integerp r)
                                      (zerop (logand r (1+ r)))))
                   (setf (aref env dst) (cons (car l) r))))
                (t (return-from bounded-octet-scan nil)))))
          (require-scan (and bytes limit stopped (<= (* 16 (ceiling limit 16)) mask) (eq (value vec) :vector)
                             (eq (value end) :end)))
          (unit-step :x x) (unit-step :y y) (unit-step :count n)
          (list vec x y end mask limit))))))

(defun assigned-xor-loop (machine region frame location &optional guard)
  ;; Match the entire recurrence. A backend with preheader guards must
  ;; use exactly the guarded reads and locations. Otherwise require the
  ;; selected access layouts and return the maximum legal index for an
  ;; explicit endpoint check before calling the checked block helper.
  (let ((reads (second guard)) (slice (sixth guard))
        (index-limit #x3fffffff))
    (when guard
      (unless (and slice (= (fifth guard) 512) (= (length reads) 2)
                   (eql (machine-op-immediate (first reads)) egcl.abi::+u16-vector-layout+))
        (return-from assigned-xor-loop nil)))
    (let* ((head (natural-loop-header region)) (block head)
           (poll (second (bb-instructions head)))
           (sources (frame-recipe-sources frame))
           (state (loop for (home) in sources collect (cons home home)))
           (sites (machine-function-sites machine))
           (iv (counted-induction region))
           hi lo index counter bound buffer table)
      (unless iv (return-from assigned-xor-loop nil))
      (labels ((check (ok) (unless ok (return-from assigned-xor-loop nil)))
               (value (home)
                 (or (cdr (assoc home state)) (return-from assigned-xor-loop nil)))
               (bind (home expr)
                 (check expr)
                 (push (cons home expr) state))
               (loc (home) (second (assoc home sources))))
        (loop repeat (length (natural-loop-blocks region)) do
          (let ((path :next))
            (dolist (inst (bb-instructions block))
              (let* ((args (instruction-args inst)) (a (first args)) (b (second args))
                     (op (gethash (instruction-id inst) sites)))
                (case (instruction-op inst)
                  (:label)
                  (:poll (check (eq inst poll)))
                  (:jump (setf path :jump))
                  (:exit-ge
                   (check (eq inst (induction-test iv)))
                   (setf counter (value a) bound (value b)))
                  (:copy (bind a (value b)))
                  (:constant (bind a (case b (1 :one) (2 :two) (8 :eight) (255 :mask) (256 :scale))))
                  (:symbol (bind a :symbol))
                  (:fixnum-test
                   (let ((max (case (value b)
                                ((:key :hi-byte) 255) ((:even :odd) 511)
                                ((:upper :lower :new-hi :new-lo) 65535)
                                (:next-index
                                 (if guard (fifth slice)
                                     (setf index-limit (min index-limit (fifth args))))))))
                     (check (and max (eq (value (third args)) :symbol)
                                 (<= (fourth args) 0 max (fifth args))))
                     (bind a :true)))
                  (:branch-nil (check (eq (value a) :true)))
                  (:aref
                   (let ((owner (value b)) (sub (value (third args))))
                     (check (and counter op (eq (machine-op-opcode op) :guard-aref)))
                     (cond ((if guard (eq op (first slice))
                                (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+))
                            (check (not buffer))
                            (setf buffer owner index sub)
                            (bind a :byte))
                           ((if guard (member op reads)
                                (eql (machine-op-immediate op) egcl.abi::+u16-vector-layout+))
                            (check (or (not table) (eql table owner)))
                            (setf table owner)
                            (bind a (case sub (:even :upper) (:odd :lower))))
                           (t (return-from assigned-xor-loop nil)))))
                  (:logand
                   (check (and (not hi) (eq :mask (value (third args)))))
                   (if lo
                       (progn (setf hi (value b)) (bind a :hi-byte))
                       (progn (setf lo (value b)) (bind a :lo-byte))))
                  ((:logxor :add :integer-product :rational-product :ash-right)
                   (let ((x (value b)) (y (value (third args))))
                     (bind a
                           (case (instruction-op inst)
                             (:logxor (cond ((and (eq x :lo-byte) (eq y :byte)) :key)
                                            ((and (eq x :scaled) (eq y :lo-shift)) :shifted)
                                            ((and (eq x :shifted) (eq y :lower)) :new-lo)
                                            ((and (eq x :hi-shift) (eq y :upper)) :new-hi)))
                             (:add (and (eq y :one)
                                        (cond ((eq x :even) :odd)
                                              ((eql x index) :next-index)
                                              ((eql x counter) :next-counter))))
                             ((:integer-product :rational-product)
                              (cond ((and (eq x :key) (eq y :two)) :even)
                                    ((and (eq x :hi-byte) (eq y :scale)) :scaled)))
                             (:ash-right (and (eq y :eight)
                                              (cond ((eql x hi) :hi-shift)
                                                    ((eql x lo) :lo-shift))))))))
                  (otherwise (return-from assigned-xor-loop nil)))))
            (let ((edge (find path (bb-outgoing block) :key #'arc-kind)))
              (check edge)
              (setf block (arc-to edge)))
            (when (eq block head) (return))
            (check (member block (natural-loop-blocks region)))))
        (let* ((changed (list hi lo index counter))
               (args (append changed (list bound buffer table)))
               (locs (mapcar #'loc args)))
          (check (and (eq block head) (every #'integerp args)
                      (= 7 (length (remove-duplicates args)))
                      (= 7 (length (remove-duplicates locs :test #'equal)))
                      (equal (mapcar #'value changed) '(:new-hi :new-lo :next-index :next-counter))
                      (or (not guard)
                          (and (equal (loc buffer) (second slice)) (equal (loc index) (third slice))
                               (equal (loc bound) (fourth slice)) (equal (loc table) (fourth guard))))
                      (every (lambda (home) (funcall location (loc home))) changed)))
          (dolist (source sources)
            (let ((home (first source)))
              (check (or (member home changed) (eql (value home) home)))))
          ;; A live duplicate can make the allocator omit a later store.
          ;; Only mirror a slot proved to contain the exact same SSA value.
          (let ((entries (gethash head (home-fact-entries machine (machine-function-assignment machine))))
                mirrors)
            (loop for place being the hash-keys of entries using (hash-value name)
                  for home = (ssa-name-variable name)
                  when (and (member home changed) (not (equal place (loc home)))) do
                    (check (and (not guard) (member (first place) '(:slot :spill))
                                (not (member place sources :key #'second :test #'equal))
                                (eq name (gethash (loc home) entries))))
                    (push (list place (loc home)) mirrors))
            (values locs index-limit mirrors)))))))

(defun adjusted-integer-expression (core)
  ;; A terminal comparison may return a bounded sum, or that sum
  ;; reduced by a constant. Interpret copies and reused homes in order.
  ;; Both the right shift and low mask are bounded by 31 bits, so their
  ;; sum fits a fixnum. The unsigned comparison also proves the
  ;; subtraction cannot underflow on the path that returns it.
  (multiple-value-bind (ops checks) (integer-entry-checks core)
    (unless (and (= (core-function-arity core) 1) (= (length checks) 1)
                 (eql 0 (second (first checks))) (typep (third (first checks)) '(unsigned-byte 31)))
      (return-from adjusted-integer-expression nil))
    (let ((values (make-array (core-function-homes core) :initial-element nil)))
      (labels ((reject () (return-from adjusted-integer-expression nil))
               (read-home (i) (or (aref values i) (reject)))
               (take (kind)
                 (unless (and ops (eq (second (car ops)) kind)) (reject))
                 (pop ops))
               (result ()
                 (let ((ret (take :return)))
                   (unless (= (length ret) 3) (reject))
                   (read-home (third ret)))))
        (setf (aref values 0) :arg)
        (loop until (eq (second (car ops)) :branch-real-ge) do
          (let* ((op (pop ops)) (dst (third op)) (x (fourth op)) (y (fifth op)))
            (unless (and op (member (second op) '(:constant :copy :ash-right :logand :add))) (reject))
            (setf (aref values dst)
                  (case (second op)
                    (:constant (unless (typep x '(unsigned-byte 30)) (reject)) x)
                    (:copy (read-home x))
                    (:ash-right
                     (unless (and (eq (read-home x) :arg) (typep (read-home y) '(integer 0 62)))
                       (reject))
                     (list :ash-right (read-home y)))
                    (:logand
                     (let ((a (read-home x)) (b (read-home y)))
                       (when (integerp a) (rotatef a b))
                       (unless (and (eq a :arg) (integerp b)) (reject))
                       (list :logand b)))
                    (:add
                     (let ((a (read-home x)) (b (read-home y)))
                       (unless (and (consp a) (consp b)) (reject))
                       (when (eq (first a) :logand) (rotatef a b))
                       (unless (and (eq (first a) :ash-right) (eq (first b) :logand)) (reject))
                       (list :add (second a) (second b))))))))
        (let* ((cmp (take :branch-real-ge)) (sum (read-home (third cmp)))
               (limit (read-home (fourth cmp))))
          (unless (and (consp sum) (eq (first sum) :add) (typep limit '(integer 1 #x3fffffff))
                       (eq (result) sum) (eq (fifth cmp) (third (take :label)))) (reject))
          (let ((literal (take :constant)) (sub (take :sub)))
            (setf (aref values (third literal)) (fourth literal))
            (unless (and (eq (read-home (fourth sub)) sum) (eql (read-home (fifth sub)) limit))
              (reject))
            (setf (aref values (third sub)) :diff)
            (unless (eq (result) :diff) (reject)))
          (values (list :conditional-sub (second sum) (third sum) limit)
                  (vector (cdr (first checks)))))))))

(defun captured-value-reader-p (core)
  ;; The first CAR reads the environment, the second the lexical cell.
  ;; Only the captured value can leave the frame.
  (when (fixed-core-p core 0)
    (let ((ops (core-function-operations core)))
      (when (= 4 (length ops))
        (destructuring-bind (env cell value ret) ops
          (and (equal (cdr env) '(:environment 0))
               (eq (second cell) :car) (equal (cdddr cell) '(0))
               (eq (second value) :car) (equal (cdddr value) (list (third cell)))
               (equal (cdr ret) (list :return (third value)))))))))

(defun capture-operation (core count product-import)
  ;; Only single-result leaves. A miss can replay the whole call because
  ;; no operation in this prefix has a visible effect.
  (cond ((and (zerop count) (captured-value-reader-p core)) :read)
        ;; The checked primitive has a failure slot and a separate return.
        ;; The original invoke handles non-fixnums and overflow on a miss.
        ((and (= count 1) (fixed-core-p core 1)
              (= 6 (length (core-function-operations core)))
              (null (core-function-notinline core))
              (member (mapcar #'cdr (core-function-operations core))
                      '(((:environment 1) (:car 3 1) (:copy 2 0) (:car 4 3)
                         (:rational-product 5 2 4 0) (:return 5))
                        ((:environment 1) (:car 2 1) (:car 3 2) (:copy 4 3)
                         (:rational-product 5 4 0 0) (:return 5)))
                      :test #'equal))
         :rational-product)
        ((and (= count 1) (fixed-core-p core 1)
              (= 5 (length (core-function-operations core))))
         ;; The fixed * helper is a tail call. Its first argument is
         ;; copied before the second is evaluated in either order.
         (when (and product-import (null (core-function-notinline core))
                    (member (mapcar #'cdr (core-function-operations core))
                            '(((:environment 1) (:car 3 1) (:copy 2 0) (:car 4 3)
                               (:forward-call nil 0 2 4))
                              ((:environment 1) (:car 2 1) (:car 3 2) (:copy 4 3)
                               (:forward-call nil 0 4 0)))
                            :test #'equal))
           (return-from capture-operation :rational-product))
         (destructuring-bind (env cell value op ret) (core-function-operations core)
           (when (and (equal (cdr env) '(:environment 1))
                      (equal (cdr cell) '(:car 2 1))
                      (equal (cdr value) '(:car 3 2))
                      (member (second op) '(:add :sub))
                      (eql 4 (third op))
                      (equal (cdr ret) '(:return 4))
                      (not (member (first op) (core-function-notinline core))))
             (cond ((and (eql 3 (fourth op)) (eql 0 (fifth op))) (second op))
                   ((and (eql 0 (fourth op)) (eql 3 (fifth op)))
                    (if (eq :add (second op)) :add :argument-minus-capture))))))))

(defun shared-pair-reader-p (reader count &optional actuals)
  ;; A packed temporary may hold an argument to a call and later a copy
  ;; of the pair. Track possible aliases at each label, merging backedges
  ;; until stable. Only original pair arguments permit field projections.
  (when (and reader (= count (core-function-arity reader))
             (not (core-function-minimum reader)) (not (core-function-rest-p reader)))
    (let ((pairs nil) (joins nil) (changed t) (returned nil))
      (dotimes (i count)
        (when (or (null actuals) (eq (nth i actuals) :pair)) (push i pairs)))
      (loop while changed do
        (setf changed nil)
        (let ((aliases pairs))
          (flet ((edge (label)
                   (let ((entry (assoc label joins)))
                     (unless entry (push (setf entry (list label)) joins))
                     (dolist (h aliases)
                       (unless (member h (cdr entry))
                         (push h (cdr entry))
                         (setf changed t)))))
                 (independent (homes)
                   (when (intersection homes aliases) (return-from shared-pair-reader-p nil))))
            (dolist (op (core-function-operations reader))
              (let ((dst (third op)) (src (fourth op)))
                (case (second op)
                  (:label (setf aliases (union aliases (cdr (assoc dst joins)))))
                  (:branch-eq (edge (fifth op)))
                  (:branch-nil (edge src))
                  (:jump (edge dst) (setf aliases nil))
                  (:poll)
                  (:return
                   (unless (<= 1 (length (cddr op)) 3) (return-from shared-pair-reader-p nil))
                   (independent (cddr op))
                   (setf returned t aliases nil))
                  (otherwise
                   (case (second op)
                     ((:nil :symbol :constant :function :copy))
                     ((:car :cdr)
                      (unless (member src pairs) (return-from shared-pair-reader-p nil)))
                     (:call (independent (cddddr op)))
                     (:invoke (independent (cdddr op)))
                     (:tag-test
                      (unless (eq (sixth op) :function) (return-from shared-pair-reader-p nil))
                      (independent (list src (fifth op))))
                     (:symbol-cell
                      (unless (and (eql src 14) (= (length op) 6))
                        (return-from shared-pair-reader-p nil))
                      (independent (cddddr op)))
                     (otherwise (return-from shared-pair-reader-p nil)))
                   (when (< dst count) (return-from shared-pair-reader-p nil))
                   (setf aliases (if (and (eq (second op) :copy) (member src aliases))
                                     (adjoin dst aliases) (remove dst aliases))))))))))
      returned)))
