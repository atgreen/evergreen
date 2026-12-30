;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The target-neutral half of the assigned-graph bridges. Load after
;;; assign.lisp and before any assigned-<port>.lisp. Each port describes
;;; its registers and primitive emitters in a T2-TARGET. The moves,
;;; frame exits and phase protocol below are written once over it.
;;; Template operations still see canonical homes. Values stay in
;;; registers only across selected operations and the moves between them.
(in-package #:egcl.xc)

;;; A port's register roles and primitive emitters. C is the body code.
;;;   WORK                     the reserved working register (RAX, R2, X0, r3)
;;;   SCRATCH                  the parallel-copy cycle and index scratch
;;;                            (R11, R8, X9, r12)
;;;   OPERAND                  a register outside the bank for a second
;;;                            operand loaded from a slot (X16, r14)
;;;   LOAD-TAGGED (c r n)      load the tagged fixnum N
;;;   COPY (c dst src)         register to register
;;;   RESIZE (c words minimum) size the frame for WORDS homes, keeping a
;;;                            ranged frame's raw count
;;;   EXIT (c homes entry id)  count the deopt, name HOMES in WORK, enter T1
;;;   BRANCH (c label)         unconditional branch
;;;   TEST-FIXNUM (c r fail)   branch to FAIL unless R holds a fixnum
;;;   CHECK-LENGTH (c n fail)  branch to FAIL unless WORK holds a simple
;;;                            vector of at least N elements
;;;   COMPARE (c phase a b)    :distance or :compare of two registers
;;;   COMPARE-IMMEDIATE (c a n) :compare of A with the tagged fixnum N, which
;;;                            IMMEDIATE-OPERAND-P accepted
;;;   LEAF, SINGLE             the port's leaf and unboxed-single encoders,
;;;                            which take this T2-TARGET first
;;;   SINGLE-LOAD (c freg)     load FREG from the single whose bits are in
;;;                            OPERAND's low word (ENCODE-RISC-SINGLE)
;;;   SINGLE-ARITHMETIC (c op r a b failure number)
;;;                            R = A op B, its bits in OPERAND's low word;
;;;                            branch to NUMBER unless R is a NaN
;;;   NUMERIC (e id c load store failure)
;;;                            encode a fixnum :ADD or :SUB leaf with a
;;;                            helper for a miss, returning its stub
;;;   NUMERIC-STUB (e c load store stub)
;;;                            that stub's cold path, before ASSIGNED-STUBS
;;;   ARITHMETIC (c op r a b), ARITHMETIC-IMMEDIATE (c op r a imm) and
;;;   VECTOR-READ (c owner index result) serve ENCODE-REGISTER-OPERATION.
;;; A port that encodes a phase itself (x64 everything past the moves
;;; and exits, s390x its comparisons) leaves the matching fields NIL.
;;;   EMIT (machine &rest keys) the port's EMIT-ASSIGNED-<port>
;;;   OSR-PROLOGUE (c homes depth)
;;;                            load the frame extent and packet depth at an
;;;                            OSR entry stub (osr.lisp)
;;;   OSR-ZERO (c spills)      a register holding zero for fresh spills
;;;   LINKED (core definition revision observations)
;;;                            the resident COMPILE-LINKED-T2 of a linked
;;;                            body, or NIL to leave it in T1
(defstruct t2-target
  target work scratch operand load-tagged copy resize exit branch test-fixnum
  check-length compare compare-immediate leaf single single-load single-arithmetic
  numeric numeric-stub arithmetic arithmetic-immediate vector-read
  emit osr-prologue osr-zero linked)

(defvar *t2-targets* nil)

(defun register-t2-target (target)
  (setf *t2-targets* (cons target (remove (t2-target-target target) *t2-targets*
                                          :key #'t2-target-target)))
  target)

(defun t2-target (target)
  (or (find target *t2-targets* :key #'t2-target-target)
      (error "No assigned T2 bridge for ~S" target)))

(defun assigned-register (target loc)
  (case (first loc) (:reg (second loc)) (:scratch (t2-target-scratch target))))

(defun assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun assigned-move (target c homes load store dst src)
  ;; SCRATCH may be holding the saved side of a parallel copy cycle.
  ;; Use the separately reserved WORK for a memory-to-memory copy.
  (unless (equal dst src)
    (let ((d (assigned-register target dst)) (s (assigned-register target src))
          (work (t2-target-work target)))
      (cond ((eq (first src) :immediate)
             (let ((r (or d work)))
               ;; Immediate sources are mathematical; add the tag here.
               (funcall (t2-target-load-tagged target) c r (second src))
               (unless d (funcall store (assigned-slot dst homes) r))))
            ((and d s) (funcall (t2-target-copy target) c d s))
            (d (funcall load d (assigned-slot src homes)))
            (t (unless s (funcall load work (assigned-slot src homes)))
               (funcall store (assigned-slot dst homes) (or s work)))))))

(defun assigned-moves (target c homes load store pairs)
  (loop for (dst src) in pairs do (assigned-move target c homes load store dst src)))

(defun assigned-frame-exit (target c homes minimum id phase &rest options)
  ;; OPTIONS reach the port's RESIZE and EXIT unchanged.
  (incf *frame-exits*)
  (apply (t2-target-resize target) c homes minimum options)
  (apply (t2-target-exit target) c homes
         (ecase phase
           (:before egcl.abi::+exit-before+)
           (:after-call egcl.abi::+exit-after-call+)
           (:after-poll egcl.abi::+exit-after-poll+))
         id options))

(defun restore-assigned-homes (target c core recipe load store)
  (let ((homes (core-function-homes core)))
    (assigned-moves target c homes load store
                    (parallel-moves (loop for (home loc) in (frame-recipe-sources recipe)
                                          collect (list (list :slot home) loc))))))

(defun assigned-recipe-exit (target c core recipe id phase load store)
  (restore-assigned-homes target c core recipe load store)
  (assigned-frame-exit target c (core-function-homes core) (core-function-minimum core) id phase))

(defun encode-register-operation (target machine op c load store)
  ;; Three-operand machines. Pruning keeps a dead site for recovery but
  ;; removes its operands.
  (when (eq (machine-op-opcode op) :dead)
    (return-from encode-register-operation))
  (let* ((plan (machine-function-assignment machine))
         (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ point 2)))
         (inputs (loop for name in (machine-op-inputs op)
                       collect (assigned-location plan name point)))
         (lhs (first inputs)) (rhs (second inputs))
         (code (machine-op-opcode op)) (imm (machine-op-immediate op))
         (work (t2-target-work target)) (operand (t2-target-operand target))
         ;; Three-operand forms read both inputs before writing the result,
         ;; so the result may share a register with either dying input.
         (result (if (assigned-register target dst) dst (list :reg work)))
         (r (assigned-register target result)))
    (flet ((move (to from) (assigned-move target c homes load store to from))
           (direct (loc default)
             (or (and *direct-operands* (assigned-register target loc)) default)))
      (when (eq (first dst) :immediate)
        (assert (and (eq code :literal) (= imm (second dst))))
        (return-from encode-register-operation))
      (when (eq code :vector-read)
        (let ((owner (direct lhs work))
              (index (direct rhs (t2-target-scratch target)))
              (out (direct dst work)))
          (move (list :reg owner) lhs)
          (move (list :reg index) rhs)
          (funcall (t2-target-vector-read target) c owner index out)
          (return-from encode-register-operation (move dst (list :reg out)))))
      (when (eq code :copy)
        (return-from encode-register-operation (move dst lhs)))
      (if (eq code :literal)
          (funcall (t2-target-load-tagged target) c r imm)
          (let ((left (or (assigned-register target lhs)
                          (progn (move (list :reg work) lhs) work))))
            (assert (null (machine-op-tie op)))
            (cond (imm (funcall (t2-target-arithmetic-immediate target) c code r left imm))
                  ((assigned-register target rhs)
                   (funcall (t2-target-arithmetic target) c code r left
                            (assigned-register target rhs)))
                  (t
                   (funcall load operand (assigned-slot rhs homes))
                   (funcall (t2-target-arithmetic target) c code r left operand)))))
      (move dst result))))

;;; One assigned body in progress. ENTRY-MISS (c), when present, runs
;;; before a failed entry check leaves the frame. MOVE (c homes load
;;; store dst src) encodes each of EMISSION-MOVES. NUMERIC-STUBS are the
;;; stubs NUMERIC returned, newest first.
(defstruct emission
  target machine plan schedule checks exits recipe force-exit inline-encoder osr-entries
  ops frame-words entry-miss move numeric-stubs)

(defun begin-assigned-emission (target machine &key force-exit inline-encoder osr-entries
                                                    frame-limit entry-miss inline-jumps
                                                    frame-words operations move)
  "Verify MACHINE's assignment and schedule its moves. FRAME-WORDS (homes
plan) sizes the frame for the homes and spills, which FRAME-LIMIT bounds.
OPERATIONS replace the Core's, and MOVE replaces ASSIGNED-MOVE."
  (assert (eq (t2-target-target target) (machine-function-target machine)))
  (assert (<= (count-if #'identity (list force-exit inline-encoder)) 1))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         (frame-words (let ((words (if frame-words
                                       (funcall frame-words (core-function-homes core) plan)
                                       (+ (core-function-homes core)
                                          (assignment-spill-count plan)))))
                        ;; The T1 frame can fit even when T2 needs too many spills.
                        (when (and frame-limit (> words egcl.abi::+home-limit+))
                          (error 't2-decline :name (core-function-name core)
                                             :site words :operation :frame-limit))
                        words))
         (schedule (schedule-assignment machine :inline-jumps inline-jumps))
         (checks (machine-function-entry-checks machine))
         (exits (make-hash-table))
         (recipe (when force-exit
                   (or (gethash force-exit (assignment-recipes plan))
                       (error "Unknown assigned exit ~S" force-exit))))
         (ops (loop for form in (or operations (core-function-operations core))
                    for target = (gethash (first form) (move-schedule-targets schedule))
                    collect (if target (retarget-branch form target) form))))
    (when (or checks (cfg-origins cfg))
      (assert (not (or osr-entries force-exit))))
    ;; Inline misses reconstruct logical frames directly for each copy.
    (when (and (cfg-origins cfg) (not inline-encoder))
      (maphash (lambda (id op)
                 (let ((source (gethash id (cfg-origins cfg))))
                   (when (and source (guarded-operation-p op))
                     (setf (gethash source exits) (gensym)))))
               (machine-function-sites machine)))
    (when (and recipe (eq (fourth force-exit) :before)
               (not (gethash (third force-exit) (machine-function-sites machine))))
      (error "Pre-commit exit needs selected arithmetic"))
    (make-emission :target target :machine machine :plan plan :schedule schedule
                   :checks checks :exits exits :recipe recipe :force-exit force-exit
                   :inline-encoder inline-encoder :osr-entries osr-entries
                   :ops ops :frame-words frame-words :entry-miss entry-miss
                   :move (or move (lambda (c homes load store dst src)
                                    (assigned-move target c homes load store dst src))))))

