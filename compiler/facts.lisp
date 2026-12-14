;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Facts valid on successful speculative paths. An integer interval is
;;; an inclusive pair, a simple vector carries a minimum length, NIL is top.
(in-package #:egcl.xc)

(defconstant +fix-low+ -4611686018427387904)
(defconstant +fix-high+ 4611686018427387903)
(defun fix-range (&optional (lo +fix-low+) (hi +fix-high+))
  (if (<= +fix-low+ lo hi +fix-high+) (cons lo hi)
      (cons +fix-low+ +fix-high+)))
(defun integer-fact-p (x) (integerp (car x)))
(defun vector-fact-p (x) (eq (car x) :vector))

(defun merge-fact (old incoming &optional widen)
  ;; A growing induction range must converge even on an unbounded loop.
  (cond ((equal old incoming) old)
        ((and (integer-fact-p old) (integer-fact-p incoming))
         (fix-range (if (and widen (< (car incoming) (car old))) +fix-low+
                        (min (car old) (car incoming)))
                    (if (and widen (> (cdr incoming) (cdr old))) +fix-high+
                        (max (cdr old) (cdr incoming)))))
        ((and (vector-fact-p old) (vector-fact-p incoming))
         (cons :vector (min (cdr old) (cdr incoming))))))

(defun range-endpoint (op x y)
  ;; Keep the bound check itself in range, including subtraction of MIN.
  (ecase op
    (:add (when (if (minusp y) (>= x (- +fix-low+ y)) (<= x (- +fix-high+ y)))
            (+ x y)))
    (:sub (when (if (minusp y) (<= x (+ +fix-high+ y)) (>= x (+ +fix-low+ y)))
            (- x y)))))

(defun numeric-range (op left right)
  "Return the successful interval and whether overflow is impossible."
  (let ((a (if (integer-fact-p left) left (fix-range)))
        (b (if (integer-fact-p right) right (fix-range))))
    (when (eq op :logand)
      (return-from numeric-range
        (values (if (or (>= (car a) 0) (>= (car b) 0))
                    (fix-range 0 (min (if (minusp (car a)) +fix-high+ (cdr a))
                                      (if (minusp (car b)) +fix-high+ (cdr b))))
                    (fix-range)) t)))
    (let ((lo (range-endpoint op (car a) (if (eq op :add) (car b) (cdr b))))
          (hi (range-endpoint op (cdr a) (if (eq op :add) (cdr b) (car b)))))
      (if (and lo hi) (values (cons lo hi) t) (values (fix-range) nil)))))

;; Only the hosted preview still consumes the fixed-home graph.
#-egcl
(defun entry-guards (g)
  "Choose candidate argument checks. These are hints only. Actual guards
establish facts on entry and subsequent writes kill them in the flow pass."
  (let* ((arity (core-function-arity (graph-core g)))
         (guards (make-array arity :initial-element nil)))
    (labels ((argument (v seen)
               ;; Shared phi subgraphs must be visited at most once per search.
               (unless (gethash v seen)
                 (setf (gethash v seen) t)
                 (let ((n (ssa-value-producer v)))
                   (case (ssa-node-op n)
                     (:arg (ssa-value-home v))
                     (:copy (argument (first (ssa-node-inputs n)) seen))
                     (:label
                      (let ((join (gethash (ssa-node-immediate n) (graph-joins g))))
                        (loop for e in (join-edges join)
                              thereis (argument (aref (edge-homes e) (ssa-value-home v)) seen))))))))
             (suggest (v fact)
               (let ((i (argument v (make-hash-table))))
                 (when (and i (< i arity))
                   (let ((old (aref guards i)))
                     (when (or (null old) (and (vector-fact-p old) (vector-fact-p fact)
                                               (> (cdr fact) (cdr old))))
                       (setf (aref guards i) fact)))))))
      ;; Parameter declarations suggest guards even in straight-line code.
      ;; Wider bounds than the target immediate format keep the tag test.
      (loop for (i . spec) in (core-function-types (graph-core g))
            when (< i arity) do
              (setf (aref guards i)
                    (cond ((eq spec 'fixnum) (fix-range))
                          ((eq spec 'function) nil)
                          ((eq (car spec) 'integer)
                           (if (every (lambda (x) (typep x '(signed-byte 31))) (cdr spec))
                               (apply #'fix-range (cdr spec)) (fix-range)))
                          (t (cons :vector (second spec))))))
      (when (find :jump (graph-nodes g) :key #'ssa-node-op)
        (dolist (n (graph-nodes g))
          (let ((args (ssa-node-inputs n)))
            (case (ssa-node-op n)
              ((:exit-ge :add :sub :logand)
               (dolist (v args) (suggest v (fix-range))))
              (:aref
               (let* ((index (ssa-value-producer (second args)))
                      (mask (and (eq (ssa-node-op index) :logand)
                                 (ssa-value-producer (second (ssa-node-inputs index)))))
                      (k (and mask (eq (ssa-node-op mask) :constant)
                              (ssa-node-immediate mask))))
                 (suggest (first args)
                          (cons :vector (if (and k (<= 0 k #x3ffffffe)) (1+ k) 0)))))))))
      guards)))

#-egcl
(defun flow-facts (g guards inline-sites)
  "Compute facts before each node. Join arguments by home, just as the
SSA builder does. A missing state means no incoming path has arrived."
  (let* ((nodes (coerce (graph-nodes g) 'vector))
         (count (length nodes))
         (states (make-array count :initial-element nil))
         (labels (make-hash-table))
         (work (list 0))
         (entry (make-array (core-function-homes (graph-core g)) :initial-element nil)))
    (replace entry guards)
    (setf (aref states 0) entry)
    (loop for n across nodes for i from 0 when (eq :label (ssa-node-op n))
          do (setf (gethash (ssa-node-immediate n) labels) i))
    (labels ((send (i state &optional backedge)
               (let* ((old (aref states i))
                      (next (if old
                                (map 'vector (lambda (a b) (merge-fact a b backedge)) old state)
                                (copy-seq state))))
                 (unless (equalp old next)
                   (setf (aref states i) next)
                   (pushnew i work)))))
      (loop while work for i = (pop work) for n = (aref nodes i)
            for state = (copy-seq (aref states i))
            for target = (branch-target n)
            for op = (or (third (assoc (ssa-node-id n) inline-sites)) (ssa-node-op n))
            for args = (mapcar #'ssa-value-home (ssa-node-inputs n))
            for a = (first args) for b = (second args)
            for out = (ssa-node-output n)
            do
        (when target (let ((to (gethash target labels))) (send to state (<= to i))))
        (when (member op '(:add :sub :logand :exit-ge))
          (dolist (h args)
            (unless (integer-fact-p (aref state h)) (setf (aref state h) (fix-range)))))
        (when (eq op :exit-ge)
          ;; Only the fallthrough knows that lhs < rhs.
          (let ((lhs (aref state a)) (rhs (aref state b)))
            (setf (aref state a) (fix-range (car lhs) (min (cdr lhs) (1- (cdr rhs)))))))
        (dolist (v (ssa-node-packet-outputs n))
          (setf (aref state (ssa-value-home v)) nil))
        (when out
          (setf (aref state (ssa-value-home out))
                (case op
                  (:copy (aref state a))
                  (:constant (fix-range (ssa-node-immediate n) (ssa-node-immediate n)))
                  ((:add :sub :logand) (numeric-range op (aref state a) (aref state b))))))
        (unless (member op '(:jump :return :return-saved :forward-call :numeric-failure)) (send (1+ i) state))))
    states))
