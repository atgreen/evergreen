;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Natural loops in the general T2 graph.
(in-package #:egcl.xc)

(defstruct natural-loop header preheader backedges blocks exits parent)

(defun loop-backedges (header)
  (loop for edge in (bb-incoming header)
        when (dominates-block-p header (arc-from edge)) collect edge))

(defun dedicated-preheader (entries)
  (when (and entries (null (rest entries)))
    (let ((pred (arc-from (first entries))))
      (unless (rest (bb-outgoing pred)) pred))))

(defun normalize-loop-entries (cfg)
  ;; Split before phi placement. Outside definitions merge in the new
  ;; block while the header retains exactly the loop-carried merge.
  ;; Preserve edge identity and kind at each original branch site.
  (let (changed)
    (dolist (header (cfg-blocks cfg))
      (let ((backs (loop-backedges header)))
        (when backs
          (let ((entries (remove-if (lambda (e) (dominates-block-p header (arc-from e)))
                                    (bb-incoming header))))
            (assert entries)
            (unless (dedicated-preheader entries)
              (let ((pre (make-basic-block :incoming entries :canonical (bb-canonical header))))
                (dolist (e entries) (setf (arc-to e) pre))
                (setf (bb-incoming header) backs changed t)
                (connect-blocks pre header :next)))))))
    (when changed
      (setf (cfg-blocks cfg) (reachable-blocks (cfg-entry cfg)))
      (compute-dominance cfg)))
  cfg)

(defun collect-natural-loop (header backs)
  ;; Walk backwards from every latch, stopping at the common header.
  ;; Mark on enqueue so even a self-edge cannot pull in the preheader.
  (let ((seen (make-hash-table)) (blocks (list header)) work exits)
    (setf (gethash header seen) t)
    (flet ((enqueue (edge)
             (let ((b (arc-from edge)))
               (unless (gethash b seen)
                 (assert (dominates-block-p header b))
                 (setf (gethash b seen) t)
                 (push b work)
                 (push b blocks)))))
      (mapc #'enqueue backs)
      (loop while work do (mapc #'enqueue (bb-incoming (pop work)))))
    (setf blocks (sort blocks #'< :key #'bb-index))
    (dolist (b blocks)
      (dolist (edge (bb-outgoing b))
        (unless (gethash (arc-to edge) seen) (push edge exits))))
    (make-natural-loop
     :header header :blocks blocks :backedges backs :exits (nreverse exits)
     :preheader (dedicated-preheader
                 (remove-if (lambda (e) (gethash (arc-from e) seen))
                            (bb-incoming header))))))

(defun discover-loops (cfg)
  ;; Outer headers dominate inner ones and hence precede them in RPO.
  (let ((innermost (make-hash-table)))
    (loop for header in (cfg-blocks cfg) for backs = (loop-backedges header)
          when backs collect
            (let ((region (collect-natural-loop header backs)))
              (setf (natural-loop-parent region) (gethash header innermost))
              (dolist (b (natural-loop-blocks region))
                (setf (gethash b innermost) region))
              region))))

(defun build-loop-ssa (core definition revision)
  (let ((cfg (normalize-loop-entries (compute-dominance (build-cfg core)))))
    (setf (cfg-definition cfg) definition (cfg-revision cfg) revision)
    (place-phis (compute-liveness (compute-block-uses cfg)))
    (verify-cfg-ssa (rename-cfg cfg))
    (let ((regions (discover-loops cfg)))
      (assert (every #'natural-loop-preheader regions))
      (values cfg regions))))

(defstruct induction counter bound stride update test latch)

(defun copy-source (name &optional block)
  ;; Stop at phis, including a loop-carried copy. A chain of pure
  ;; instructions cannot cycle without going through a phi.
  (loop for origin = (ssa-name-origin name)
        while (and (or (null block) (eq block (ssa-name-block name)))
                   (instruction-p origin) (eq :copy (instruction-op origin)))
        do (setf name (first (instruction-inputs origin))))
  name)

(defun literal-step (name)
  (let ((origin (ssa-name-origin (copy-source name))))
    (when (and (instruction-p origin) (eq :constant (instruction-op origin)))
      (instruction-immediate origin))))

(defun recurrence-input (name update)
  ;; Match the value fed back to NAME. Only addition may take the
  ;; accumulator on either side. Never reorder the input instructions.
  (when (and (instruction-p update) (member (instruction-op update) '(:add :sub)))
    (let* ((inputs (instruction-inputs update))
           (left (copy-source (first inputs)))
           (right (copy-source (second inputs))))
      (cond ((eq name left) right)
            ((and (eq name right) (eq :add (instruction-op update))) left)))))

(defun latch-stride (counter value)
  (let* ((step (ssa-name-origin (copy-source value)))
         (input (recurrence-input counter step))
         (amount (and input (literal-step input))))
    (when (and amount (not (zerop amount))
               (not (and (eq :sub (instruction-op step)) (= amount +fix-low+))))
      (values (if (eq :add (instruction-op step)) amount (- amount)) step))))

(defun loop-reduction (region induction)
  "Return the single accumulator, its update and the other input.
No representation or safety facts follow from the recurrence alone."
  (let ((head (natural-loop-header region)) sum update input)
    (loop for name in (bb-parameters head)
          for next in (arc-arguments (induction-latch induction))
          when (and (eq :tagged (ssa-name-kind name))
                    (not (eq name (induction-counter induction))) (not (eq name next))) do
            (when (or sum (not (eq :phi (ssa-name-origin name))))
              (return-from loop-reduction nil))
            (setf sum name update (ssa-name-origin (copy-source next))
                  input (recurrence-input name update)))
    (when (and input (not (eq input sum)))
      (values sum update input))))

(defun counted-induction (region &key guarded-real-test)
  "Recognize a header phi compared against an invariant SSA name.
A stride describes successful iterations only. It proves neither the
operand tags nor the absence of overflow."
  (let* ((header (natural-loop-header region))
         (backs (natural-loop-backedges region))
         (latch (first backs)))
    (when (and latch (null (rest backs)))
      (loop for edge in (natural-loop-exits region)
            for test = (car (last (bb-instructions (arc-from edge))))
            when (and (eq :exit (arc-kind edge))
                      (or (eq :exit-ge (instruction-op test))
                          (and guarded-real-test
                               (eq :branch-real-ge (instruction-op test))))
                      (dominates-block-p (arc-from edge) (arc-from latch))) do
              (let* ((inputs (instruction-inputs test))
                     (counter (copy-source (first inputs))) (bound (second inputs))
                     (index (position counter (bb-parameters header))))
                (when (and index (eq :phi (ssa-name-origin counter))
                           (eq header (ssa-name-block counter))
                           (dominates-block-p (ssa-name-block bound)
                                              (natural-loop-preheader region)))
                  (multiple-value-bind (stride update)
                      (latch-stride counter (nth index (arc-arguments latch)))
                    (when stride
                      (return (make-induction :counter counter :bound bound :stride stride
                                              :update update :test test :latch latch))))))))))

(defun private-length-region-p (cfg head forms test owner limit)
  ;; The front end can reuse scratch homes elsewhere. None may carry
  ;; a value into the header or out of LENGTH except for its result.
  (let ((ids (mapcar #'first forms)) (jumps 0) temps labels comparison)
    (dolist (form forms)
      (when (eq :label (second form)) (push (egcl.abi::core-immediate form) labels)))
    (dolist (block (cfg-blocks cfg))
      (dolist (inst (bb-instructions block))
        (let ((writes (instruction-writes inst)))
          (when (member owner writes) (return-from private-length-region-p nil))
          (cond ((member (instruction-id inst) ids)
                 (dolist (home writes)
                   (when (or (< home (core-function-arity (cfg-core cfg)))
                             (mask-member-p home (instruction-live-before head)))
                     (return-from private-length-region-p nil))
                   (pushnew home temps)))
                (t
                 (when (= (instruction-id inst) (first test)) (setf comparison inst))
                 (when (or (member limit writes)
                           (egcl.abi::core-landing-p (instruction-op inst)))
                   (return-from private-length-region-p nil))
                 (when (member (egcl.abi::core-contract-control (instruction-contract inst))
                               '(:eq :nil :exit :miss :jump))
                   (let ((target (instruction-immediate inst)))
                     (when (member target labels) (return-from private-length-region-p nil))
                     (when (eq target (instruction-immediate head)) (incf jumps)))))))))
    (and comparison (= jumps 1) (not (member (egcl.abi::core-source test) temps))
         (loop for home in temps
               always (or (= home limit)
                          (not (mask-member-p home (instruction-live-before comparison))))))))

(defun loop-length-prefix (cfg head start)
  ;; Recognize SEQUENCE-LENGTH from the shared front end. Its list arm
  ;; is unreachable on the guarded path. Keep the entire expression
  ;; together, including internal labels, source sites and the list poll.
  (let* ((body (if (eq (second (fourth start)) :copy) (cdddr start) (cddr start)))
         (shape '(:copy :constant :symbol :tag-test :branch-nil
                  :label :branch-nil :poll :cdr :constant :add :jump
                  :label :vector-call :label))
         (end (nthcdr (length shape) body))
         (test (first end)))
    (when (and (eq :poll (second (second start)))
               (eq :branch-real-ge (second test))
               (loop for form in body for kind in shape always (eq kind (second form))))
      (let ((forms (ldiff body end)))
        (destructuring-bind (input zero truth tag dispatch walk done-test poll cdr one add jump
                             vector-label size join) forms
          (declare (ignore poll cdr one add))
          (egcl.abi::with-core-operands
              ((owner input :src) (cursor input :dst) (limit size :dst)
               (mode size :imm) (arguments size :inputs)
               (truth-home truth :dst) (flag tag :dst) (kind tag :parameter)
               (tested tag :src) (success tag :src 1) (predicate dispatch :src)
               (bound test :src 1) (initial zero :dst))
            (when (and (< owner (core-function-arity (cfg-core cfg)))
                       (= 4 (length (remove-duplicates (list cursor limit truth-home flag))))
                       (egcl.abi::vector-length-mode-p mode) (= (first arguments) cursor)
                       (= bound limit) (= initial limit)
                       (eq kind :list) (= tested cursor)
                       (= success truth-home) (= predicate flag)
                       (eq (egcl.abi::core-immediate dispatch) (egcl.abi::core-immediate vector-label))
                       (eq (egcl.abi::core-immediate done-test) (egcl.abi::core-immediate join))
                       (eq (egcl.abi::core-immediate jump) (egcl.abi::core-immediate walk))
                       (private-length-region-p cfg head forms test owner limit))
              (values owner (append forms (ldiff start body) end)))))))))

(defun hoist-helper-length (cfg regions)
  ;; The sole jump targets the header from the latch. All outside
  ;; entries must fall through the new preheader before that label.
  (let* ((core (cfg-core cfg)) (ops (core-function-operations core)))
    (dolist (region regions)
      (let* ((head (first (bb-instructions (natural-loop-header region))))
             (backs (natural-loop-backedges region)))
        (when (and head (eq :label (instruction-op head)) backs (null (rest backs))
                   (eq :jump (arc-kind (first backs))))
          (let ((start (member (instruction-id head) ops :key #'first)))
            (when (and start (not (eq start ops)))
              (multiple-value-bind (owner tail) (loop-length-prefix cfg head start)
                (when owner
                  (let ((new (copy-core-function core)))
                    (setf (core-function-operations new) (append (ldiff ops start) tail))
                    (return-from hoist-helper-length (values new owner))))))))))))

(defun rotated-core (cfg regions)
  "Plan from SSA, then materialize a private Core order for reanalysis.
The old latch jump enters the test. The body falls through to the same
header poll and a reversed conditional branches back into the body."
  (let* ((core (cfg-core cfg)) (ops (core-function-operations core))
         (tails (make-hash-table)) (changes (make-hash-table)) (fresh 0))
    (unless regions (return-from rotated-core core))
    (loop for tail on ops for id = (caar tail)
          do (setf (gethash id tails) tail fresh (max fresh id)))
    (dolist (region regions)
      (let ((iv (counted-induction region)))
        (when (and iv (plusp (induction-stride iv)) (< fresh #xffffffff))
          (let* ((head (first (bb-instructions (natural-loop-header region))))
                 (back (car (last (bb-instructions (arc-from (induction-latch iv))))))
                 (prefix (gethash (instruction-id head) tails))
                 (suffix (and back (gethash (instruction-id back) tails)))
                 (poll (second prefix)) (test (third prefix)) (exit (second suffix)))
            ;; Restrict the layout rewrite to a contiguous test prefix
            ;; and an explicit latch immediately before the exit label.
            (when (and (eq :label (instruction-op head)) (eq :poll (second poll))
                       (eql (instruction-id (induction-test iv)) (first test))
                       (eq :jump (arc-kind (induction-latch iv)))
                       (eq :label (second exit))
                       (eql (egcl.abi::core-immediate exit) (egcl.abi::core-immediate test))
                       (member (first suffix) (cdddr prefix) :test #'eq))
              (let ((body (gensym "BODY")))
                (setf (gethash (caar prefix) changes)
                      (list (first suffix) (list (incf fresh) :label body))
                      (gethash (first poll) changes) nil
                      (gethash (first test) changes) nil
                      (gethash (caar suffix) changes)
                      (list (first prefix) poll
                            (list (first test) :exit-lt (egcl.abi::core-source test)
                                  (egcl.abi::core-source test 1) body)))))))))
    (if (zerop (hash-table-count changes)) core
        (let ((copy (copy-core-function core)))
          (setf (core-function-operations copy)
                (loop for op in ops append (gethash (first op) changes (list op))))
          copy))))

(defun comparison-edge (op kind)
  ;; Profiles and interval constraints describe the original >= test.
  (if (eq op :exit-lt)
      (case kind (:next :exit) (:exit :next) (otherwise kind))
      kind))

(defun group-growth (length rotate)
  ;; Three clones, a distance test and a scalar label. Rotating adds
  ;; the full-body label and an explicit jump for the remainder.
  (+ (* 3 length) (if rotate 4 2)))

(defun grouped-core (cfg regions &optional (policy t) rotate)
  "Place three copies before the scalar body, sharing its latch and poll.
The signed comparison already established I < N and both fixnum tags."
  (let* ((core (cfg-core cfg)) (ops (core-function-operations core))
         (fresh (reduce #'max ops :key #'first :initial-value 0))
         (origins (make-hash-table)) (changes (make-hash-table)))
    (dolist (region regions)
      (let* ((iv (counted-induction region))
             (test (and iv (induction-test iv)))
             (tail (and test (member (instruction-id test) ops :key #'first)))
             (jump (and iv (car (last (bb-instructions (arc-from (induction-latch iv)))))))
             (end (and jump (position (instruction-id jump) tail :key #'first)))
             (head (first (bb-instructions (natural-loop-header region))))
             (start (member (instruction-id head) ops :key #'first)))
        (when (and end (<= 2 end 17) (= 1 (induction-stride iv))
                   (eq :jump (instruction-op jump))
                   (eq :label (second (first start))) (eq :poll (second (second start)))
                   (eq tail (cddr start)) (eq :label (second (nth (1+ end) tail)))
                   (eql (egcl.abi::core-immediate (nth (1+ end) tail))
                        (egcl.abi::core-immediate (first tail)))
                   (<= (+ fresh (group-growth (1- end) rotate)) #xffffffff))
          (let ((body (subseq tail 1 end)) (scalar (gensym "SCALAR")))
            (when (and (loop for op in body always
                         (or (member (second op) '(:add :sub :copy :constant :logand :aref
                                                 :inline-guard))
                             (and (eq (second op) :branch-eq)
                                  (eql (egcl.abi::core-immediate op)
                                       (egcl.abi::core-immediate (first tail))))))
                       (or (eq policy t) (funcall policy cfg test body (group-growth (length body) rotate))))
              (let* ((copies (loop repeat 3 append
                               (loop for (id . args) in body
                                     do (setf (gethash (incf fresh) origins) id)
                                     collect (cons fresh args))))
                     (expanded (nconc copies (list (list (incf fresh) :label scalar))))
                     (test-id (incf fresh))
                     (i (egcl.abi::core-source (first tail)))
                     (n (egcl.abi::core-source (first tail) 1)))
                (if rotate
                    ;; Enter through the old latch, then fall through from
                    ;; the scalar copy to the header on every iteration.
                    ;; Only the short tail needs an unconditional jump.
                    (let ((full (gensym "FULL")))
                      (setf (gethash (caar start) changes)
                            (list* (nth end tail) (list (incf fresh) :label full) expanded)
                            (gethash (first (second start)) changes) nil
                            (gethash (caar tail) changes) nil
                            (gethash (instruction-id jump) changes)
                            (list (first start) (second start) (first tail)
                                  (list test-id :full-group i n full)
                                  (list (incf fresh) :jump scalar))))
                    (setf (gethash (caar tail) changes)
                          (list* (first tail) (list test-id :short-group i n scalar) expanded)))))))))
    (if (zerop (hash-table-count origins)) core
        (let ((copy (copy-core-function core)))
          (setf (core-function-operations copy)
                (loop for op in ops append (gethash (first op) changes (list op))))
          (values copy origins)))))

(defun check-group-recovery (cfg original origins)
  ;; A clone may reach a different next iteration. T1 still needs all
  ;; the values live at the original operation, at the same packet depth.
  (let ((sites (make-hash-table)))
    (dolist (block (cfg-blocks original))
      (dolist (inst (bb-instructions block))
        (setf (gethash (instruction-id inst) sites) inst)))
    (dolist (block (cfg-blocks cfg))
      (dolist (inst (bb-instructions block))
        (let ((source (gethash (instruction-id inst) origins)))
          (when (and source (instruction-before inst))
            (let ((old (gethash source sites)))
              (unless (and old (= (instruction-depth old) (instruction-depth inst))
                           (eql 0 (mask-combine :difference (instruction-live-before old)
                                            (instruction-live-before inst))))
                (return-from check-group-recovery nil)))))))
    (setf (cfg-original cfg) (cfg-core original) (cfg-origins cfg) origins)
    t))
