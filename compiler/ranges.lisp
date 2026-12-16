;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Path-sensitive fixnum proofs for T2. A missing edge is unreachable.
;;; A present edge carries one interval or NIL (unknown) per SSA argument.
(in-package #:egcl.xc)

(defstruct range-analysis
  (edges (make-hash-table)) (inputs (make-hash-table))
  (safe (make-hash-table)) (constants (make-hash-table)))

(defun join-ranges (old new widen)
  (assert (= (length old) (length new)))
  (mapcar (lambda (a b) (merge-fact a b widen)) old new))

(defun block-ranges (cfg block edges &optional imports)
  (when imports
    (multiple-value-bind (parameters imported) (gethash block imports)
      (when imported (return-from block-ranges (values parameters t)))))
  (if (eq block (cfg-entry cfg))
      (values nil t)
      (let (ranges reached)
        (dolist (edge (bb-incoming block))
          (multiple-value-bind (args live) (gethash edge edges)
            (when live
              (setf ranges (if reached (join-ranges ranges args nil) args)
                    reached t))))
        (values ranges reached))))

(defun arithmetic-proof (op left right)
  ;; Generic +/- and LOGAND can succeed through the exact integer
  ;; helper, so only proven inputs give a fixnum result.
  (let ((both (and left right)))
    (when (or both (eq op :logand))
      (multiple-value-bind (range safe) (numeric-range op left right)
        (when (and both (eq op :logand)
                   (= (car left) (cdr left)) (= (car right) (cdr right)))
          (let ((value (logand (car left) (car right))))
            (setf range (cons value value))))
        ;; LOGAND of bignums can produce a bignum. Without two proven
        ;; fixnum inputs, only a nonnegative fixnum input bounds the result.
        (when (and (eq op :logand) (not both)
                   (not (or (and left (>= (car left) 0)) (and right (>= (car right) 0)))))
          (setf range nil))
        ;; A generic addition or subtraction can produce a non-fixnum
        ;; on overflow. No later operation may assume the result tag.
        (values (and safe range) (and both safe))))))

(defun instruction-range (inst inputs analysis)
  (let ((op (instruction-op inst)) (imm (instruction-immediate inst)))
    (when analysis (setf (gethash inst (range-analysis-inputs analysis)) inputs))
    (case op
      (:constant (check-type imm (signed-byte 63)) (cons imm imm))
      (:copy (first inputs))
      (:commit (fix-range))
      ((:add :sub :logand)
       (multiple-value-bind (range safe)
           (arithmetic-proof op (first inputs) (second inputs))
         (when (and analysis safe)
           (setf (gethash inst (range-analysis-safe analysis)) t)
           (when (= (car range) (cdr range))
             (setf (gethash inst (range-analysis-constants analysis)) (car range))))
         range)))))

(defvar *group-distance-proof* t "Refine ranges on a proved four-iteration edge.")

(defun full-group-edge-p (block test kind)
  ;; Unsigned tagged N-I >= 8 implies I+4 <= N only after a signed
  ;; comparison establishes fixnums and I < N for these exact values.
  (when (and *group-distance-proof*
             (case (instruction-op test)
               (:short-group (eq kind :next))
               (:full-group (eq kind :exit)))
             (null (rest (bb-incoming block))))
    (let* ((edge (first (bb-incoming block)))
           (pred (and edge (car (last (bb-instructions (arc-from edge)))))))
      (and pred (eq :next (arc-kind edge)) (eq :exit-ge (instruction-op pred))
           (eq (first (instruction-inputs pred)) (first (instruction-inputs test)))
           (eq (second (instruction-inputs pred)) (second (instruction-inputs test)))))))

(defun comparison-ranges (kind left right same &optional (gap 1))
  ;; Only normal EXIT-GE edges establish both tags. Empty intersections
  ;; suppress the edge, including X < X for a single reaching name.
  (let ((a (or left (fix-range))) (b (or right (fix-range))))
    (ecase kind
      (:next
       (let ((lower (range-endpoint :add (car a) gap)))
         ;; LOWER <= B.high also proves B.high - GAP is representable.
         (when (and (not same) lower (<= lower (cdr b)))
           (values (cons (car a) (min (cdr a) (- (cdr b) gap)))
                   (cons (max (car b) lower) (cdr b))))))
      (:exit
       (when (>= (cdr a) (car b))
         (values (cons (max (car a) (car b)) (cdr a))
                 (cons (car b) (min (cdr b) (cdr a)))))))))

(defun propagate-block-ranges (block parameters emit analysis)
  (let ((env (make-hash-table)) previous last)
    (flet ((fact (name) (gethash name env)))
      (loop for name in (bb-parameters block) for range in parameters
            do (setf (gethash name env) range))
      (dolist (inst (bb-instructions block))
        (setf previous last last inst)
        (let ((result (instruction-range inst (mapcar #'fact (instruction-inputs inst)) analysis)))
          (when result
            (let ((dst (first (instruction-results inst))))
              (assert (eq :tagged (ssa-name-kind dst)))
              (setf (gethash dst env) result)))))
      (dolist (edge (bb-outgoing block))
        (let ((kind (arc-kind edge)) (args (arc-arguments edge)))
          (let ((group (and last (full-group-edge-p block last kind))))
            (cond
              ;; Only the non-NIL edge proves the operand is in range.
              ;; Compare SSA identities because the result may overwrite
              ;; the source home. Never infer through an OSR entry.
              ((and (eq kind :next) previous
                    (eq (instruction-op last) :branch-nil)
                    (eq (instruction-op previous) :fixnum-test)
                    (eq (first (instruction-results previous)) (first (instruction-inputs last))))
               (let* ((value (first (instruction-inputs previous)))
                      (bounds (instruction-args previous))
                      (prior (or (fact value) (fix-range)))
                      (lo (max (car prior) (fourth bounds)))
                      (hi (min (cdr prior) (fifth bounds))))
                 (when (<= lo hi)
                   (funcall emit edge
                            (loop for name in args
                                  collect (if (eq name value) (cons lo hi) (fact name)))))))
              ((or group (and last (member (instruction-op last) '(:exit-ge :exit-lt))
                              (member kind '(:next :exit))))
                (let ((x (first (instruction-inputs last))) (y (second (instruction-inputs last))))
                  (multiple-value-bind (a b)
                      (comparison-ranges (if group :next (comparison-edge (instruction-op last) kind))
                                         (fact x) (fact y) (eq x y) (if group 4 1))
                    (when a
                      (funcall emit edge
                               (loop for name in args
                                     collect (cond ((eq name x) a) ((eq name y) b)
                                                   (t (fact name)))))))))
              (t (funcall emit edge (mapcar #'fact args))))))))))

(defun analyze-ranges (cfg &key unknown-entries)
  (let* ((analysis (make-range-analysis))
         (edges (range-analysis-edges analysis))
         (imports (when unknown-entries (make-hash-table)))
         (work (list (cfg-entry cfg)))
         (pending (make-hash-table)))
    ;; A T1 import makes this block reachable even when the ordinary
    ;; predecessor is provably dead. Joining any facts with the synthetic
    ;; all-unknown edge stays unknown, including during narrowing.
    (dolist (header unknown-entries)
      (setf (gethash header imports) (make-list (length (bb-parameters header)))
            (gethash header pending) t)
      (push header work))
    (labels ((record (edge args)
               (let ((to (arc-to edge)))
                 (multiple-value-bind (old live) (gethash edge edges)
                   ;; Every cycle crosses a non-forward edge, including
                   ;; cycles without a dominating natural-loop header.
                   (let ((new (if live (join-ranges old args
                                                    (<= (bb-index to) (bb-index (arc-from edge))))
                                  args)))
                     (unless (and live (equal old new))
                       (setf (gethash edge edges) new)
                       (unless (gethash to pending)
                         (setf (gethash to pending) t)
                         (push to work)))))))
             (visit (block emit &optional results)
               (multiple-value-bind (params live) (block-ranges cfg block edges imports)
                 (when live (propagate-block-ranges block params emit results))))
             (narrow (edge args)
               (multiple-value-bind (old live) (gethash edge edges)
                 (assert (and live (equal old (join-ranges old args nil))))
                 (setf (gethash edge edges) args))))
      (loop while work for b = (pop work) do
        (remhash b pending)
        (visit b #'record))
      ;; Two descending sweeps feed bounded induction values back from
      ;; exit tests. Only publish proofs after all feedback has arrived.
      (loop repeat 2 do (dolist (b (cfg-blocks cfg)) (visit b #'narrow)))
      (dolist (b (cfg-blocks cfg))
        (visit b (lambda (edge args)
                   (multiple-value-bind (old live) (gethash edge edges)
                     (assert (and live (equal old (join-ranges old args nil))))))
               analysis)))
    analysis))

(defun build-analyzed-ssa (core definition revision &key rotate group)
  (multiple-value-bind (cfg regions) (build-loop-ssa core definition revision)
    (when group
      (multiple-value-bind (ordered origins) (grouped-core cfg regions group rotate)
        (when origins
          (multiple-value-bind (next loops) (build-loop-ssa ordered definition revision)
            (when (check-group-recovery next cfg origins)
              (setf cfg next regions loops))))))
    (when (and (eq rotate t) (not (cfg-origins cfg)))
      (let ((ordered (rotated-core cfg regions)))
        (unless (eq core ordered)
          (multiple-value-bind (next loops) (build-loop-ssa ordered definition revision)
            (setf cfg next regions loops)))))
    (values cfg regions (analyze-ranges cfg))))