(defun emission-core (e) (cfg-core (machine-function-cfg (emission-machine e))))

(defun emission-moves (e c load store pairs)
  (let ((homes (core-function-homes (emission-core e))))
    (loop for (dst src) in pairs do (funcall (emission-move e) c homes load store dst src))))

(defun emission-frame-exit (e c id phase)
  (let ((core (emission-core e)))
    (assigned-frame-exit (emission-target e) c (core-function-homes core)
                         (core-function-minimum core) id phase)))

(defun assigned-guard-exit (e c recipe id load store &optional miss resume restored)
  ;; The tail of a failed guard. MISS (c) runs once the homes hold T1's
  ;; values. RESUME (id . recipe), when no other guard shares this exit,
  ;; replaces the PC and recipe it resumes at. RESTORED (c recipe) runs
  ;; between the restore and the shared label.
  (let* ((target (emission-target e)) (core (emission-core e))
         (exits (emission-exits e)) (inline-encoder (emission-inline-encoder e))
         (origins (cfg-origins (machine-function-cfg (emission-machine e))))
         (source (and origins (gethash id origins))))
    (cond (inline-encoder (funcall inline-encoder :exit id c load store))
          (source
           ;; Restore this copy's locations before entering the
           ;; original operation's single verified frame exit.
           (restore-assigned-homes target c core recipe load store)
           (funcall (t2-target-branch target) c (gethash source exits)))
          (t
           (let* ((shared (gethash id exits))
                  (resume (and (not shared) resume))
                  (recipe (if resume (cdr resume) recipe)))
             (restore-assigned-homes target c core recipe load store)
             (when restored (funcall restored c recipe))
             (when shared (egcl.abi::mark-label c shared))
             (when miss (funcall miss c))
             (emission-frame-exit e c (if resume (car resume) id) :before))))))

