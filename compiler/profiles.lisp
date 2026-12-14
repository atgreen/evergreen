;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Immutable-by-construction job snapshots. Batches contain integers only.
;;; In particular a callable token is (definition << 32) | revision.
(in-package #:egcl.xc)

(defstruct profile-site heat other bins last-seen)
(defstruct profile-snapshot (epoch 0) (sites (make-hash-table :test #'equal)))

(defun profile-key-less-p (a b)
  (loop for x in a for y in b unless (= x y) return (< x y)))

(defun profile-rows (snapshot)
  "Deterministic replay representation, including last observation epoch."
  (let ((rows nil))
    (maphash (lambda (key site)
               (push (append key (list (profile-site-last-seen site) (profile-site-heat site)
                                       (profile-site-other site))
                             (copy-tree (profile-site-bins site)))
                     rows))
             (profile-snapshot-sites snapshot))
    (sort rows #'profile-key-less-p :key (lambda (row) (subseq row 0 4)))))

(defun check-profile-row (kind heat other bins)
  (check-type heat (unsigned-byte 32))
  (check-type other (unsigned-byte 32))
  (assert (and (<= (length bins) 4)
               (= (length bins) (length (remove-duplicates bins :key #'first)))
               (<= (+ other (loop for bin in bins sum (second bin))) heat)))
  (when (member kind (list egcl.abi::+profile-entry+ egcl.abi::+profile-backedge+))
    (assert (and (zerop other) (null bins))))
  (loop for (token count) in bins for bin in bins do
    (assert (= (length bin) 2))
    (check-type count (integer 1 #xffffffff))
    (cond ((= kind egcl.abi::+profile-call+)
           (check-type token (unsigned-byte 64))
           (assert (and (plusp (ash token -32)) (plusp (ldb (byte 32 0) token)))))
          ((= kind egcl.abi::+profile-trips+) (check-type token (integer 1 4)))
          ((= kind egcl.abi::+profile-branch+) (check-type token (integer 1 2)))
          ((= kind egcl.abi::+profile-layout+) (check-type token (integer 1 #x100000000)))
          ((= kind egcl.abi::+profile-tags+) (check-type token (integer 1 256))))))

(defun merge-profile-epoch (previous batches live-p)
  "Merge drained batches once. LIVE-P accepts an owner definition and revision.
The callback must describe the current unit. A stale target stays in the
denominator until it ages out, so dropping it cannot manufacture dominance."
  (let* ((epoch (1+ (profile-snapshot-epoch previous)))
         (next (make-profile-snapshot :epoch epoch))
         (table (profile-snapshot-sites next)))
    (maphash
     (lambda (key old)
       (when (funcall live-p (first key) (second key))
         (let ((heat (ash (profile-site-heat old) -1)))
           (when (plusp heat)
             (setf (gethash key table)
                   (make-profile-site
                    :last-seen (profile-site-last-seen old) :heat heat
                    :other (ash (profile-site-other old) -1)
                    :bins (loop for (token count) in (profile-site-bins old)
                                when (> count 1) collect (list token (ash count -1)))))))))
     (profile-snapshot-sites previous))
    (dolist (batch batches)
      (destructuring-bind (tag version &rest rows) batch
        (assert (and (eq tag :egcl-profile) (eql version 1)))
        (let ((seen (make-hash-table :test #'equal)))
          (loop for (def rev op kind heat other . bins) in rows
                for key = (list def rev op kind) do
            (check-type def (integer 1 #xffffffff))
            (check-type rev (integer 1 #xffffffff))
            (check-type op (unsigned-byte 32))
            (assert (or (<= egcl.abi::+profile-entry+ kind egcl.abi::+profile-tags+)
                        (= kind egcl.abi::+profile-layout+)
                        (= kind egcl.abi::+profile-trips+)))
            (when (= kind egcl.abi::+profile-entry+) (assert (zerop op)))
            (check-profile-row kind heat other bins)
            (assert (not (gethash key seen)))
            (setf (gethash key seen) t)
            (when (and (plusp heat) (funcall live-p def rev))
              (let ((site (or (gethash key table)
                              (setf (gethash key table) (make-profile-site :heat 0 :other 0)))))
                (setf (profile-site-last-seen site) epoch)
                (incf (profile-site-heat site) heat)
                (incf (profile-site-other site) other)
                (loop for (token count) in bins
                      for bin = (assoc token (profile-site-bins site)) do
                        (if bin (incf (second bin) count)
                            (push (list token count) (profile-site-bins site))))))))))
    ;; Truncate only after summing all batches. Equal counts favor smaller
    ;; tokens so worker completion order cannot change a guard decision.
    (maphash (lambda (key site)
               (declare (ignore key))
               (let ((bins (sort (profile-site-bins site)
                                 (lambda (x y)
                                   (if (= (second x) (second y))
                                       (< (first x) (first y))
                                       (> (second x) (second y)))))))
                 (incf (profile-site-other site) (loop for bin in (nthcdr 4 bins) sum (second bin)))
                 (setf (profile-site-bins site) (subseq bins 0 (min 4 (length bins))))))
             table)
    next))

(defun site-for (snapshot cfg id kind)
  (gethash (list (cfg-definition cfg) (cfg-revision cfg) id kind)
           (profile-snapshot-sites snapshot)))

(defun profile-samples (site)
  (if site (+ (profile-site-other site) (loop for bin in (profile-site-bins site) sum (second bin))) 0))

(defconstant +minimum-profile-samples+ 256)

(defun candidate-tokens (site)
  (let ((samples (profile-samples site)) (bins (and site (profile-site-bins site))))
    (cond ((< samples +minimum-profile-samples+) (values nil :cold))
          ((and bins (>= (* 100 (second (first bins))) (* 95 samples)))
           (values (list (first (first bins))) :monomorphic))
          ((and (second bins)
                (>= (* 100 (+ (second (first bins)) (second (second bins)))) (* 98 samples)))
           (values (list (first (first bins)) (first (second bins))) :bimorphic))
          (t (values nil :diffuse)))))

(defun candidate-cost (tokens ancestry resolve)
  ;; Charge slow path once, then identity guard and two recovery points per
  ;; candidate. Resolve the exact version again before code publication.
  (let ((cost 1))
    (dolist (token tokens)
      (let* ((def (ash token -32)) (rev (ldb (byte 32 0) token))
             (core (funcall resolve def rev)))
        (cond ((null core) (return-from candidate-cost (values nil :stale)))
              ((member def ancestry) (return-from candidate-cost (values nil :recursive)))
              ((> (length (core-function-operations core)) 64)
               (return-from candidate-cost (values nil :oversize))))
        (handler-case (check-t2-support core)
          (t2-decline () (return-from candidate-cost (values nil :unsupported))))
        (incf cost (+ 3 (length (core-function-operations core))))))
    cost))

(defun inline-budget (core)
  (max 16 (floor (length (core-function-operations core)) 4)))

(defun plan-profiled-calls (cfg snapshot resolve &key ancestors)
  "Rank reachable calls by heat and record each decision in stable order.
RESOLVE must return NIL when a weak token is dead or has changed revision."
  (let* ((caller (cfg-core cfg))
         (ancestry (cons (cfg-definition cfg) ancestors))
         (budget (inline-budget caller))
         (sites nil))
    (dolist (b (cfg-blocks cfg))
      (loop for inst in (bb-instructions b) for id = (instruction-id inst)
            when (eq :call (egcl.abi::core-safepoint
                            (instruction-contract inst) (instruction-args inst))) do
              (push (cons id (site-for snapshot cfg id egcl.abi::+profile-call+)) sites)))
    (flet ((heat (entry) (if (cdr entry) (profile-site-heat (cdr entry)) 0)))
      (setf sites (sort sites (lambda (x y)
                               (if (= (heat x) (heat y))
                                   (< (car x) (car y)) (> (heat x) (heat y)))))))
    (loop for (id . site) in sites collect
      (multiple-value-bind (tokens reason) (candidate-tokens site)
        (let ((cost 0))
          (cond ((member id (core-function-notinline caller)) (setf reason :notinline))
                ((> (length ancestry) 4) (setf reason :depth))
                (tokens
                 (multiple-value-bind (charge decline) (candidate-cost tokens ancestry resolve)
                   (cond (decline (setf reason decline))
                         ((> charge budget) (setf reason :budget))
                         (t (setf cost charge) (decf budget charge))))))
          (list :site id :reason reason :targets (when (plusp cost) tokens)
                :samples (profile-samples site)
                :age (and site (- (profile-snapshot-epoch snapshot) (profile-site-last-seen site)))
                :charge cost :remaining budget))))))

(defun apply-profile-weights (cfg snapshot)
  "Record observed edge counts and arithmetic candidates on this job's SSA.
An unobserved edge remains possible even when its sample count is zero."
  (let ((log nil))
    (dolist (block (cfg-blocks cfg))
      (dolist (edge (bb-outgoing block)) (setf (arc-samples edge) nil))
      (loop for inst in (bb-instructions block)
            for id = (instruction-id inst) for op = (instruction-op inst)
            for origin = (and (cfg-origins cfg) (gethash id (cfg-origins cfg)))
            do (setf (instruction-tag-hint inst) nil (instruction-layout-hint inst) nil)
               (cond
                 ((member op '(:branch-nil :branch-eq :branch-real-ge :exit-ge :exit-lt))
                  (let ((site (site-for snapshot cfg id egcl.abi::+profile-branch+)))
                    (when site
                      (let ((taken (or (second (assoc 2 (profile-site-bins site))) 0))
                            (fall (or (second (assoc 1 (profile-site-bins site))) 0)))
                        (dolist (edge (bb-outgoing block))
                          (case (comparison-edge op (arc-kind edge))
                            (:next (setf (arc-samples edge) fall))
                            ((:exit :nil :eq) (setf (arc-samples edge) taken))))
                        (push (list :site id :taken taken :fallthrough fall) log)))))
                 ((eq op :aref)
                  (let ((site (site-for snapshot cfg (or origin id) egcl.abi::+profile-layout+)))
                    (multiple-value-bind (tokens reason) (candidate-tokens site)
                      (when (eq reason :monomorphic)
                        (setf (instruction-layout-hint inst) (1- (first tokens))))
                      (push (list :site id :reason reason :layout
                                  (instruction-layout-hint inst)) log))))
                 ((member op '(:add :sub))
                  (let ((site (site-for snapshot cfg (or origin id) egcl.abi::+profile-tags+)))
                    (multiple-value-bind (tokens reason) (candidate-tokens site)
                      (when tokens
                        (setf (instruction-tag-hint inst)
                              (loop for token in tokens for pair = (1- token)
                                    collect (list (ash pair -4) (logand pair 15)))))
                      (push (list :site id :reason reason :tag-pairs
                                  (instruction-tag-hint inst)) log)))))))
    (sort log #'< :key #'second)))

(defun arithmetic-decisions (cfg analysis)
  ;; Stable site order, independent of map iteration and block layout.
  (let (decisions)
    (dolist (b (cfg-blocks cfg))
      (dolist (inst (bb-instructions b))
        (when (gethash inst (range-analysis-safe analysis))
          (let ((value (gethash inst (range-analysis-constants analysis))))
            (push (list (instruction-id inst) (if value :constant :fixnum) value)
                  decisions)))))
    (sort decisions #'< :key #'first)))

(defun fixnum-dependencies (machine root)
  "Find entry checks sufficient for ROOT to be a fixnum on normal paths.
All incoming values of a phi must qualify, including every backedge."
  (let ((pending (list root)) (seen (make-hash-table)) checks)
    (loop while pending for name = (pop pending)
          for origin = (ssa-name-origin name)
          unless (gethash name seen) do
            (setf (gethash name seen) t)
            (cond
              ((eq origin :entry) (push (ssa-name-variable name) checks))
              ((eq origin :phi)
               (let* ((b (ssa-name-block name)) (i (position name (bb-parameters b))))
                 (dolist (edge (bb-incoming b))
                   (push (nth i (arc-arguments edge)) pending))))
              ((and (instruction-p origin) (eq :copy (instruction-op origin)))
               (push (first (instruction-inputs origin)) pending))
              ((and (instruction-p origin)
                    (let ((op (gethash (instruction-id origin) (machine-function-sites machine))))
                      (and op (eq origin (machine-op-source op))
                           (member (machine-op-opcode op)
                                   '(:literal :logand :add :sub :guard-add :guard-sub))))))
              (t (return-from fixnum-dependencies nil))))
    (values t checks)))

(defvar *hoist-loop-tests* t "Apply entry fixnum proofs to hot signed loop exits.")

(defun hot-loop-tests (machine)
  ;; Select by observed trips. Proofs must still cover all predecessors.
  (let ((tests (make-hash-table)))
    (when *hoist-loop-tests*
      (dolist (region (machine-function-regions machine))
        (dolist (exit (natural-loop-exits region))
          (let* ((block (arc-from exit))
                 (test (car (last (bb-instructions block))))
                 (op (and test (instruction-op test)))
                 ;; Rotation reverses the branch. Counts still describe
                 ;; the original comparison's body and exit edges.
                 (body (find :next (bb-outgoing block)
                             :key (lambda (edge) (comparison-edge op (arc-kind edge))))))
            (when (and (member op '(:exit-ge :exit-lt))
                       (eq :exit (comparison-edge op (arc-kind exit)))
                       body (>= (or (arc-samples body) 0) 256))
              (setf (gethash test tests) t))))))
    tests))

(defun hoist-loop-guards (machine analysis)
  ;; Only ordinary fixed-arity entry dominates all operations here.
  ;; Copies of an entry vector retain its immutable layout and length.
  ;; Always read elements through the current (possibly relocated) owner.
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (arity (core-function-arity core))
         (loops (make-hash-table)) (tests (hot-loop-tests machine)) vectors fixnums candidates)
    (when (or (core-function-minimum core) (core-function-rest-p core)
              (not (machine-function-regions machine)))
      (return-from hoist-loop-guards machine))
    (dolist (region (machine-function-regions machine))
      (dolist (b (natural-loop-blocks region)) (setf (gethash b loops) t)))
    (dolist (b (cfg-blocks cfg))
      (when (gethash b loops)
        (dolist (op (aref (machine-function-blocks machine) (bb-index b)))
          (case (machine-op-opcode op)
            (:guard-aref
             (let* ((owner (copy-source (first (machine-op-inputs op))))
                    (home (ssa-name-variable owner))
                    (bounds (second (gethash (machine-op-source op)
                                             (range-analysis-inputs analysis)))))
               (when (and (= (machine-op-immediate op) egcl.abi::+simple-vector-layout+)
                          (eq (ssa-name-origin owner) :entry) (< home arity)
                          bounds (<= 0 (car bounds) (cdr bounds) #x3ffffffe))
                 (let ((prior (assoc home vectors)) (size (1+ (cdr bounds))))
                   (if prior (setf (cdr prior) (max size (cdr prior)))
                       (push (cons home size) vectors)))
                 (setf (machine-op-opcode op) :vector-read))))
            (:template
             (when (and (gethash (machine-op-source op) tests)
                        (equal (machine-op-clobbers op) '(:flags)))
               (push op candidates)))
            ((:guard-add :guard-sub) (push op candidates))))))
    (dolist (op candidates)
      (loop for input in (machine-op-inputs op) for bit from 0 do
        (multiple-value-bind (proved requirements) (fixnum-dependencies machine input)
          (when (and proved (every (lambda (i) (and (< i arity) (not (assoc i vectors))))
                                   requirements))
            (dolist (i requirements) (pushnew i fixnums))
            (setf (machine-op-fixnum-mask op)
                  (logior (ash 1 bit) (machine-op-fixnum-mask op)))))))
    (setf (machine-function-entry-checks machine)
          (sort (append (mapcar #'list fixnums) vectors) #'< :key #'car))
    machine))

(defun mostly-long-loops-p (snapshot cfg test)
  ;; Branch samples are weighted by iterations. Require independent
  ;; evidence that a majority of completed invocations also ran long.
  (let* ((site (site-for snapshot cfg (instruction-id test) egcl.abi::+profile-trips+))
         (long (and site (second (assoc 4 (profile-site-bins site))))))
    (and long (= (profile-site-last-seen site) (profile-snapshot-epoch snapshot))
         (> (* 2 long) (profile-samples site)))))

(defun grouping-policy (snapshot target)
  ;; Charge every extra Core operation, including the new test and label.
  ;; Keep these experimental budgets local to a single compilation.
  (let ((budget (ecase target (:x64 50) (:arm64 38) (:s390x 50))))
    (lambda (cfg test body cost)
      (let* ((site (site-for snapshot cfg (instruction-id test) egcl.abi::+profile-branch+))
             (samples (profile-samples site))
             (trips (and site (second (assoc 1 (profile-site-bins site))))))
        (when (and trips (>= samples 1024) (<= cost budget)
                   (= (profile-site-last-seen site) (profile-snapshot-epoch snapshot))
                   (>= trips (* 16 (max 1 (- samples trips))))
                   (mostly-long-loops-p snapshot cfg test)
                   ;; A side exit also ends a trip sequence. Require
                   ;; evidence that each such branch usually falls through.
                   (loop for (id op) in body always
                     (or (not (eq op :branch-eq))
                         (let* ((edge (site-for snapshot cfg id egcl.abi::+profile-branch+))
                                (n (profile-samples edge))
                                (fall (and edge (second (assoc 1 (profile-site-bins edge))))))
                           (and fall (>= n 256) (>= (* 100 fall) (* 99 n))
                                (= (profile-site-last-seen edge)
                                   (profile-snapshot-epoch snapshot)))))))
          (decf budget cost)
          t)))))

(defun build-profiled-machine (core definition revision snapshot &key (target egcl.abi::*machine-target*)
                                                                  rotate group (hoist t) (speculate t))
  "Apply site feedback before selection so allocation sees weighted edges
and recovery uses for precisely the arithmetic guards we actually emit."
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core definition revision :rotate rotate
                          :group (and group (grouping-policy snapshot target)))
    (let* ((weights (apply-profile-weights cfg snapshot))
           (machine (select-machine-function cfg regions analysis target (and speculate :profile))))
      (when hoist (hoist-loop-guards machine analysis))
      (values (attach-assignment (attach-liveness machine) (register-bank target))
              weights analysis))))

(defun selected-guards (machine)
  (sort (loop for block across (machine-function-blocks machine) append
          (loop for op in block
                when (guarded-operation-p op)
                  collect (list (instruction-id (machine-op-source op)) (machine-op-opcode op))))
        #'< :key #'first))

(defun inline-body-p (core)
  (let ((ops (core-function-operations core)))
    (and (not (core-function-minimum core)) (not (core-function-rest-p core))
         (<= 0 (core-function-arity core) (min 6 (core-function-homes core)))
         (plusp (core-function-homes core))
         (eq :return (second (car (last ops))))
         (every (lambda (form) (inline-operation-p (second form))) ops))))

(defun profiled-inline-path (cfg snapshot resolve)
  ;; Inline descriptors currently encode revision one. Keep a single
  ;; growth budget across the chain, including guards and recovery.
  (let ((remaining (inline-budget (cfg-core cfg))) (words 0) path)
    (unless (and (= 1 (cfg-revision cfg)) (inline-body-p (cfg-core cfg)))
      (return-from profiled-inline-path nil))
    (loop for core = (cfg-core cfg) for def = (cfg-definition cfg) do
      (incf words (inline-frame-words core))
      (push (list def core nil) path)
      (let ((next nil))
        (dolist (row (plan-profiled-calls cfg snapshot resolve :ancestors (mapcar #'first (cdr path))))
          (let* ((token (first (getf row :targets)))
                 (id (getf row :site))
                 (form (assoc id (core-function-operations core))))
            (when (and token (eq :monomorphic (getf row :reason))
                       (= 1 (ldb (byte 32 0) token)) (<= (getf row :charge) remaining)
                       (member (second form) '(:call :save-call)))
              (let* ((child (ash token -32)) (callee (funcall resolve child 1)))
                (when (and (< (length path) 16) callee (inline-body-p callee)
                           (= (length (cddddr form)) (core-function-arity callee))
                           (<= (+ words (inline-frame-words callee)) egcl.abi::+home-limit+))
                  (decf remaining (getf row :charge))
                  (setf (third (first path)) id
                        next (build-pruned-ssa callee child 1))
                  (return))))))
        (unless next (return (when (cdr path) (nreverse path))))
        (setf cfg next)))))

(defun inline-operand-snapshot (snapshot definition sites)
  ;; Cloning renumbers operations. Look up each operand observation
  ;; in the original innermost frame, never by the new caller-local ID.
  (let ((view (make-profile-snapshot :epoch (profile-snapshot-epoch snapshot))))
    (maphash
     (lambda (id frames)
       (let* ((frame (car (last frames)))
              (op (instruction-op (inline-frame-instruction frame))))
         (flet ((transfer (kind)
                  (let* ((key (list (inline-frame-definition frame) 1 (inline-frame-site frame) kind))
                         (site (gethash key (profile-snapshot-sites snapshot))))
                    (when site
                      (setf (gethash (list definition 1 id kind) (profile-snapshot-sites view))
                            site)))))
           (case op
             ((:branch-eq :branch-nil) (transfer egcl.abi::+profile-branch+))
             ((:exit-ge :exit-lt)
              (transfer egcl.abi::+profile-branch+)
              (transfer egcl.abi::+profile-trips+))
             (:aref (transfer egcl.abi::+profile-layout+))
             ((:add :sub) (transfer egcl.abi::+profile-tags+))))))
     sites)
    view))

(defun profiled-inline-job (cfg snapshot resolve &key (target egcl.abi::*machine-target*))
  (let ((path (profiled-inline-path cfg snapshot resolve))
        (def (cfg-definition cfg)))
    (when path
      ;; Two-operand targets keep loop-carried values in place.
      (let* ((*prefer-ties* (member target '(:x64 :s390x)))
             (job (prepare-inline-job
                   path target (register-bank target)
                   (lambda (core sites)
                     (build-profiled-machine core def 1 (inline-operand-snapshot snapshot def sites)
                                             :target target
                                             :rotate (member target '(:x64 :s390x))
                                             :group (member target '(:x64 :s390x))
                                             :hoist (member target '(:x64 :s390x))))))
             (machine (inline-job-machine job))
             (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
             (total (+ homes (assignment-spill-count (machine-function-assignment machine)))))
        (when (<= total (ecase target (:arm64 32) ((:x64 :s390x) egcl.abi::+home-limit+)))
          job)))))

(defun compile-hot-entry (core definition revision batch resolve)
  "Compile retained Core on a heat request from the bootstrap window."
  (handler-case
      (let* ((egcl.abi::*profile-t1* nil)
             (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) resolve)))
        (assert (eq core (funcall resolve definition revision)))
        (let* ((cfg (build-pruned-ssa core definition revision))
               (job (profiled-inline-job cfg snapshot resolve)))
          (if job
              (values (emit-inline-job job) :inline)
              ;; Keep loop-carried values in place across x86 two-address updates.
              (let* ((*prefer-ties* t)
                     (machine (build-profiled-machine core definition revision snapshot
                                                      :group t :rotate :groups)))
                (values (emit-assigned-for machine)
                        (if (cfg-origins (machine-function-cfg machine)) :grouped :assigned))))))
    (t2-decline (c) (values nil (decline-operation c)))))

(defun profile-decisions (cores batch)
  "The host retains this exact unit while native execution collects a batch."
  (labels ((resolve (def rev)
             (and (= rev 1) (<= 1 def (length cores)) (aref cores (1- def)))))
    (let ((snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) #'resolve)))
      (loop for core across cores for def from 1
            collect
            (handler-case
                ;; The general builder checks each operation while decoding
                ;; Core. Preview-only eligibility would exclude valid bodies.
                (multiple-value-bind (machine weights analysis)
                    (build-profiled-machine core def 1 snapshot :group t :rotate :groups)
                  (let* ((cfg (machine-function-cfg machine))
                         (groups (count :full-group (core-function-operations (cfg-core cfg))
                                        :key #'second))
                         (job (profiled-inline-job cfg snapshot #'resolve)))
                    (list :definition def :revision 1 :epoch (profile-snapshot-epoch snapshot)
                          :weights weights :guards (selected-guards machine)
                          :arithmetic (arithmetic-decisions cfg analysis)
                          :entry-checks (machine-function-entry-checks machine)
                          :grouped-loops groups
                          :grouped-bytes (when (plusp groups) (length (emit-assigned-for machine)))
                          :inline-path (when job (mapcar #'first (inline-job-path job)))
                          :inline-bytes (when job (length (emit-inline-job job)))
                          :calls (plan-profiled-calls cfg snapshot #'resolve))))
              (t2-decline (c)
                (list :definition def :revision 1 :declined (decline-operation c)
                      :site (decline-site c))))))))

(defvar *direct-self-calls* t "Allow checked direct recursion in the profile driver.")

(defun profiled-self-sites (machine snapshot)
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (token (logior (ash (cfg-definition cfg) 32) (cfg-revision cfg))))
    (loop for (id op dst slot) in (core-function-operations core)
          when (and (eq op :call) dst (= (1+ slot) (cfg-definition cfg))
                    (not (member id (core-function-notinline core)))
                    (equal (list token)
                           (candidate-tokens (site-for snapshot cfg id egcl.abi::+profile-call+))))
            collect id)))

(defvar *profile-controls* nil)

(defun serve-hot-entries (cores out speculate)
  ;; The owner only requests bodies from this retained unit. No inline
  ;; assumptions about peers are valid without publication dependencies.
  (dotimes (i 4) (write-byte (ldb (byte 8 (* 8 i)) +minimum-profile-samples+) out))
  (finish-output out)
  (let ((egcl.abi::*profile-t1* nil) (*read-eval* nil) (*prefer-ties* t))
    (flet ((resolve (def rev)
             (and (= rev 1) (<= 1 def (length cores)) (aref cores (1- def)))))
      (loop for request = (read *standard-input* nil) while request do
        (destructuring-bind (id batch &optional defaults) request
          (let* ((snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) #'resolve))
                 (bytes (handler-case
                            ;; Only the driver can name switches. Both requests
                            ;; build fresh machines from the same retained Core.
                            (progv *profile-controls*
                                (make-list (length *profile-controls*) :initial-element defaults)
                              (let ((machine (build-profiled-machine (resolve id 1) id 1 snapshot
                                                                     :speculate speculate)))
                                (if (and speculate *direct-self-calls*
                                         (eq (machine-function-target machine) :x64))
                                    (emit-assigned-x64 machine :self-sites
                                                       (profiled-self-sites machine snapshot))
                                    (emit-assigned-for machine))))
                          (t2-decline () nil))))
            (dotimes (i 4) (write-byte (ldb (byte 8 (* 8 i)) (length bytes)) out))
            (when bytes (write-sequence bytes out))
            (finish-output out)))))))

(defun receive-profile (cores)
  ;; The trusted bootstrap adapter sends numeric data only after receiving
  ;; EOF on the object pipe. Never evaluate a second copy of the source.
  (let ((egcl.abi::*profile-t1* nil) (*read-eval* nil) (*print-length* nil) (*print-level* nil)
        (*print-pretty* nil) (*print-circle* nil))
    (let ((batch (read *standard-input* nil nil)))
      (when batch
        (format *error-output* "~S~%" (cons :egcl-decisions (profile-decisions cores batch))))))
  (host-exit 0))
