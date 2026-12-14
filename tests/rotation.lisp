;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun rotation-core ()
  (make-core-function
   :arity 5 :homes 7
   :operations '((1 :constant 5 -2) (2 :constant 6 0)
                 (3 :label head) (4 :poll) (5 :exit-ge 0 1 done)
                 (6 :branch-eq 0 2 done) (7 :add 6 6 3)
                 (8 :sub 0 0 5) (9 :jump head)
                 (10 :label done) (11 :return 6 0 4))))

(defun rotation-machine (target rotate)
  (let* ((core (rotation-core))
         (machine (build-assigned-machine core 220 1 :target target :rotate rotate :guard-fixnums t))
         (cfg (machine-function-cfg machine))
         (ops (core-function-operations (cfg-core cfg))))
    (assert (equal (core-function-operations core) (core-function-operations (rotation-core))))
    (assert (eq (if rotate :exit-lt :exit-ge) (second (assoc 5 ops))))
    (assert (equal (mapcar #'first ops)
                   (if rotate '(1 2 9 12 6 7 8 3 4 5 10 11) '(1 2 3 4 5 6 7 8 9 10 11))))
    (assert (equal '((7 :guard-add) (8 :guard-sub)) (selected-guards machine)))
    (verify-cfg-ssa cfg)
    machine))

;; Rotation swaps the taken and fallthrough paths. Only actual body
;; visits count toward the threshold for hoisting the signed test.
(flet ((hot-p (body exit)
         (let* ((batch `(:egcl-profile 1 (220 1 5 ,egcl.abi::+profile-branch+
                                               ,(+ body exit) 0 (1 ,body) (2 ,exit))))
                (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t)))
                (machine (build-profiled-machine (rotation-core) 220 1 snapshot :rotate t))
                (ops (core-function-operations (cfg-core (machine-function-cfg machine)))))
           (assert (eq :exit-lt (second (assoc 5 ops))))
           (assoc 1 (machine-function-entry-checks machine)))))
  (assert (hot-p 256 1))
  (assert (not (hot-p 255 300))))

;; The recurrence can use either operand of ADD and pass through copies.
;; A changing bound, unrelated producer or counter on the right of SUB
;; cannot justify the same induction.
(flet ((recognize (body)
         (let ((core (make-core-function
                      :arity 2 :homes 5
                      :operations (append '((1 :constant 2 1) (2 :label head)
                                            (3 :poll) (4 :exit-ge 0 1 done))
                                          body '((10 :jump head) (11 :label done)
                                                 (12 :return 0))))))
           (multiple-value-bind (cfg loops) (build-loop-ssa core 1 1)
             (let ((iv (counted-induction (first loops))))
               (values (and iv (induction-stride iv))
                       (not (eq core (rotated-core cfg loops)))))))))
  (assert (equal '(1 t)
                 (multiple-value-list
                  (recognize '((5 :copy 3 0) (6 :add 4 2 3) (7 :copy 0 4))))))
  (assert (equal '(-1 nil) (multiple-value-list (recognize '((5 :sub 0 0 2))))))
  (dolist (body '(((5 :add 0 0 2) (6 :sub 1 1 2))
                  ((5 :add 0 0 1)) ((5 :sub 0 2 0))
                  ((5 :call 0 0 0)) ((5 :add 0 0 2) (6 :branch-eq 0 1 head))))
    (assert (equal '(nil nil) (multiple-value-list (recognize body))))))

;; Inverting the physical branch must invert both the profile counts and
;; interval facts. The original taken edge now falls through to DONE.
(let* ((core (make-core-function
              :arity 0 :homes 3
              :operations '((1 :constant 0 0) (2 :constant 1 10) (3 :constant 2 1)
                            (4 :label head) (5 :poll) (6 :exit-ge 0 1 done)
                            (7 :add 0 0 2) (8 :jump head) (9 :label done) (10 :return 0))))
       (batch `(:egcl-profile 1 (11 1 6 ,egcl.abi::+profile-branch+ 1100 0 (1 1000) (2 100))))
       (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t))))
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core 11 1 :rotate t)
    (declare (ignore regions))
    (apply-profile-weights cfg snapshot)
    (loop for b in (cfg-blocks cfg) do
      (dolist (inst (bb-instructions b))
        (case (instruction-id inst)
          (6 (assert (eq :exit-lt (instruction-op inst)))
             (dolist (edge (bb-outgoing b))
               (assert (eql (arc-samples edge)
                            (ecase (arc-kind edge) (:next 100) (:exit 1000) (:transfer nil))))))
          (7 (assert (gethash inst (range-analysis-safe analysis)))
             (assert (equal '(0 . 9) (first (gethash inst (range-analysis-inputs analysis))))))
          (10 (assert (equal '(10 . 10) (first (gethash inst (range-analysis-inputs analysis)))))))))))

(defun group-core ()
  (make-core-function
   :arity 5 :homes 7
   :operations '((1 :constant 5 1)
                 (2 :label head) (3 :poll) (4 :exit-ge 0 1 done)
                 (5 :branch-eq 0 2 done) (6 :aref 6 3 0)
                 (7 :add 4 4 6) (8 :add 0 0 5) (9 :jump head)
                 (10 :label done) (11 :return 4 0 3))))

(defun group-machine (target)
  (let* ((core (group-core))
         (machine (build-assigned-machine core 223 1 :target target :group t :guard-fixnums t))
         (cfg (machine-function-cfg machine))
         (ops (core-function-operations (cfg-core cfg))))
    (assert (eq core (cfg-original cfg)))
    (assert (= 12 (hash-table-count (cfg-origins cfg))))
    (assert (= 1 (count :short-group ops :key #'second)))
    (assert (= 4 (count :aref ops :key #'second)))
    (assert (= 1 (count :poll ops :key #'second)))
    (verify-cfg-ssa cfg)
    machine))

(let ((core (rotation-core)))
  (multiple-value-bind (cfg loops) (build-loop-ssa core 220 1)
    (assert (eq core (grouped-core cfg loops)))))

;; Pure branches must finish their blocks even when the first cloned
;; operation is an ordinary load instead of another conditional exit.
(let ((core (group-core)))
  (setf (core-function-operations core)
        (remove 5 (core-function-operations core) :key #'first))
  (let* ((machine (build-assigned-machine core 223 1 :group t :guard-fixnums t))
         (cfg (machine-function-cfg machine)))
    (assert (cfg-origins cfg))
    (assert (loop for block in (cfg-blocks cfg)
                  for last = (car (last (bb-instructions block)))
                  thereis (and last (eq (instruction-op last) :short-group)
                               (= 2 (length (bb-outgoing block))))))))

(defun profiled-group (target)
  (flet ((feedback (trips exits stops &optional (bins '((4 32))) (previous (make-profile-snapshot)))
           (merge-profile-epoch
            previous
            (list `(:egcl-profile 1
                    ,@(when bins `((223 1 4 ,egcl.abi::+profile-trips+ 1024 0 ,@bins)))
                    (223 1 4 ,egcl.abi::+profile-branch+ ,(+ trips exits) 0 (1 ,trips) (2 ,exits))
                    (223 1 5 ,egcl.abi::+profile-branch+ ,(+ trips stops) 0 (1 ,trips) (2 ,stops))
                    (223 1 6 ,egcl.abi::+profile-layout+ 1024 0
                         (,(1+ egcl.abi::+simple-vector-layout+) 1024))
                    (223 1 7 ,egcl.abi::+profile-tags+ 1024 0 (1 1024))))
            (constantly t)))
         (job (snapshot)
           (build-profiled-machine (group-core) 223 1 snapshot :target target :group t :rotate t)))
    (let* ((hot (feedback 4096 8 1))
           (machine (job hot)))
      (dolist (snapshot (list (make-profile-snapshot) (feedback 500 1 1)
                              (feedback 4096 512 1) (feedback 4096 8 500)
                              (feedback 4096 8 1 nil)
                              (feedback 4096 8 1 nil hot)
                              (feedback 4096 8 1 '((2 16) (4 16)))
                              (feedback 4096 8 1 '((1 32)) hot)
                              (merge-profile-epoch hot nil (constantly t))))
        (assert (null (cfg-origins (machine-function-cfg (job snapshot))))))
      (assert (cfg-origins (machine-function-cfg machine)))
      (let ((ops (core-function-operations (cfg-core (machine-function-cfg machine)))))
        (assert (= 1 (count :full-group ops :key #'second)))
        (assert (= 1 (count :poll ops :key #'second))))
      (let ((guards (selected-guards machine)))
        (assert (= 4 (count :guard-add guards :key #'second)))
        (assert (= 4 (count :guard-aref guards :key #'second))))
      machine)))

;; Preserve a scalar loop if there is an extra safepoint, the body
;; exceeds the growth budget, or fresh operation IDs would wrap.
(dolist (extra (list '((12 :poll))
                     (loop for id from 12 to 24 collect (list id :copy 4 4))
                     '((#xffffffff :copy 4 4))))
  (let* ((core (group-core)) (ops (core-function-operations core)))
    (setf (core-function-operations core)
          (append (subseq ops 0 4) extra (nthcdr 4 ops)))
    (multiple-value-bind (cfg loops) (build-loop-ssa core 223 1)
      (assert (eq core (grouped-core cfg loops))))))

;; Four operations need fourteen fresh IDs without rotation and
;; sixteen with it. A declined auto group leaves scalar order alone.
(let* ((core (group-core))
       (ops (copy-tree (core-function-operations core))))
  (setf (first (car (last ops))) #xfffffff0
        (core-function-operations core) ops)
  (multiple-value-bind (cfg loops) (build-loop-ssa core 223 1)
    (assert (not (eq core (grouped-core cfg loops))))
    (assert (eq core (grouped-core cfg loops t t))))
  (let ((cfg (build-analyzed-ssa core 223 1 :group t :rotate :groups)))
    (assert (eq core (cfg-core cfg)))))

(defun entry-core (&optional (mask 3) change-owner)
  (make-core-function
   :arity 4 :homes 10
   :operations `((1 :constant 4 0) (2 :constant 5 1) (3 :constant 6 ,mask)
                 (4 :copy 7 1) (5 :label head) (6 :poll) (7 :exit-ge 4 0 done)
                 (8 :branch-eq 4 3 done) (9 :logand 8 4 6) (10 :aref 9 7 8)
                 (11 :add 2 2 9) ,@(when change-owner '((16 :copy 7 9)))
                 (12 :add 4 4 5) (13 :jump head)
                 (14 :label done) (15 :return 2 4 7))))

(defun check-loop-joins (machine)
  ;; Both the scalar join and the latch carry the running sum and index.
  ;; Check locations at the edges, including phi inputs with new names.
  (let* ((loop (first (machine-function-regions machine)))
         (blocks (live-plan-blocks (machine-function-liveness machine)))
         (plan (machine-function-assignment machine))
         (checked 0))
    (dolist (dst (natural-loop-blocks loop))
      (dolist (edge (bb-incoming dst))
        (let ((src (arc-from edge)))
          (when (member src (natural-loop-blocks loop))
            (loop for param in (bb-parameters dst) for arg in (arc-arguments edge)
                  when (and (not (eq param arg)) (member (ssa-name-variable param) '(2 4)))
                    do (let ((from (assigned-location plan arg (live-block-exit (aref blocks (bb-index src)))))
                             (to (assigned-location plan param (live-block-start (aref blocks (bb-index dst))))))
                         (assert (and (eq :reg (first from)) (equal from to)))
                         (incf checked)))))))
    (assert (= checked 6))))

(defun entry-machine (target group)
  (let* ((batch `(:egcl-profile 1
                  (227 1 7 ,egcl.abi::+profile-branch+ 8192 0 (1 8180) (2 12))
                  (227 1 7 ,egcl.abi::+profile-trips+ 12 0 (4 1))
                  (227 1 8 ,egcl.abi::+profile-branch+ 8180 0 (1 8180))
                  (227 1 10 ,egcl.abi::+profile-layout+ 8180 0
                       (,(1+ egcl.abi::+simple-vector-layout+) 8180))
                  (227 1 11 ,egcl.abi::+profile-tags+ 8180 0 (1 8180))))
         (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t))))
    (flet ((job (core)
             (build-profiled-machine core 227 1 snapshot :target target :group group)))
      (let* ((machine (job (entry-core))) (blocks (machine-function-blocks machine))
             (copies (if group 4 1)))
        (assert (equal '((0) (1 . 4) (2)) (machine-function-entry-checks machine)))
        (when group (check-loop-joins machine))
        ;; The moving-collection probe must actually carry the vector
        ;; in a register through the disabled edge of the loop poll.
        (let* ((schedule (schedule-assignment machine))
               (saves (gethash 6 (move-schedule-poll-saves schedule))))
          (assert (assoc '(:slot 7) saves :test #'equal))
          (assert (= 3 (assigned-comparison-fixnum-mask
                        (gethash 7 (move-schedule-comparisons schedule))))))
        (assert (= copies (loop for block across blocks
                                sum (count :vector-read block :key #'machine-op-opcode))))
        (assert (= copies (loop for block across blocks sum
                            (loop for op in block count
                              (and (eq :guard-add (machine-op-opcode op))
                                   (= 1 (machine-op-fixnum-mask op)))))))
        ;; An unguarded element on the backedge invalidates the
        ;; accumulator proof even if the initial seed was a fixnum.
        (let* ((core (entry-core)) (ops (core-function-operations core)))
          (setf (core-function-operations core)
                (loop for op in ops collect op when (= 11 (first op)) collect '(16 :copy 2 9)))
          (let ((other (job core)))
            (assert (null (assoc 2 (machine-function-entry-checks other))))
            (assert (zerop (machine-op-fixnum-mask (gethash 11 (machine-function-sites other)))))))
        ;; A mutable loop-carried owner or an unbounded index needs
        ;; per-access checks even after monomorphic training.
        (dolist (core (list (entry-core 3 t) (entry-core -1)))
          (let ((other (job core)))
            (assert (null (assoc 1 (machine-function-entry-checks other))))
            (assert (find :guard-aref (selected-guards other) :key #'second))))
        machine))))

(defun extreme-core ()
  (make-core-function
   :arity 3 :homes 4
   :operations '((1 :constant 3 1) (2 :label head) (3 :poll)
                 (4 :exit-ge 0 1 done) (5 :branch-eq 0 2 done)
                 (6 :add 0 0 3) (7 :jump head)
                 (8 :label done) (9 :return 0))))

(defun extreme-machine (target)
  (let* ((machine (build-assigned-machine (extreme-core) 232 1 :target target
                                           :guard-fixnums t :group t))
         (blocks (machine-function-blocks machine)))
    (assert (= 4 (loop for block across blocks sum
                   (loop for op in block count
                     (and (eq :add (machine-op-opcode op))
                          (eql 2 (machine-op-immediate op)))))))
    machine))

;; An unsigned difference can wrap if the signed comparison was
;; reversed or tested another name. Only one induction step is safe
;; from the signed comparison alone.
(dolist (args '((1 0) (0 2) (2 1)))
  (let* ((core (make-core-function
                :arity 3 :homes 4
                :operations `((1 :constant 3 4) (2 :exit-ge 0 1 done)
                              (3 :short-group ,@args done) (4 :add 0 0 3)
                              (5 :label done) (6 :return 0))))
         (machine (build-selected-ssa core 232 1 :guard-fixnums t)))
    (assert (equal '((4 :guard-add)) (selected-guards machine)))))

;; Even identical inputs do not justify the proof when another edge
;; bypasses the signed comparison and reaches the unsigned test.
(let* ((core (make-core-function
              :arity 3 :homes 4
              :operations '((1 :constant 3 4) (2 :branch-eq 0 2 distance)
                            (3 :exit-ge 0 1 done) (4 :label distance)
                            (5 :short-group 0 1 done) (6 :add 0 0 3)
                            (7 :label done) (8 :return 0))))
       (machine (build-selected-ssa core 232 1 :guard-fixnums t)))
  (assert (equal '((6 :guard-add)) (selected-guards machine))))

(defun changing-bound-core ()
  (make-core-function
   :arity 3 :homes 4
   :operations '((1 :constant 3 1) (2 :label head) (3 :poll)
                 (4 :exit-ge 0 1 done) (5 :aref 1 2 0)
                 (6 :add 0 0 3) (7 :jump head)
                 (8 :label done) (9 :return 0))))

(defun changing-bound-machine (target)
  (let ((core (changing-bound-core)))
    (flet ((job (count)
             (let* ((batch `(:egcl-profile 1 (234 1 4 ,egcl.abi::+profile-branch+
                                               ,count 0 (1 ,count))))
                    (snapshot (merge-profile-epoch (make-profile-snapshot)
                                                   (list batch) (constantly t))))
               (build-profiled-machine core 234 1 snapshot :target target)))
           (mask (m)
             (assigned-comparison-fixnum-mask
              (gethash 4 (move-schedule-comparisons (schedule-assignment m))))))
      (let ((hot (job 256)) (cold (job 255))
            (osr (build-assigned-machine core 234 1 :target target
                                          :optimize nil :guard-fixnums t)))
        (assert (= 1 (mask hot)))
        (assert (equal '((0)) (machine-function-entry-checks hot)))
        (dolist (other (list cold osr))
          (assert (zerop (mask other)))
          (assert (null (machine-function-entry-checks other))))
        hot))))