(defun assigned-entry-checks (e c id load &optional (checks (emission-checks e)) check
                                                (miss (emission-entry-miss e)))
  ;; The first :before PC owns this exit. All arguments still occupy
  ;; their canonical homes and the body has performed no effects.
  ;; CHECK (c check fail), given, tests one of CHECKS with its home in WORK.
  (let* ((target (emission-target e)) (work (t2-target-work target))
         (inline-encoder (emission-inline-encoder e))
         (fail (gensym)) (pass (gensym)))
    (loop for entry in checks for (home . length) = entry do
      (funcall load work home)
      (cond (check (funcall check c entry fail))
            (length (funcall (t2-target-check-length target) c length fail))
            (t (funcall (t2-target-test-fixnum target) c work fail))))
    (funcall (t2-target-branch target) c pass)
    (egcl.abi::mark-label c fail)
    (if inline-encoder
        (funcall inline-encoder :entry id c load nil)
        (progn
          (when miss (funcall miss c))
          (assigned-frame-exit target c (core-function-homes (emission-core e)) nil id :before)))
    (egcl.abi::mark-label c pass)))

(defun assigned-before-exits (e id c load store)
  ;; Entry checks at the first operation, then a cloned guard's shared exit.
  (let ((target (emission-target e)) (machine (emission-machine e)))
    (when (and (emission-checks e) (= id (caar (emission-ops e))))
      (assigned-entry-checks e c id load)
      (emission-moves e c load store (move-schedule-entry (emission-schedule e))))
    (let ((exit (gethash id (emission-exits e)))
          (op (gethash id (machine-function-sites machine))))
      ;; A stronger scalar proof can remove the last guard.
      (when (and exit (not (and op (guarded-operation-p op))))
        (let ((skip (gensym)))
          (funcall (t2-target-branch target) c skip)
          (egcl.abi::mark-label c exit)
          (emission-frame-exit e c id :before)
          (egcl.abi::mark-label c skip))))))

