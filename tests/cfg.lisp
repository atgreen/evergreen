;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)
(defun test-ssa (core) (build-pruned-ssa core 11 1))

;; Use host bignums as an independent oracle for the resident compiler's
;; immutable sets, including removal of an entire high word.
(flet ((encode (n)
         (loop with set = 0 for i below (integer-length n)
               when (logbitp i n) do (setf set (mask-combine :union set (mask-bit i)))
               finally (return set))))
  (let ((cases (list 0 1 (1- (ash 1 62)) (ash 1 62) (ash 1 123)
                     (logior 7 (ash 1 124) (ash 1 1025)))))
    (dolist (a cases)
      (assert (equal (mask-variables (encode a))
                     (loop for i below (integer-length a) when (logbitp i a) collect i)))
      (dolist (b cases)
        (let ((x (encode a)) (y (encode b)))
          (assert (equal (mask-combine :union x y) (encode (logior a b))))
          (assert (equal (mask-combine :intersection x y) (encode (logand a b))))
          (assert (equal (mask-combine :difference x y) (encode (logandc2 a b)))))))))

(defun at-site (cfg site)
  (or (find-if (lambda (b)
                 (find site (bb-instructions b) :key #'instruction-id))
               (cfg-blocks cfg))
      (error "Missing site ~D" site)))

;; Neither the dead home nor the unreachable arm can force a merge.
(let* ((cfg (test-ssa
             (test-core 1 3 '((1 :branch-nil 0 right)
                              (2 :constant 1 7) (3 :constant 2 9) (4 :jump done)
                              (5 :constant 1 0) (6 :jump done)
                              (7 :label right) (8 :constant 1 8)
                              (9 :label done) (10 :return 1)))))
       (join (at-site cfg 9)))
  (assert (= 2 (length (bb-incoming join))))
  (assert (eq (at-site cfg 1) (bb-idom join)))
  (assert (= #b10 (bb-phis join)))
  (assert (every (lambda (e) (member join (bb-frontier (arc-from e))))
                 (bb-incoming join))))

;; Two entries into the same cycle. Both headers require the incoming
;; definition even though neither one dominates the other.
(let* ((cfg (test-ssa
             (test-core 2 3 '((1 :branch-nil 0 b) (2 :label a)
                              (3 :copy 2 1) (4 :branch-nil 1 done)
                              (5 :constant 1 1) (6 :jump b)
                              (7 :label b) (8 :copy 2 1) (9 :branch-nil 1 done)
                              (10 :constant 1 2) (11 :jump a)
                              (12 :label done) (13 :return 2))))))
  (dolist (site '(2 7 12))
    (assert (eq (bb-idom (at-site cfg site)) (at-site cfg 1)))
    (assert (= (if (= site 12) 4 2) (bb-phis (at-site cfg site))))))

;; Packet height must agree on the backedge, even when ordinary values
;; and effect chains are otherwise well formed.
(dolist (ops '(((1 :label head) (2 :save-values 0) (3 :jump head))
               ((1 :jump absent))
               ((1 :nil 0))
               ((1 :constant 0 5) (1 :return 0))))
  (assert (handler-case (progn (test-ssa (test-core 1 1 ops)) nil)
            (error () t))))

(let* ((cfg (test-ssa (test-core 1 2 '((1 :save-values 0)
                                         (2 :branch-nil 0 skip)
                                         (3 :pop-value 0 1)
                                         (4 :label skip) (5 :return-saved)))))
       (join (at-site cfg 4)))
  (assert (= 1 (bb-depth join)))
  (assert (= #b1100 (bb-phis join))))

(defun must-reject-graph (cfg)
  (assert (handler-case (progn (verify-cfg-ssa cfg) nil)
            (error () t))))

;; A backedge can provide the right variable from the wrong iteration.
;; Check both missing and stale operands, then verify the restored graph.
(let* ((cfg (test-ssa (test-core 2 3 '((1 :constant 2 1) (2 :label head)
                                      (3 :exit-ge 0 1 done) (4 :add 0 0 2)
                                      (5 :jump head) (6 :label done) (7 :return 0)))))
       (header (at-site cfg 2))
       (back (find :jump (bb-incoming header) :key #'arc-kind))
       (args (arc-arguments back)))
  (assert (= #b1001 (bb-phis header)))
  (setf (arc-arguments back) (cdr args))
  (must-reject-graph cfg)
  (setf (arc-arguments back) (bb-parameters header))
  (must-reject-graph cfg)
  (setf (arc-arguments back) args)
  (verify-cfg-ssa cfg))

(let* ((cfg (test-ssa (test-core 1 2 '((1 :save-call nil 0 0) (2 :poll)
                                      (3 :bind-values 1) (4 :return 1)))))
       (call (first (bb-instructions (at-site cfg 1))))
       (after (instruction-after call))
       (names (resume-state-bindings after))
       (poll (first (bb-instructions (at-site cfg 2)))))
  (assert (equal '(11 1 1 :after-call) (resume-state-key after)))
  (assert (equal '(:effect :packets) (mapcar #'ssa-name-kind names)))
  (assert (= 1 (resume-state-depth after)))
  (setf (resume-state-bindings after) (cdr names))
  (must-reject-graph cfg)
  (setf (resume-state-bindings after) names)
  (setf (first (instruction-inputs poll)) (second (instruction-inputs call)))
  (must-reject-graph cfg))

(let* ((cfg (test-ssa (test-core 2 2 '((1 :fixnum-add 0 0 1 slow)
                                      (2 :return 0) (3 :label slow) (4 :return 0)))))
       (test (at-site cfg 1))
       (slow (at-site cfg 3))
       (fast (at-site cfg 2)))
  (assert (eq (first (cfg-initial cfg)) (first (bb-parameters slow))))
  (assert (eq :commit (instruction-op (first (bb-instructions fast)))))
  (assert (eq (first (instruction-results (first (bb-instructions fast))))
              (first (instruction-inputs (second (bb-instructions fast))))))
  (assert (find :success (bb-outgoing test) :key #'arc-kind)))

;; Test-only native projection. Give each tagged name a separate home.
;; Edge copies consume the actual phi arguments, including critical edges.
(defun project-test-graph (cfg &optional analysis)
  (let* ((core (cfg-core cfg)) (next (core-function-homes core))
         (homes (make-hash-table)) (labels (make-hash-table))
         (ops nil) (id 0))
    (labels ((emit (op &rest args) (push (list* (incf id) op args) ops))
             (home (name)
               (or (gethash name homes)
                   (setf (gethash name homes)
                         (if (eq (ssa-name-origin name) :entry)
                             (ssa-name-variable name) (prog1 next (incf next))))))
             (tagged (names)
               (loop for n in names when (eq :tagged (ssa-name-kind n)) collect (home n)))
             (label (b) (or (gethash b labels) (setf (gethash b labels) (gensym))))
             (edge (b kind) (or (find kind (bb-outgoing b) :key #'arc-kind)
                                (error "Missing test edge ~S" kind)))
             (follow (arc)
               (let ((to (arc-to arc)))
                 (let ((pairs (mapcar #'list (tagged (bb-parameters to))
                                      (tagged (arc-arguments arc)))))
                   (dolist (move (parallel-moves pairs))
                     (emit :copy (home-or-temp (first move)) (home-or-temp (second move)))))
                 (emit :jump (label to))))
             (home-or-temp (x)
               (if (integerp x) x
                   (or (gethash :scratch homes)
                       (setf (gethash :scratch homes) (prog1 next (incf next)))))))
      (follow (edge (cfg-entry cfg) :entry))
      ;; Place returns last to satisfy the template object's final-form rule.
      (let ((blocks (remove-if-not (lambda (b) (or (bb-instructions b) (bb-outgoing b)))
                                   (rest (cfg-blocks cfg)))))
        (dolist (b (stable-sort blocks (lambda (a b) (and (not a) b))
                                :key (lambda (b) (find :return (bb-instructions b)
                                                         :key #'instruction-op))))
          (emit :label (label b))
          (let (terminal)
            (dolist (inst (bb-instructions b))
              (let* ((op (instruction-op inst))
                     (contract (instruction-contract inst))
                     (control (egcl.abi::core-contract-control contract))
                     (inputs (tagged (instruction-inputs inst)))
                     (dst (first (tagged (instruction-results inst)))))
                (ecase control
                  (:label)
                  ((:next :return)
                   (let ((fold (and analysis (gethash inst (range-analysis-constants analysis)))))
                     (if fold
                         (emit :constant dst fold)
                         (apply #'emit op (egcl.abi::encode-operands
                                           contract inputs dst nil (instruction-immediate inst)))))
                   (setf terminal (eq control :return)))
                  (:jump (follow (edge b :jump)) (setf terminal t))
                  ((:eq :exit)
                   (let ((taken (gensym)))
                     (apply #'emit op (append inputs (list taken)))
                     (follow (edge b :next))
                     (emit :label taken)
                     (follow (edge b control))
                     (setf terminal t))))))
            (unless terminal (follow (edge b :next))))))
      (values (nreverse ops) next))))

(defun save-comparison (name operations &optional (canonical operations))
  (let* ((core (test-core 2 4 operations))
         (cfg (build-analyzed-ssa core 11 1))
         (reference (test-core 2 4 canonical)))
    (egcl.abi::save-test (concatenate 'string name "-T1") 11 1 2 4 operations)
    (egcl.abi::save-test (concatenate 'string name "-ORACLE") 11 1 2 4
                         (allocated-core (build-ssa reference 11 1)))
    (multiple-value-bind (ops homes) (project-test-graph cfg)
      (egcl.abi::save-test name 11 1 2 homes ops))))

;; The old linear builder rejects unreachable unlabeled operations.
;; Compare its equivalent live-only input against the full T1 source.
(let ((ops '((1 :branch-eq 0 1 equal) (2 :constant 2 7) (3 :jump done)
             (4 :constant 2 99) (5 :jump done)
             (6 :label equal) (7 :constant 2 8) (8 :label done) (9 :return 2))))
  (save-comparison "DIAMOND" ops (remove-if (lambda (op) (member (first op) '(4 5))) ops)))
(save-comparison "IRREDUCIBLE"
                 '((1 :constant 2 1) (2 :constant 3 0) (3 :branch-eq 0 3 b)
                   (4 :label a) (5 :exit-ge 0 1 done) (6 :add 0 0 2) (7 :jump b)
                   (8 :label b) (9 :exit-ge 0 1 done) (10 :add 0 0 2) (11 :jump a)
                   (12 :label done) (13 :return 0)))

;; Dominance oracle independent of RPO numbering. Removing a dominator
;; disconnects every block it dominates from the entry.
(defun check-dominance (cfg)
  (dolist (removed (cfg-blocks cfg))
    (let ((work (list (cfg-entry cfg))) (seen (make-hash-table)))
      (loop while work for b = (pop work)
            unless (or (eq b removed) (gethash b seen)) do
              (setf (gethash b seen) t)
              (dolist (edge (bb-outgoing b)) (push (arc-to edge) work)))
      (dolist (b (cfg-blocks cfg))
        (assert (eq (not (gethash b seen)) (dominates-block-p removed b)))))))

;; The definition at the first join must reach a second frontier even
;; when no ordinary instruction defines that variable in the join block.
(let* ((cfg (test-ssa
             (test-core 2 4097
                        '((1 :branch-eq 0 1 skip) (2 :branch-nil 0 first)
                          (3 :constant 4096 5) (4 :label first) (5 :poll)
                          (6 :label skip) (7 :return 4096))))))
  (check-dominance cfg)
  (assert (mask-member-p 4096 (bb-phis (at-site cfg 4))))
  (assert (mask-member-p 4096 (bb-phis (at-site cfg 6))))
  (assert (= 2 (length (mask-variables (bb-phis (at-site cfg 6))))))
  (let ((poll (second (bb-instructions (at-site cfg 5)))))
    (setf (instruction-live-before poll) 0
          (resume-state-bindings (instruction-before poll)) nil)
    (must-reject-graph cfg)))

(check-dominance
 (test-ssa (test-core 2 2 '((1 :branch-nil 0 b) (2 :label a)
                             (3 :branch-nil 1 done) (4 :jump b)
                             (5 :label b) (6 :jump a)
                             (7 :label done) (8 :return 0)))))
(format t "Pruned SSA, dominance and recovery checks passed.~%")

;; Independent membership test. Can a dominated block get back to
;; the header in at least one step without leaving its dominance subtree?
(defun check-loop-sets (cfg regions)
  (dolist (h (cfg-blocks cfg))
    (let* ((region (find h regions :key #'natural-loop-header))
           (body (and region (natural-loop-blocks region))))
      (dolist (b (cfg-blocks cfg))
        (when (dominates-block-p h b)
          (let ((work (list b)) (seen (make-hash-table)))
            (loop while work for source = (pop work) do
              (loop for edge in (bb-outgoing source) for target = (arc-to edge)
                    when (and (dominates-block-p h target) (not (gethash target seen)))
                      do (setf (gethash target seen) t) (push target work)))
            (assert (eq (gethash h seen) (not (null (member b body)))))))))))

;; Compare the dominator tree to deletion reachability on a reproducible
;; mix of forward jumps, backedges, self-loops and unreachable tails.
(let ((seed 771))
  (flet ((pick (n)
           (setf seed (mod (+ (* seed 1664525) 1013904223) (ash 1 32)))
           (mod (ash seed -10) n)))
    (dotimes (trial 64)
      (let ((id 0) (count (+ 4 (pick 16))) forms)
        (dotimes (i count)
          (push (list (incf id) :label i) forms)
          (push (list (incf id) :copy (pick 4) (pick 4)) forms)
          (push (list (incf id) :branch-eq (pick 4) (pick 4) (pick count)) forms)
          (when (zerop (pick 3)) (push (list (incf id) :jump (pick count)) forms)))
        (push (list (incf id) :return 0 1 2 3) forms)
        (let ((core (test-core 4 4 (nreverse forms))))
          (check-dominance (test-ssa core))
          (dolist (target '(:x64 :arm64))
            (assign-machine (build-live-machine core 11 1 :target target)))
          (multiple-value-bind (cfg regions) (build-analyzed-ssa core 11 1)
            (check-dominance cfg)
            (check-loop-sets cfg regions)))))))

;; The equal edge goes directly from a conditional to the loop. The
;; unequal path brings a different definition of the same induction home.
(let* ((ops '((1 :constant 2 1) (2 :copy 3 1) (3 :branch-eq 0 1 head)
              (4 :copy 3 0) (5 :label head) (6 :exit-ge 3 1 done)
              (7 :add 3 3 2) (8 :jump head) (9 :label done) (10 :return 3)))
       (core (test-core 2 4 ops)))
  (multiple-value-bind (cfg regions) (build-analyzed-ssa core 11 1)
    (let* ((region (first regions)) (pre (natural-loop-preheader region)))
      (assert (= 1 (length regions)))
      (assert (eq (natural-loop-header region) (at-site cfg 5)))
      (assert (= 2 (length (bb-incoming pre))))
      (assert (= #b1000 (bb-phis pre)))
      (assert (logbitp 3 (bb-phis (at-site cfg 5))))
      (assert (find :exit (natural-loop-exits region) :key #'arc-kind))
      (assert (find :transfer (natural-loop-exits region) :key #'arc-kind))
      (check-dominance cfg)))
  (save-comparison "PREHEADER" ops))

(multiple-value-bind (cfg regions)
    (build-loop-ssa
     (test-core 2 2 '((1 :label outer) (2 :branch-nil 0 done)
                      (3 :label inner) (4 :branch-nil 1 inner)
                      (5 :poll) (6 :branch-nil 1 outer) (7 :jump outer)
                      (8 :label done) (9 :return 0))) 11 1)
  (destructuring-bind (outer inner) regions
    (assert (eq outer (natural-loop-parent inner)))
    (assert (eq (cfg-entry cfg) (natural-loop-preheader outer)))
    (assert (= 2 (length (natural-loop-backedges outer))))
    (assert (equal (list (at-site cfg 3)) (natural-loop-blocks inner)))
    (assert (member (natural-loop-preheader inner) (natural-loop-blocks outer)))
    (assert (equal '(11 1 5 :before)
                   (resume-state-key (instruction-before
                                      (first (bb-instructions (at-site cfg 5)))))))
    (check-dominance cfg)))

;; A cycle with side entrances is not a natural loop.
(assert (null (nth-value 1 (build-loop-ssa
                            (test-core 1 1 '((1 :branch-nil 0 b)
                                             (2 :label a) (3 :jump b)
                                             (4 :label b) (5 :jump a))) 11 1))))

;; A failed primary call must present the pre-call value of home 1 to
;; CATCH. The successful path overwrites it. Both deliver above an older
;; saved packet, even if a different tag escapes this activation.
(let* ((cfg (test-ssa
             (test-core 2 3 '((1 :save-values 0) (2 :push-catch 0 done)
                              (3 :call 1 0 0) (4 :save-values 1)
                              (5 :pop-catch) (6 :label done)
                              (7 :bind-values 2) (8 :bind-values 0)
                              (9 :return 0 1 2)))))
       (call (at-site cfg 3))
       (dispatch (arc-from (first (bb-incoming call))))
       (miss (find :unwind (bb-outgoing dispatch) :key #'arc-kind))
       (delivery (arc-to miss))
       (dest (at-site cfg 6))
       (old (find 1 (arc-arguments miss) :key #'ssa-name-variable)))
  (assert (eq :entry (ssa-name-origin old)))
  (assert (eq :deliver (instruction-op (first (bb-instructions delivery)))))
  (assert (and (logbitp 1 (bb-phis dest)) (= 2 (bb-depth dest))))
  (assert (every #'bb-canonical (list dispatch call delivery dest)))
  (decf (bb-depth dest))
  (assert (handler-case (progn (verify-cfg-ssa cfg) nil) (error () t))))

(dolist (ops '(((1 :push-catch 0 unknown) (2 :return 0))
               ((1 :begin-cleanup) (2 :return 0))
               ((1 :push-cleanup done) (2 :pop-catch) (3 :label done) (4 :return 0))
               ((1 :branch-nil 0 skip) (2 :push-catch 0 done) (3 :label skip)
                (4 :save-values 0) (5 :pop-catch) (6 :label done) (7 :return-saved))))
  (assert (handler-case (progn (test-ssa (test-core 1 1 ops)) nil) (error () t))))

;; A GO to the outer tagbody must skip the inner owner, even though
;; both targets use index zero. Delivery discards the extra packet.
(let* ((cfg (test-ssa
             (test-core 1 3 '((1 :save-values 0) (2 :push-tags 1 outer)
                              (3 :push-tags 2 inner) (4 :save-values 0)
                              (5 :go 1 0) (6 :label inner) (7 :pop-target)
                              (8 :label outer) (9 :pop-target) (10 :return-saved)))))
       (landing (at-site cfg 8)))
  (assert (= 1 (bb-depth landing)))
  (assert (= 1 (length (bb-incoming landing))))
  (assert (eq :landing (arc-kind (first (bb-incoming landing)))))
  (assert (not (find-if (lambda (b) (find 6 (bb-instructions b) :key #'instruction-id))
                        (cfg-blocks cfg)))))

;; Even if a forward GO is the only entry into a cycle, OSR must bind
;; the source tag and never a synthesized delivery block.
(multiple-value-bind (cfg regions)
    (build-loop-ssa (test-core 2 3 '((1 :push-tags 2 head) (2 :go 2 0)
                                   (3 :label head) (4 :branch-eq 0 1 done)
                                   (5 :go 2 0) (6 :label done) (7 :pop-target)
                                   (8 :return 0))) 12 1)
  (assert (= 1 (length regions)))
  (assert (eq (at-site cfg 3) (natural-loop-header (first regions)))))

(dolist (ops '(((1 :push-tags 0) (2 :pop-target) (3 :return))
               ((1 :push-block 0 done) (2 :pop-catch) (3 :label done) (4 :return))
               ((1 :push-tags 0 missing) (2 :go 0 0))
               ((1 :push-block 0 done) (2 :return-from 0) (3 :label done) (4 :return-saved))))
  (assert (handler-case (progn (test-ssa (test-core 1 1 ops)) nil) (error () t))))
