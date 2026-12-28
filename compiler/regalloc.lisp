;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Split SSA allocation. A location belongs to one value at a program
;;; point, never to a home for the entire body. Edge moves reconcile phis.
(in-package #:egcl.xc)

(defstruct placement node before moves inputs result after edge inline)
(defstruct register-plan target bank placements live-in)

(defun register-bank (target)
  ;; Reserve the primary result and transition registers for legalization
  ;; and cycle breaking. All other candidates must have ABI poll homes.
  (let ((mask (ecase target
                (:x64 egcl.abi::+x64-root-mask+)
                (:arm64 egcl.abi::+arm64-root-mask+)
                ;; R2 is both the first argument and the primary result,
                ;; so it plays the role RAX plays on x86-64.
                (:s390x (logandc2 egcl.abi::+s390x-root-mask+
                                  (ash 1 egcl.abi::+s390x-results-0+)))
                ;; The EGC1 AArch64 templates follow s390x: X0 is the
                ;; working register and primary result, X9 the scratch.
                (:aarch64 (logandc2 egcl.abi::+arm64-root-mask+
                                    (ash 1 egcl.abi::+arm64-results-0+)))
                ;; ppc64le follows AArch64: r3 is the working register
                ;; and primary result, r12 the scratch.
                (:ppc64le (logandc2 egcl.abi::+ppc64le-root-mask+
                                    (ash 1 egcl.abi::+ppc64le-results-0+)))
                ;; Registers here are WebAssembly locals, numbered from the
                ;; six argument parameters at 1. The engine allocates the
                ;; machine's own. None survives a call.
                (:wasm64 #x1fffffe))))
    (loop for i from 1 below 32 when (logbitp i mask) collect i)))

(defun parallel-moves (pairs)
  "Serialize simultaneous (destination source) moves with one reserved temp."
  (let ((todo (loop for (dst src) in pairs unless (equal dst src)
                    collect (list dst src)))
        (ordered nil))
    (unless (= (length pairs) (length (remove-duplicates pairs :key #'first :test #'equal)))
      (error "Conflicting parallel destinations"))
    (loop while todo
          for ready = (find-if (lambda (move)
                                 (not (find (first move) todo :key #'second :test #'equal)))
                               todo)
          do (cond (ready
                    (push ready ordered)
                    (setf todo (remove ready todo)))
                   (t
                    (let ((saved (caar todo)))
                      (push (list '(:scratch) saved) ordered)
                      (dolist (move todo)
                        (when (equal saved (second move))
                          (setf (second move) '(:scratch))))))))
    (nreverse ordered)))

(defun location-moves (from to)
  (parallel-moves
   (loop for src across from for dst across to when dst
         collect (list dst (or src (error "Missing live value for ~S" dst))))))

(defun tagged-slots (count mask)
  (map 'vector (lambda (i) (when (logbitp i mask) (list :slot i)))
       (loop for i below count collect i)))

(defvar *register-arguments* t)

(defun argument-registers (target)
  (ecase target
    (:x64 (list egcl.abi::+x64-args-0+ egcl.abi::+x64-args-1+ egcl.abi::+x64-args-2+
                egcl.abi::+x64-args-3+ egcl.abi::+x64-args-4+ egcl.abi::+x64-args-5+))
    ((:arm64 :aarch64) (list egcl.abi::+arm64-args-0+ egcl.abi::+arm64-args-1+ egcl.abi::+arm64-args-2+
                  egcl.abi::+arm64-args-3+ egcl.abi::+arm64-args-4+ egcl.abi::+arm64-args-5+))
    (:s390x (list egcl.abi::+s390x-args-0+ egcl.abi::+s390x-args-1+ egcl.abi::+s390x-args-2+
                  egcl.abi::+s390x-args-3+ egcl.abi::+s390x-args-4+ egcl.abi::+s390x-args-5+))
    (:ppc64le (list egcl.abi::+ppc64le-args-0+ egcl.abi::+ppc64le-args-1+ egcl.abi::+ppc64le-args-2+
                    egcl.abi::+ppc64le-args-3+ egcl.abi::+ppc64le-args-4+ egcl.abi::+ppc64le-args-5+))
    (:wasm64 (list 1 2 3 4 5 6))))

(defun entry-locations (core target bank mask)
  ;; The prologue also initializes canonical homes for baseline recovery.
  ;; Only select incoming registers available to this allocation.
  (let ((locations (tagged-slots (core-function-homes core) mask)))
    (when (and *register-arguments* (not (core-function-rest-p core)))
      ;; Omitted optionals and the hidden count exist only in homes.
      (loop for r in (argument-registers target)
            for h below (or (core-function-minimum core) (core-function-arity core))
            when (and (aref locations h) (member r bank))
              do (setf (aref locations h) (list :reg r))))
    locations))

(defun home-bits (homes)
  (loop with bits = 0 for i in homes do (setf bits (logior bits (ash 1 i)))
        finally (return bits)))

#-egcl
(defun branch-target (node)
  (when (member (ssa-node-op node) '(:jump :exit-ge :branch-real-ge :branch-nil :branch-eq :fixnum-add))
    (ssa-node-immediate node)))

(defun clobbers-registers-p (op)
  (member op '(:bind-symbol :bind-symbols :bind-current :try-rebind :bind-lists :bind-progv :end-progv
               :bind-special :read-special :write-special :unbind-special :unbind-specials :pop-target
               :call :format :structure :key-call :process-env :install-code :symbol-cell :vector-call
               :store :svstore :char-store :schar-store :forward-call :save-call :bind-values :peek-primary :pop-value :extend-values :nth-value :save-values :pack-arguments :combine-values)))

#-egcl
(defun solve-liveness (g nodes)
  ;; Home indices identify corresponding phi arguments on each edge.
  ;; A failing checked operation does not kill its old destination.
  (let* ((core (graph-core g))
         (count (length nodes))
         (entries (make-hash-table))
         (before (make-array (1+ count) :initial-element 0))
         (uses (make-array count))
         (all (1- (ash 1 (core-function-homes core)))))
    (loop for n across nodes for i from 0
          for requested = (core-function-recovery core)
          do (when (eq (ssa-node-op n) :label)
               (setf (gethash (ssa-node-immediate n) entries) i))
             (setf (aref uses i)
                   (logior (home-bits (mapcar #'ssa-value-home (ssa-node-inputs n)))
                           (cond ((eq requested :all) (if (ssa-node-before n) all 0))
                                 (t (home-bits (cdr (assoc (ssa-node-id n) requested)))))))
             (unless (<= (aref uses i) all) (error "Invalid recovery home")))
    (loop with changed = t while changed do
      (setf changed nil)
      (loop for i downfrom (1- count) to 0 for n = (aref nodes i)
            for target = (branch-target n)
            for next = (if (member (ssa-node-op n) '(:jump :return :return-saved :forward-call :numeric-failure))
                           0 (aref before (1+ i)))
            for out = (ssa-node-output n)
            for killed = (home-bits (mapcar #'ssa-value-home (ssa-node-packet-outputs n)))
            for live = (logior (aref uses i)
                               (if target (aref before (gethash target entries)) 0)
                               (logandc2 next (if out (ash 1 (ssa-value-home out)) killed)))
            unless (= live (aref before i))
              do (setf (aref before i) live changed t)))
    before))

#-egcl
(defun allocate-registers (g target &key (bank (register-bank target)) inline-sites)
  "Assign register fragments, spill homes and literals at each program point.
INLINE-SITES names validated call IDs that have no machine call on success."
  (unless (and (>= (length bank) 2) (= (length (remove-duplicates bank)) (length bank))
               (subsetp bank (register-bank target)))
    (error "Invalid ~A register set ~S" target bank))
  (let* ((nodes (coerce (graph-nodes g) 'vector))
         (count (core-function-homes (graph-core g)))
         (live (solve-liveness g nodes))
         (places (entry-locations (graph-core g) target bank (aref live 0)))
         (joins (make-hash-table))
         (result nil) (fallthrough t))
    ;; Fixed join assignments make both forward and back edges independent
    ;; of traversal order. Holes consume neither a register nor a spill.
    (loop for n across nodes for i from 0 when (eq (ssa-node-op n) :label) do
      (let ((layout (tagged-slots count (aref live i))) (free bank))
        (dotimes (h count)
          (when (and free (aref layout h)) (setf (aref layout h) (list :reg (pop free)))))
        (setf (gethash (ssa-node-immediate n) joins) layout)))
    (loop for n across nodes for i from 0
          for op = (ssa-node-op n)
          for out = (ssa-node-output n)
          for dst = (and out (ssa-value-home out))
          for sources = (mapcar #'ssa-value-home (ssa-node-inputs n))
          for inline = (and (eq op :call) (assoc (ssa-node-id n) inline-sites))
          for call = (and (clobbers-registers-p op) (null inline))
          for in-mask = (aref live i)
          for next-mask = (aref live (1+ i))
          do
      (let ((moves nil) (locked nil) (output nil) (inputs nil) (edge nil) (before nil))
        (labels
            ((record-moves (xs) (dolist (x xs) (push x moves)))
             (next-use (home)
               (loop for j from (1+ i) below (length nodes)
                     for future = (aref nodes j)
                     when (find home (ssa-node-inputs future) :key #'ssa-value-home)
                       return j
                     when (or (eq (ssa-node-op future) :label)
                              (and (ssa-node-output future)
                                   (= home (ssa-value-home (ssa-node-output future)))))
                       return most-positive-fixnum
                     finally (return most-positive-fixnum)))
             (acquire ()
               (let ((victim nil) (worst -1))
                 (dolist (r bank)
                   (let* ((loc (list :reg r)) (h (position loc places :test #'equal)))
                     (unless (member loc locked :test #'equal)
                       (unless h (return-from acquire loc))
                       (let ((cost (next-use h)))
                         (when (> cost worst) (setf worst cost victim h))))))
                 (unless victim (error "No register satisfies ~S" op))
                 (let ((loc (aref places victim)) (slot (list :slot victim)))
                   (push (list slot loc) moves)
                   (setf (aref places victim) slot)
                   loc)))
             (pin (h)
               (let ((loc (or (aref places h) (error "Missing input ~D" h))))
                 (unless (eq (car loc) :reg)
                   (let ((reg (acquire)))
                     (push (list reg loc) moves)
                     (setf loc reg (aref places h) reg)))
                 (pushnew loc locked :test #'equal)
                 loc)))
          (when (eq op :label)
            (let ((layout (gethash (ssa-node-immediate n) joins)))
              (when fallthrough (record-moves (location-moves places layout)))
              (setf places (copy-seq layout))))
          (dotimes (h count)
            (unless (logbitp h in-mask) (setf (aref places h) nil)))
          (cond
            ((eq op :return)
             ;; The result count can exceed the entire register bank.
             ;; Consume the tail in place before shuffling the prefix.
             (setf inputs (mapcar (lambda (h) (aref places h)) sources)))
            (call
             ;; Direct calls may use argument registers until the jump.
             ;; A packet reservation or runtime helper clobbers them sooner.
             (let* ((direct (and *register-arguments* (member op '(:call :forward-call))))
                    (keep (if (and direct (null (core-function-recovery (graph-core g))))
                              (logand in-mask (if dst (logandc2 next-mask (ash 1 dst)) next-mask))
                              in-mask))
                    (spills (tagged-slots count keep)))
               (record-moves (location-moves places spills))
               (setf inputs (loop for h in sources collect (aref (if direct places spills) h))
                     before (map 'vector (lambda (slot old) (or slot old)) spills places)
                     places spills
                     output (and dst (list :slot dst)))))
            (t
             (setf inputs
                   (loop for h in sources for k from 0 for loc = (aref places h)
                         collect (if (and (member target '(:x64 :s390x :aarch64 :ppc64le)) (= k 1)
                                          (member op '(:add :sub :logand))
                                          (eq (car loc) :imm)
                                          (typep (second loc) '(signed-byte 31)))
                                     loc (pin h))))
             (when dst
               ;; Results commit from scratch after the final guard. A dying
               ;; input can share its register with the new definition.
               (setf output
                     (cond ((eq op :constant) (list :imm (ssa-node-immediate n)))
                           ((eq (car (aref places dst)) :reg) (aref places dst))
                           ((loop for h in sources for loc in inputs
                                  when (and (eq (car loc) :reg) (not (logbitp h next-mask))) return loc))
                           (t
                            ;; All inputs may need to survive a two-register
                            ;; instruction. Keep their register copies until
                            ;; the operation, but spill a live-through source.
                            (when (= (length locked) (length bank)) (setf locked nil))
                            (acquire)))))))
          (unless before (setf before (copy-seq places)))
          (dolist (v (ssa-node-packet-outputs n))
            (let ((h (ssa-value-home v))) (setf (aref places h) (list :slot h))))
          (when (branch-target n)
            (setf edge (location-moves places (gethash (branch-target n) joins))))
          (when dst
            (let ((old (position output places :test #'equal)))
              (when (and old (/= old dst) (eq (car output) :reg))
                (assert (not (logbitp old next-mask)))
                (setf (aref places old) nil)))
            (setf (aref places dst) output))
          (setf fallthrough (not (member op '(:jump :return :return-saved :forward-call :numeric-failure))))
          (push (make-placement :node n :moves (nreverse moves) :before before
                                :inputs inputs :result output :edge edge :inline inline
                                :after (copy-seq places))
                result))))
    (make-register-plan :target target :bank bank :placements (nreverse result) :live-in live)))

#-egcl
(defun verify-register-plan (g plan)
  "Symbolically replay each allocation boundary, including loop backedges.
Start from distinct home tokens. A legal register number alone cannot show
that a reload, move cycle or caller spill preserves the intended value."
  (let* ((steps (register-plan-placements plan))
         (nodes (coerce (graph-nodes g) 'vector))
         (live (solve-liveness g nodes))
         (target (register-plan-target plan))
         (bank (register-plan-bank plan))
         (size (core-function-homes (graph-core g)))
         (last (entry-locations (graph-core g) target bank (aref live 0)))
         (labels (make-hash-table)))
    (assert (subsetp bank (register-bank target)))
    (assert (= (length steps) (length nodes)))
    (dolist (p steps)
      (let ((n (placement-node p)))
        (when (eq (ssa-node-op n) :label)
          (setf (gethash (ssa-node-immediate n) labels) (placement-before p)))))
    (labels
        ((valid (loc)
           (ecase (car loc)
             (:slot (assert (< -1 (second loc) size)))
             (:reg (assert (member (second loc) bank)))
             (:imm (check-type (second loc) (signed-byte 63)))
             (:scratch (assert (null (cdr loc))))))
         (read-loc (state loc)
           (valid loc)
           (if (eq (car loc) :imm) loc
               (or (gethash loc state) (error "Read of undefined location ~S" loc))))
         (token (from h)
           (let ((loc (aref from h)))
             (assert loc)
             (if (eq (car loc) :imm) loc h)))
         (initialize (from)
           (let ((state (make-hash-table :test #'equal)))
             (loop for loc across from for h from 0 when loc do
               (valid loc)
               (unless (eq (car loc) :imm)
                 (assert (not (gethash loc state)))
                 (setf (gethash loc state) h)))
             state))
         (apply-moves (state moves)
           (loop for (dst src) in moves do
             (valid dst)
             (assert (not (eq (car dst) :imm)))
             (setf (gethash dst state) (read-loc state src))))
         (check (from state expected)
           (loop for loc across expected for h from 0 when loc do
             (assert (equal (read-loc state loc) (token from h))))))
      (loop for p in steps for i from 0 for n = (placement-node p)
            for op = (ssa-node-op n) for before = (placement-before p)
            for after = (placement-after p) for out = (ssa-node-output n)
            for dst = (and out (ssa-value-home out))
            for call = (and (clobbers-registers-p op) (not (placement-inline p)))
            do
        (assert (eq n (aref nodes i)))
        (loop for loc across before for h from 0
              do (assert (eq (not (null loc)) (logbitp h (aref live i)))))
        (when last
          (let ((state (initialize last)))
            (apply-moves state (placement-moves p))
            (check last state before)
            (assert (= (length (placement-inputs p)) (length (ssa-node-inputs n))))
            (loop for input in (ssa-node-inputs n) for loc in (placement-inputs p)
                  do (assert (equal (read-loc state loc)
                                    (token last (ssa-value-home input)))))))
        (when (branch-target n)
          (let ((state (initialize before)))
            (apply-moves state (placement-edge p))
            (check before state (gethash (branch-target n) labels))))
        (when call
          (assert (every (lambda (loc) (or (null loc) (eq (car loc) :slot))) after))
          (unless (member op '(:call :forward-call))
            (assert (every (lambda (loc) (eq (car loc) :slot)) (placement-inputs p)))))
        (when dst
          (assert (equal (placement-result p) (aref after dst)))
          (case op
            (:constant (assert (equal (placement-result p) (list :imm (ssa-node-immediate n)))))
            (otherwise (assert (eq (first (placement-result p)) (if call :slot :reg))))))
        (dolist (v (ssa-node-packet-outputs n))
          (let ((h (ssa-value-home v))) (assert (equal (aref after h) (list :slot h)))))
        (initialize after)
        (setf last (unless (member op '(:return :return-saved :forward-call :jump :numeric-failure))
                     (loop for h below size
                           when (and (/= h (or dst -1))
                                     (not (find h (ssa-node-packet-outputs n) :key #'ssa-value-home))
                                     (logbitp h (aref live (1+ i))))
                             do (assert (and (aref before h)
                                             (equal (aref before h) (aref after h))))
                           finally (return after))))))
    plan))