(defun assigned-stubs (e c load store &optional (osr-load load) (osr-store store))
  ;; The cold tail shared by every port, after the port's own stubs.
  (let ((inline-encoder (emission-inline-encoder e)) (osr-entries (emission-osr-entries e)))
    (when inline-encoder (funcall inline-encoder :stubs nil c load store))
    (when osr-entries (funcall osr-entries c osr-load osr-store))
    (loop for (label pairs target) in (move-schedule-stubs (emission-schedule e)) do
      (egcl.abi::mark-label c label)
      (emission-moves e c load store pairs)
      (funcall (t2-target-branch (emission-target e)) c target))))

(defun assigned-phase (e phase id c load store bad-number)
  ;; The shuffle phases that every port encodes the same way.
  (let* ((target (emission-target e)) (machine (emission-machine e))
         (plan (emission-plan e)) (schedule (emission-schedule e))
         (homes (core-function-homes (emission-core e))))
    (flet ((moves (pairs) (emission-moves e c load store pairs)))
      (ecase phase
        (:leaf
         (funcall (t2-target-leaf target) target (gethash id (move-schedule-leaves schedule))
                  bad-number c homes load store))
        (:single
         (let ((choice (and (assignment-singles plan) (gethash id (assignment-singles plan)))))
           (when choice
             (funcall (t2-target-single target) target machine choice c homes load store
                      bad-number))))
        (:inline-guard (funcall (emission-inline-encoder e) :guard id c load store) t)
        ((:prefix :result)
         (let ((fixed (gethash id (assignment-fixed plan))))
           (when fixed
             (moves (if (eq phase :prefix) (fixed-transfer-prefix fixed)
                        (list (fixed-transfer-result fixed))))
             t)))
        (:landing nil)
        (:entry (unless (emission-checks e) (moves (move-schedule-entry schedule))))
        (:before
         (assigned-before-exits e id c load store)
         (moves (gethash id (move-schedule-before schedule))))
        ((:distance :compare)
         (let ((test (gethash id (move-schedule-comparisons schedule))))
           (when test
             (let* ((left (assigned-comparison-left test))
                    (right (assigned-comparison-right test))
                    (a (or (assigned-register target left) (t2-target-scratch target)))
                    (b (or (and (eq phase :compare) (assigned-register target right))
                           (t2-target-work target)))
                    ;; A literal fixnum needs neither a register nor a tag test.
                    (literal (and (eq (first right) :immediate) (eq phase :compare)
                                  (t2-target-compare-immediate target))))
               (moves (list (list (list :reg a) left)))
               (unless literal (moves (list (list (list :reg b) right))))
               (when bad-number
                 (loop for r in (if literal (list a) (list a b)) for bit from 0
                       unless (logbitp bit (assigned-comparison-fixnum-mask test))
                         do (funcall (t2-target-test-fixnum target) c r bad-number)))
               (if literal
                   (funcall literal c a (ash (second right) 1))
                   (funcall (t2-target-compare target) c phase a b)))
             t)))
        (:save-poll
         ;; Only register-to-slot stores before the helper call.
         (moves (gethash id (move-schedule-poll-saves schedule))))
        (:after-poll
         (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
               do (assigned-move target c homes load store reg slot)))
        (:after (moves (gethash id (move-schedule-after schedule))))
        (:numeric
         (push (funcall (t2-target-numeric target) e id c load store bad-number)
               (emission-numeric-stubs e)))
        (:stubs
         (dolist (stub (emission-numeric-stubs e))
           (funcall (t2-target-numeric-stub target) e c load store stub))
         (assigned-stubs e c load store))))))

