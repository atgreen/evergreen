;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Target-neutral rewrites that only the x86-64 bridge enables so far.
;;; Load after assigned.lisp. They read Core, the CFG and the move
;;; schedule and emit no code. The x64- names record their one user.
;;;   X64-PREDICATE-BRANCHES   fuse a leaf test with the branch on its result
;;;   X64-THREAD-JUMPS         bypass move-free jumps
;;;   X64-LAYOUT-FAILURES      outline the returns that follow loop exits
;;;   X64-ROTATE-EXITS         let a loop latch fall through to its exit test
;;;   LOWER-DOUBLE-ACCUMULATOR and LOWER-DOUBLE-RUN
;;;                            Core rewrites into the unboxed double operations
(in-package #:egcl.xc)

(defun x64-overflow-producer (test block leaves)
  ;; With both operands proved, generic +/- takes its slow path only
  ;; on signed overflow. Its exact integer result then exceeds FIXNUM.
  ;; A narrower interval can still fail after an ordinary machine hit.
  (when (and (eq (instruction-op test) :fixnum-test)
             (= (fourth (instruction-args test)) +fix-low+)
             (= (fifth (instruction-args test)) +fix-high+))
    (let* ((value (copy-source (first (instruction-inputs test))))
           (op (ssa-name-origin value))
           (edges (bb-incoming block)))
      ;; Checked arithmetic ends its block. Do not bypass another
      ;; predecessor, e.g. a join that supplies a different value.
      (when (and (instruction-p op) (member (instruction-op op) '(:add :sub))
                 edges (null (cdr edges)) (eq (arc-kind (car edges)) :next)
                 (eq (ssa-name-block value) (arc-from (car edges))))
        (let ((leaf (gethash (instruction-id op) leaves)))
          (when (and leaf (= (assigned-leaf-fixnum-mask leaf) 3)
                     (not (assigned-leaf-mixed-add leaf)))
            (instruction-id op)))))))

(defun x64-predicate-branches (cfg schedule)
  ;; Delay an assigned predicate to the adjacent branch. A structure
  ;; operation ends its Core block, so check the unique fallthrough as
  ;; well. The input location must survive unchanged and the predicate
  ;; result must die on both successors, including recovery uses.
  (let ((leaves (move-schedule-leaves schedule)) pairs)
    (dolist (block (cfg-blocks cfg))
      (loop for tail on (bb-instructions block)
            for prior = nil then test
            for test = (car tail) for op = (instruction-op test)
            for layout = (when (and (eq op :structure)
                                    (eq :test (first (instruction-immediate test))))
                           (let ((variants (third (instruction-immediate test))))
                             (and (null (cdr variants)) (caar variants))))
            for branch = (if layout
                             (let* ((edge (find :next (bb-outgoing block) :key #'arc-kind))
                                    (next (and edge (arc-to edge))))
                               (and next (null (rest (bb-incoming next)))
                                    (first (bb-instructions next))))
                             (second tail))
            when (and branch (eq (instruction-op branch) :branch-nil)
                      (or layout (member op '(:fixnum-test :tag-test)))) do
        (let* ((args (instruction-args test)) (result (first args))
               (value (if layout (third args) (second args)))
               (truth (if layout (fourth args) (third args)))
               ;; Core emits :NIL separately. A symbol denotes non-NIL.
               (literal (and prior (eq (instruction-op prior) :symbol)
                             (= (first (instruction-args prior)) truth)))
               (from (instruction-id test)) (to (instruction-id branch))
               (leaf (gethash from leaves)))
          (when (and leaf (gethash to leaves) (or literal (eq op :fixnum-test))
                     (= result (first (instruction-args branch)))
                     (not (mask-member-p result (instruction-live-after branch)))
                     (null (gethash from (move-schedule-after schedule)))
                     (null (gethash to (move-schedule-before schedule))))
            (unless pairs (setf pairs (make-hash-table)))
            (setf (gethash from pairs) :omit
                  (gethash to pairs)
                  (cons (first (assigned-leaf-inputs leaf))
                        (cond (layout (list :structure layout))
                              ((eq :tag (assigned-leaf-interval-proof leaf))
                               (list (fourth args) (fifth args) :tag))
                              (t (cdddr args)))))
            (when (and (= value truth) (eq :range (assigned-leaf-interval-proof leaf)))
              (setf (gethash to pairs) :omit))
            ;; The truth symbol is now unused. Only drop its load if it
            ;; feeds this test alone and no intervening move reads it.
            (when (and literal (/= value truth)
                       (not (mask-member-p truth (instruction-live-after test)))
                       (gethash (instruction-id prior) leaves)
                       (null (gethash (instruction-id prior) (move-schedule-after schedule)))
                       (null (gethash from (move-schedule-before schedule))))
              (setf (gethash (instruction-id prior) pairs) :omit)
              ;; This branch consumes only the compiler's truth symbol.
              ;; A contained interval makes the miss edge impossible.
              (if (eq :range (assigned-leaf-interval-proof leaf))
                  (setf (gethash to pairs) :omit)
                  (let ((site (x64-overflow-producer test block leaves)))
                    (when site
                      (setf (gethash to pairs) (list :overflow site (gethash to pairs)))))))))))
    pairs))

(defun x64-thread-jumps (ops schedule)
  ;; Empty targets can still be resume points. Keep their labels and
  ;; instructions, but let other branches bypass move-free jumps.
  (let ((links (make-hash-table)))
    (flet ((empty-p (op)
             (not (or (gethash (first op) (move-schedule-before schedule))
                      (gethash (first op) (move-schedule-after schedule))))))
      (loop for (label jump) on ops
            when (and (eq (second label) :label) (eq (second jump) :jump)
                      (empty-p label) (empty-p jump))
              do (setf (gethash (third label) links) (third jump))))
    (when (plusp (hash-table-count links))
      (loop for tail on ops for op = (car tail)
            for old = (case (second op)
                        (:jump (third op)) (:branch-nil (fourth op))
                        ((:branch-eq :branch-real-ge) (fifth op)))
            when (and old (gethash old links)) do
              (let ((target old))
                ;; Bound compilation time even for cyclic jumps.
                (loop repeat 8 for next = (gethash target links)
                      while next do (setf target next))
                (unless (eq old target)
                  (setf (car tail) (retarget-branch op target)))))))
  ops)

(defun x64-layout-failures (ops schedule &optional regions return-barriers)
  ;; Only outline normal returns when the preceding branch exits a loop.
  ;; The branch may already target an edge shuffle instead of the label.
  (let ((tail ops) previous cold exits)
    (dolist (region regions)
      (dolist (edge (natural-loop-exits region))
        (when (member (arc-kind edge) '(:eq :nil))
          (push (instruction-id (car (last (bb-instructions (arc-from edge))))) exits))))
    (loop while tail do
      (when (eq (second (car tail)) :jump)
        (destructuring-bind (jump &optional label a b c &rest rest) tail
          (declare (ignore rest))
          (let* ((count
                   (cond ((and (member (second a) '(:literal :symbol)) (eq (second b) :call)
                               (eq (second c) :numeric-failure)) 4)
                         ((and (eq (second a) :return) (member (caar previous) exits))
                          ;; An unreachable packet consumer can follow a
                          ;; lowered RETURN-FROM. Keep it with the return.
                          (if (eq (second b) :bind-values) 3 2))
                         ;; Branch to L, jump to B, L: jump to X, B:
                         ;; Thread the branch to X only across a move-free
                         ;; trampoline. Other predecessors still enter L.
                         ((and (eq (second a) :jump) (not return-barriers)
                               (case (second (car previous))
                                 ((:branch-eq :branch-real-ge) (eq (third label) (fifth (car previous))))
                                 (:branch-nil (eq (third label) (fourth (car previous)))))
                               (null (gethash (first label) (move-schedule-before schedule)))
                               (null (gethash (first label) (move-schedule-after schedule)))
                               (null (gethash (first a) (move-schedule-before schedule)))
                               (null (gethash (first a) (move-schedule-after schedule))))
                          ;; Lowered GO can leave the same unreachable
                          ;; packet consumer as RETURN-FROM above.
                          (if (eq (second b) :bind-values) 3 2))))
                 (done (and count (nth (1+ count) tail))))
            (when (and (eq (second label) :label)
                       (eq (second done) :label)
                       (eq (third jump) (third done))
                       (null (gethash (first jump) (move-schedule-after schedule)))
                       (null (gethash (first done) (move-schedule-before schedule))))
              ;; Preserve pre-jump moves and every original site ID.
              ;; Preserve the unlabeled dead consumer between two terminal
              ;; blocks. The writer requires a transfer as its last site.
              (when (eq (second a) :jump)
                (setf (car previous) (retarget-branch (car previous) (third a))))
              (when (= count 3) (push b cold))
              (push label cold)
              (push a cold)
              (when (= count 4) (push b cold) (push c cold))
              (setf (car tail) (list (first jump) :inline-keep)
                    (cdr tail) (nthcdr (1+ count) tail))))))
      (setf previous tail tail (cdr tail)))
    (if cold (nconc ops (nreverse cold)) ops)))

(defun x64-rotate-exits (ops schedule regions)
  ;; For a signed exit or an outlined equality exit, a jump over the body
  ;; lets its latch fall through to the original poll and comparison.
  ;; Keep the exit target (including any edge stub) on the final jump.
  (let ((headers (make-hash-table)) inverted)
    (flet ((stationary (id)
             (or (gethash id (move-schedule-before schedule))
                 (gethash id (move-schedule-after schedule)))))
      (dolist (region regions)
        (let ((backs (natural-loop-backedges region)))
          (when (and backs (null (rest backs)))
            (let ((head (first (bb-instructions (natural-loop-header region))))
                  (back (car (last (bb-instructions (arc-from (first backs)))))))
              (when (and head back (eq (instruction-op head) :label)
                         (eq (instruction-op back) :jump))
                (setf (gethash (instruction-id head) headers) (instruction-id back)))))))
      ;; Record only open candidates. Encountering the latch after its
      ;; header proves the body is contiguous in this layout.
      (let ((pending (make-hash-table)))
        (loop for tail on ops for id = (caar tail)
              for back = (gethash id headers)
              for start = (gethash id pending)
              for copied = (eq :copy (second (third start)))
              for kind = (second (if copied (fourth start) (third start))) do
          (when (and back (eq (second (second tail)) :poll)
                     (or (eq (second (third tail)) :exit-ge)
                         (let* ((test (if (eq :copy (second (third tail))) (fourth tail) (third tail)))
                                (cmp (and (eq :branch-real-ge (second test))
                                          (gethash (first test) (move-schedule-comparisons schedule)))))
                           (and cmp (= 3 (assigned-comparison-fixnum-mask cmp))))
                         (and (member (second (third tail)) '(:branch-eq :branch-nil))
                              (eq (second (fourth tail)) :inline-keep)
                              (eq (second (fifth tail)) :label))))
            (setf (gethash back pending) tail))
          (when (member kind '(:exit-ge :branch-real-ge))
            ;; Keep the original exit target, including any edge stub.
            ;; The new body label goes just after the moved jump, before
            ;; any scheduled moves for the first body operation.
            (let ((test (if copied (fourth start) (third start))))
              (when (and (eq (second (first tail)) :jump)
                         (eq (third (first tail)) (third (first start)))
                         (not (stationary id))
                         (null (gethash (first test) (move-schedule-after schedule)))
                         (null (gethash (caar start) (move-schedule-before schedule)))
                         (or (eq (second (second tail)) :label)
                             ;; A TAGBODY can leave an unreachable value
                             ;; binding between the latch and exit label.
                             ;; Both layouts jump over it on every path.
                             (and (eq kind :branch-real-ge)
                                  (eq (second (second tail)) :bind-values)
                                  (eq (second (third tail)) :label))))
                (unless inverted (setf inverted (make-hash-table)))
                (let ((step (egcl.abi::fresh-label)))
                  (setf (gethash (first test) inverted) step
                        (gethash id inverted) step))
                (let ((head (first start)) (poll (second start)) (copy (third start)))
                  (setf (gethash (first head) inverted) :fallthrough
                        (car start) (car tail)
                        (cdr start) (nthcdr (if copied 4 3) start)
                        (car tail) head
                        (cdr tail) (if copied (list* poll copy test (cdr tail))
                                       (list* poll test (cdr tail))))))))
          (when (member kind '(:branch-eq :branch-nil))
            (let* ((head (first start)) (poll (second start)) (test (third start))
                   (skip (fourth start)) (body (fifth start)) (jump (first tail))
                   (exit (if (eq kind :branch-nil) (fourth test) (fifth test))))
              (when (and (eq (second jump) :jump) (eq (third jump) (third head))
                         (not (stationary id)) (not (stationary (first skip)))
                         (null (gethash (first test) (move-schedule-after schedule)))
                         (null (gethash (first head) (move-schedule-before schedule)))
                         (null (gethash (first body) (move-schedule-before schedule))))
                (unless inverted (setf inverted (make-hash-table)))
                (setf (gethash (first head) inverted) :fallthrough
                      (gethash (first test) inverted) (third body)
                      (car start) jump
                      (cdr start) (nthcdr 4 start)
                      (car tail) head
                      (cdr tail) (list* poll test (list (first skip) :jump exit)
                                        (cdr tail)))))))))
    inverted))

(defun lower-double-accumulator (core &optional site operation (definition 0))
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-accumulator nil))
  ;; Preserve the declaration checks before a counted loop. Only the
  ;; original entry can reach the new chunk, with index zero.
  (let* ((ops (core-function-operations core))
         (arity (core-function-arity core)) (h (core-function-homes core))
         (tail ops) (id 0) (chunk (gensym)) (finish (gensym)) (miss (gensym))
         (lo h) (hi (+ h 1)) (flag (+ h 2)) (zero (+ h 3))
         (next (+ h 4)) local literals)
    (labels ((check (ok) (unless ok (return-from lower-double-accumulator nil)))
             (take (kind)
               (let ((row (pop tail))) (check (eq (second row) kind)) row))
             (temporary (home)
               (and (<= arity home) (not (eql local home))))
             (literal (row)
               ;; A packed temporary can be reused by the second
               ;; operation. Keep each invariant in its own rooted home.
               (check (< next egcl.abi::+home-limit+))
               (push (list next (fourth row)) literals)
               (prog1 next (incf next)))
             (new (kind &rest args) (list* (incf id) kind args)))
      (check (and (plusp arity) (not (core-function-minimum core))
                  (not (core-function-rest-p core)) (< zero egcl.abi::+home-limit+)))
      (loop while (and tail (not (member (second (car tail)) '(:constant :copy)))) do
        (check (member (second (pop tail))
                       '(:symbol :fixnum-test :branch-nil :jump :label :call :numeric-failure))))
      ;; A local double accumulator is initialized once before the
      ;; bound. Leave construction in the prefix, including its poll.
      (when (eq (second (car tail)) :constant)
        (let* ((low (take :constant)) (high (take :constant))
               (point (take :poll)) (box (take :words-double)) (copy (take :copy)))
          (declare (ignore point))
          (check (and (every #'temporary (mapcar #'third (list low high box copy)))
                      (equal (cdddr box) (list (third low) (third high)))
                      (eql (fourth copy) (third box))))
          (setf local (third copy))))
      (let* ((bound (take :copy)) (init (take :constant))
             (loop-tail tail) (head (take :label)) (poll (take :poll)) (test (take :exit-ge))
             ;; Direct arithmetic can save its left argument just like
             ;; a linked call. Preserve the copy on the fallback path.
             (arg (and (or site (eq (second (car tail)) :copy)) (take :copy)))
             (factor (and (not site) (eq (second (car tail)) :literal) (pop tail)))
             (call (and site (take :call)))
             (update
               (if site
                   (let ((saved (third arg)))
                     ;; Keep the original call in LOOP-TAIL for all misses.
                     (check (and (eql site (first call)) (= (length call) 6)
                                 (not (member site (core-function-notinline core)))
                                 (eql (fifth call) saved) (<= arity saved)
                                 (not (member saved (list (third bound) (third init))))))
                     (list site operation (third call) (fourth arg) (sixth call)))
                   (let ((row (pop tail)))
                     (when arg
                       (check (and (<= arity (third arg))
                                   (not (member (third arg) (list (third bound) (third init))))
                                   (eql (third arg) (fourth row)))))
                     row)))
             (saved (and (eq (second (car tail)) :copy)
                         (eq (second (second tail)) :literal) (pop tail)))
             (offset (and (eq (second (car tail)) :literal) (pop tail)))
             (adjust (and (member (second (car tail))
                                  '(:add :sub :rational-product :rational-divide))
                          (pop tail)))
             (bias (if offset (literal offset) (fifth adjust)))
             (write (take :copy))
             (limit (third bound)) (i (third init)) (tmp (third update))
             (left (if arg (fourth arg) (fourth update))) (right (fifth update))
             ;; INCF may preserve the value of SETQ in a temporary.
             (copy (third write))
             (acc (if (or (< copy arity) (eql copy local)) copy
                      (let ((store (take :copy)))
                        (check (and (not (member copy (list limit i)))
                                    (eql (fourth store) copy)))
                        (third store))))
             (operand (if (eql left acc) right left))
             (term (if factor (literal factor) operand)))
        (declare (ignore poll))
        (check (if local (eql local acc) (< acc arity)))
        (dolist (row (list arg factor saved offset))
          (when row
            (check (and (temporary (third row)) (not (member (third row) (list i limit)))))))
        (when factor
          (check (and (eql operand (third factor))
                      (or (null arg) (/= (third arg) (third factor))))))
        (when offset
          (check (and adjust (eql (fifth adjust) (third offset))
                      (/= (third offset) (if saved (third saved) tmp)))))
        (check (and (member (second update) '(:add :sub :rational-product :rational-divide))
                    (eql (fourth init) 0) (eql (third test) i) (eql (fourth test) limit)
                    (< (fourth bound) arity) (member acc (list left right))
                    (or factor (< term arity))
                    (temporary limit) (temporary i) (/= limit i)
                    (temporary tmp) (not (member tmp (list limit i)))
                    (eql (fourth write) (third (or adjust update)))))
        (when adjust
          (check (and (if saved
                          (and (eql (fourth saved) tmp) (eql (fourth adjust) (third saved)))
                          (eql (fourth adjust) tmp))
                      (or offset (< bias arity) (eql bias acc))
                      (temporary (third adjust)) (not (member (third adjust) (list limit i))))))
        (let* ((one (take :constant)) (advance (take :add)) (back (take :jump))
               (done (take :label)) (ret (take :return)) (step (third one))
               (body (copy-core-function core)))
          (check (and (eql (fourth one) 1) (temporary step) (not (member step (list limit i)))
                      (eql (third advance) i) (eql (fourth advance) i) (eql (fifth advance) step)
                      (eq (third back) (third head)) (eq (fifth test) (third done))
                      (equal (cdr ret) (list :return acc))
                      (or (null tail) (and (= (length tail) 2)
                                           (eq (second (car tail)) :label)
                                           (equal (cdadr tail) '(:return-saved))))))
          (dolist (op ops) (setf id (max id (first op))))
          (setf (core-function-homes body) next
                (core-function-operations body)
                (append (ldiff ops loop-tail)
                        (loop for (dst index) in (nreverse literals)
                              collect (new :literal dst index))
                        (list (new :constant zero 0) (new :copy lo zero) (new :copy hi zero)
                              (new :label chunk) (new :poll)
                              (apply #'new :double-reduce
                                     (list :scalar (second update)
                                           (cond ((eql acc term) :both)
                                                 ((eql acc right) :right)
                                                 (t :left))
                                           (fourth call) definition (second adjust))
                                     (list flag i lo hi) acc i limit lo hi term
                                     (when (and adjust (/= bias acc)) (list bias)))
                              (new :branch-nil flag miss) (new :branch-eq i limit finish)
                              (new :jump chunk) (new :label finish)
                              (new :words-double acc lo hi) (new :return acc)
                              (new :label miss) (new :branch-eq i zero (third head))
                              (new :words-double acc lo hi))
                        loop-tail))
          body)))))

;; Values in a run are either (:input home) or the zero-based index
;; of an earlier SSE result. Only speculate before the first effect.
(defun lower-double-run (core &optional choice original sampled-site)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-run nil))
  ;; Skip unrelated definitions before allocating the value table.
  (unless (or choice original
              (loop for op in (core-function-operations core)
                    unless (eq (second op) :copy)
                      return (member (second op) '(:add :sub :rational-product :rational-divide))))
    (return-from lower-double-run nil))
  (let* ((ops (core-function-operations core)) (tail ops)
         (arity (core-function-arity core)) (homes (core-function-homes core))
         (values (make-array homes :initial-element nil))
         (body (copy-core-function core)) (id 0) (next (1+ homes)) slot
         (slow (gensym)) (n 0) inputs steps pairs boxes fast projected)
    (labels ((decline () (return-from lower-double-run nil))
             (emit (kind &rest args) (push (list* (incf id) kind args) fast))
             (source (h)
               (or (aref values h)
                   (when (< h arity)
                     (pushnew h inputs)
                     (list :input h))
                   (decline)))
             (bind (h value)
               (when (or (< h arity) (aref values h)) (decline))
               (setf (aref values h) value))
             (words (index)
               (or (assoc index pairs)
                   (car (push (list index (prog1 next (incf next))
                                   (prog1 next (incf next))) pairs))))
             (materialize (h)
               (let ((v (aref values h)))
                 (cond ((null v))
                       ((consp v) (emit :copy h (second v)))
                       ((assoc v boxes) (emit :copy h (cdr (assoc v boxes))))
                       (t (let ((pair (words v)))
                            (emit :poll)
                            (emit :words-double h (second pair) (third pair))
                            (push (cons v h) boxes))))
                 ;; A materialized home stays live until its last alias.
                 (when v (setf (aref values h) :boxed)))))
      (when original
        ;; Only a leading guarded call followed by pure arithmetic.
        ;; A miss runs the unflattened caller with untouched arguments.
        (loop for op = (car tail) while (eq (second op) :copy)
              do (bind (third op) (source (fourth op))) (pop tail))
        (unless (eq (second (car tail)) :inline-guard) (decline))
        (setf slot (third (pop tail))))
      (when choice
        ;; One pure operation on each edge writes the same join home.
        ;; Only the taken arm executes, including its operand checks.
        (when (or (core-function-minimum core) (core-function-rest-p core)
                  (< (length ops) 10)) (decline))
        (let* ((test (pop tail)) (yes (pop tail)) (left (pop tail)) (jump (pop tail))
               (other (pop tail)) (no (pop tail)) (right (pop tail)) (join (pop tail))
               (flag (third test)) (home (third left)))
          (unless (and (eq (second test) :branch-nil) (< flag arity)
                       (eq (second jump) :jump)
                       (equal (cdr other) (list :label (fourth test)))
                       (equal (cdr join) (list :label (third jump)))
                       (eq (second left) :copy) (eql home (third right))
                       (eq (second right) :copy))
            (decline))
          (flet ((arm (op write)
                   (unless (and (member (second op) '(:add :sub :rational-product :rational-divide))
                                (>= (third op) arity) (eql (third op) (fourth write)))
                     (decline))
                   (list (second op) (source (fourth op)) (source (fifth op)))))
            (pushnew flag inputs)
            (push (list :choice flag (arm yes left) (arm no right)) steps)
            (bind home n)
            (incf n))))
      (loop while tail for op = (car tail) do
        (case (second op)
          (:copy (bind (third op) (source (fourth op))))
          ((:add :sub :rational-product :rational-divide)
           (when (>= n 7) (decline))
           (push (list (second op) (source (fourth op)) (source (fifth op))) steps)
           (bind (third op) n)
           (incf n))
          (otherwise (return)))
        (pop tail))
      (when original
        (unless (and (null (cdr tail)) (eq (second (car tail)) :return)
                     (= 3 (length (car tail))) (integerp (aref values (third (car tail)))))
          (decline))
        (setf ops (core-function-operations original)))
      (when choice
        ;; Keep the implicit DEFUN landing only in the original body.
        (unless (and (eq (second (car tail)) :return)
                     (or (null (cdr tail))
                         (and (= (length tail) 3) (eq (second (second tail)) :label)
                              (equal (cdr (third tail)) '(:return-saved)))))
          (decline))
        (setf tail (list (car tail))))
      ;; A resident DEFUN keeps its implicit BLOCK landing after the
      ;; return. Leave it to the original body when nothing jumps to it.
      (let ((landing (last tail 2)))
        (when (and (not choice) (cddr tail)
                   (eq (second (first landing)) :label)
                   (equal (cdr (second landing)) '(:return-saved))
                   (eq (second (car (last tail 3))) :return)
                   (not (loop for op in ops
                              thereis (and (not (eq op (first landing)))
                                           (member (third (first landing)) (cddr op))))))
          (setf tail (butlast tail 2))))
      (unless (and (plusp n) tail (<= (length tail) 16)) (decline))
      (dolist (op ops) (when (> (first op) id) (setf id (first op))))
      ;; Forward tagged halves across unrelated calls and packet binds.
      ;; Only a real escape (including an argument or result) needs a box.
      (dolist (op tail)
        (let ((kind (second op)))
          (unless (member kind '(:call :save-call :forward-call :return :return-saved
                                 :bind-values :copy :poll :double-low :double-high))
            (decline))
          (multiple-value-bind (reads dst outs)
              (egcl.abi::decode-operands (egcl.abi::core-contract kind) (cddr op) homes)
            (when (or (and dst (or (< dst arity) (aref values dst)))
                      (some (lambda (h) (or (< h arity) (aref values h))) outs))
              (decline))
            (let ((v (and reads (aref values (first reads)))))
              (cond ((and (eq kind :copy) (integerp v)) (bind dst v))
                    ((and (member kind '(:double-low :double-high)) (integerp v))
                     (let ((pair (words v)))
                       (setf projected t)
                       (emit :copy dst (if (eq kind :double-low) (second pair) (third pair)))))
                    (t (dolist (h reads)
                         (unless (eq (aref values h) :boxed) (materialize h)))
                       (apply #'emit kind (cddr op))))))))
      (unless (and pairs (or projected (> n 1))
                   (<= next egcl.abi::+home-limit+))
        (decline))
      (setf pairs (nreverse pairs))
      (let* ((outputs (cons homes (loop for pair in pairs append (cdr pair))))
             ;; Only a sampled straight-line leaf can resume at its
             ;; original first operation with the original frame extent.
             (recovery (and sampled-site (not (or choice original slot
                                                   (core-function-minimum core)
                                                   (core-function-rest-p core)))
                            (null (cdr tail)) (eq (second (car tail)) :return)
                            (list homes (caar ops) sampled-site)))
             (run (list* (if recovery (caar ops) (incf id)) :double-run
                         (list* (nreverse steps) (mapcar #'first pairs)
                                (cond (recovery (list nil recovery)) (slot (list slot))))
                         outputs inputs)))
        (setf (core-function-homes body) next
              (core-function-operations body)
              (if recovery
                  (cons run (nreverse fast))
                  (append (list run (list (incf id) :branch-nil homes slow))
                          (nreverse fast) (list (list (incf id) :label slow)) ops))))
      body)))