(defun assigned-forced-exit (e phase id c load store)
  "Leave through E's forced exit if PHASE of ID is its snapshot, and
return true."
  (let ((recipe (emission-recipe e)) (force-exit (emission-force-exit e)))
    (when (and recipe (eql id (third force-exit))
               (eq phase (if (eq (fourth force-exit) :before) :before :after)))
      ;; Before snapshots follow input splits. After snapshots precede
      ;; normal edge moves and follow result publication.
      (when (eq phase :before)
        (emission-moves e c load store (gethash id (move-schedule-before (emission-schedule e)))))
      (assigned-recipe-exit (emission-target e) c (emission-core e) recipe id (fourth force-exit)
                            load store)
      t)))

(defun emit-assigned (e encode &optional phases)
  "Emit E's body. ENCODE (op c load store) encodes each selected
operation. PHASES (phase id c load store bad-number) encodes the port's
own shuffle phases and returns :COMMON for the rest."
  (let* ((machine (emission-machine e)) (cfg (machine-function-cfg machine))
         (core (cfg-core cfg)) (schedule (emission-schedule e)))
    (flet ((shuffle (phase id c load store &optional bad-number)
             (when (assigned-forced-exit e phase id c load store)
               (return-from shuffle t))
             (let ((result (if phases
                               (funcall phases phase id c load store bad-number)
                               :common)))
               (if (eq result :common)
                   (assigned-phase e phase id c load store bad-number)
                   result))))
      (egcl.abi::emit-baseline
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       (emission-frame-words e) (emission-ops e)
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) encode nil #'shuffle (move-schedule-leaves schedule)))))

;;; The automatic tier's entry compiler (application.rs COMPILER-SLOT).
#+egcl
(defun compile-linked-t2 (definition revision observations)
  (let ((core (linked-core definition revision))
        (linked (t2-target-linked (t2-target egcl.abi::*machine-target*))))
    (when (and core linked)
      (let ((code (funcall linked core definition revision observations)))
        (and code (coerce code 'simple-vector))))))

#+egcl
(defun emit-keeping-stack-rest (core definition revision emit)
  "EMIT (core stack-rest-site) with CORE's stack rest list, unless that
body can exit to T1; otherwise EMIT the heap-rest Core."
  ;; An exit shrinks the frame to T1's size. Never publish a body that
  ;; might leave live pointers into the discarded rest area.
  (let ((site (core-function-stack-rest-site core)))
    (or (and site
             (let* ((*frame-exits* 0) (code (funcall emit core site)))
               (and (zerop *frame-exits*) code)))
        (funcall emit (if site (linked-core definition revision) core) nil))))
