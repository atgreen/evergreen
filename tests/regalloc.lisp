;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun check-move-order (pairs)
  (let ((state (make-hash-table :test #'equal)))
    (dolist (pair pairs)
      (dolist (x pair) (setf (gethash x state) x)))
    (dolist (move (parallel-moves pairs))
      (setf (gethash (first move) state) (gethash (second move) state)))
    (loop for (dst src) in pairs do (assert (equal src (gethash dst state))))))

(check-move-order '((a b) (b a) (c b) (d e) (e f) (f d)))
(check-move-order '(((1) (2)) ((2) (3)) ((3) (1))))
(check-move-order '((b b) (a b)))

(dolist (target '(:x64 :arm64))
  (let ((bank (subseq (register-bank target) 0 2)))
    (dolist (core (benchmark-cores))
      (let* ((g (build-ssa core 100 1))
             (plan (allocate-registers g target :bank bank)))
        (verify-register-plan g plan)
        (loop for p in (register-plan-placements plan)
              for op = (ssa-node-op (placement-node p))
              do (loop for loc across (placement-before p)
                       when (eq (first loc) :reg)
                         do (assert (member (second loc) bank)))
                 (when (eq op :call)
                   (assert (every (lambda (x) (or (null x) (eq (car x) :slot)))
                                  (placement-after p)))))))
    (let* ((core (test-core 2 6
                   '((1 :add 2 0 1)
                     (2 :constant 3 4)
                     (3 :add 4 2 3)
                     (4 :call 5 0 0 1)
                     (5 :poll)
                     (6 :add 2 2 5)
                     (7 :return 2))))
           (g (build-ssa core 15 1))
           (plan (allocate-registers g target :bank bank))
           (steps (register-plan-placements plan)))
      (assert (eq :reg (car (aref (placement-after (first steps)) 2))))
      (assert (equal '(:imm 4) (placement-result (second steps))))
      (assert (equal '(:slot 2) (aref (placement-before (fourth steps)) 2)))
      (assert (find '(:slot 2) (placement-moves (sixth steps)) :key #'second :test #'equal))
      (assert (equal '(:slot 4) (aref (placement-before (fifth steps)) 4)))
      (assert (handler-case (progn (allocate-registers g target :bank '(0 1)) nil)
                (error () t))))))
(format t "Split live ranges and parallel moves passed.~%")

;; The caller's only copy of a list crosses an allocating call. Use the
;; returned cell as a visible effect, then take a numeric guard after GC.
(egcl.abi::save-test "ALLOCATE-ONCE" 60 1 0 2
                     '((1 :poll) (2 :constant 0 1) (3 :cons 1 0 0) (4 :return 1)))
(let* ((ops '((1 :constant 1 0)
              (2 :copy 2 0)
              (3 :call 3 0)
              (4 :cons-ref 4 2 1)
              (5 :cons-ref 5 3 1)
              (6 :add 6 4 5)
              (7 :return 6)))
       (core (test-core 1 7 ops)))
  (egcl.abi::save-test "AFTER-GC" 61 1 1 7 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "AFTER-GC-SPLIT"
             (specialize core 61 1 nil :bank '(7 6))))

(let* ((g (build-ssa (test-core 2 3 '((1 :add 2 0 1) (2 :return 2))) 11 1))
       (plan (allocate-registers g :x64 :bank '(2 3))))
  (verify-register-plan g plan)
  (pop (placement-moves (first (register-plan-placements plan))))
  (assert (handler-case (progn (verify-register-plan g plan) nil) (error () t))))

;; A mask bounds the result even when the counter grows on every backedge.
;; A copied argument remains speculative. Reassigning that home on a path
;; reaching the join invalidates the vector proof.
(let* ((core (test-core 2 6
               '((1 :constant 2 0)
                 (2 :label top)
                 (3 :exit-ge 2 0 stop)
                 (4 :constant 3 7)
                 (5 :logand 4 2 3)
                 (6 :aref 5 1 4)
                 (7 :constant 3 1)
                 (8 :add 2 2 3)
                 (9 :jump top)
                 (10 :label stop)
                 (11 :return 2))))
       (g (build-ssa core 102 1))
       (guards (entry-guards g))
       (facts (flow-facts g guards nil)))
  (assert (equal (aref guards 1) '(:vector . 8)))
  (assert (equal (aref (aref facts 5) 4) '(0 . 7)))
  (assert (equal (aref (aref facts 7) 2) (cons 0 (1- +fix-high+))))
  (assert (equal (aref (aref facts 2) 2) (cons 0 +fix-high+)))
  (setf (core-function-operations core)
        (append (subseq (core-function-operations core) 0 8)
                '((12 :copy 1 5))
                (nthcdr 8 (core-function-operations core))))
  (let ((changed (build-ssa core 102 2)))
    (assert (null (aref (aref (flow-facts changed guards nil) 5) 1)))))

(dolist (case '((:add 4611686018427387903 1 nil)
                (:sub -4611686018427387904 1 nil)
                (:sub 4611686018427387903 -1 nil)
                (:add -4611686018427387904 -1 nil)
                (:add 4611686018427387902 1 t)
                (:sub -4611686018427387903 1 t)))
  (destructuring-bind (op a b safe) case
    (assert (eq safe (nth-value 1 (numeric-range op (cons a a) (cons b b)))))))

;; A FUNCTION declaration gives no numeric or vector entry guard.
(let* ((s (new-session)) (w (session-world s))
       (core (with-input-from-string (in "(defun callback (p) (declare (type function p)) p)")
               (lower-seed s (read-target w in) nil))))
  (assert (equalp #(nil) (entry-guards (build-ssa core 216 1)))))

;; Declarations guide specialization. Even out-of-range tagged inputs must
;; recover at the entry PC before using those facts to remove guards.
(let* ((s (new-session)) (w (session-world s))
       (core (with-input-from-string (in "
          (defun bounded (x xs)
            (declare (type (integer -2 2) x) (type (simple-vector 5) xs))
            (aref xs (+ x 2)))")
               (lower-seed s (read-target w in) nil)))
       (plan (entry-guards (build-ssa core 216 1))))
  (assert (equalp plan #((-2 . 2) (:vector . 5))))
  (egcl.abi::save-test "BOUNDED-PADDED" 216 1 2 (+ 2 (core-function-homes core))
                       (core-function-operations core))
  (egcl.abi::save-test "BOUNDED" 216 1 2 (core-function-homes core)
                       (core-function-operations core))
  (save-body (pathname (second sb-ext:*posix-argv*)) "BOUNDED-SPEC"
             (specialize core 216 1 nil))
  ;; A free declaration for B must neither allocate a home nor constrain A.
  (let ((free (with-input-from-string (in "(defun free (a) (declare (type fixnum b)) a)")
                (lower-seed s (read-target w in) nil))))
    (assert (= 1 (core-function-homes free)))
    (assert (equalp #(nil) (entry-guards (build-ssa free 217 1)))))
  (dolist (source '("(defun invalid (a) (declare (type fixnum 42)) a)"
                    "(defun invalid (a) (declare (type (integer 3 2) a)) a)"
                    "(defun invalid (a) (declare (type (simple-vector -1) a)) a)"))
    (assert (handler-case (with-input-from-string (in source)
                            (lower-seed s (read-target w in) nil) nil)
              (error () t)))))

;; The overflowing instruction may already have overwritten an operand.
;; Compare all results and the exact deopt count with the untouched baseline.
(let* ((s (new-session)) (w (session-world s)))
  (with-input-from-string (in "
      (defun plus-two (x y) (+ x y))
      (defun minus-two (x y) (- x y))
      (defun plus-neg (x) (+ x -1))
      (defun minus-neg (x) (- x -1))
      (defun double-it (x) (+ x x))
      (defun saved-lhs (x) (+ x (+ 2 (setf x 4))))
      (defun nested (n)
        (let ((sum 0))
          (dotimes (i n sum)
            (dotimes (j n) (setf sum (+ sum j))))))")
    (loop for id from 301 for form = (read-target w in nil nil)
          for core = (and form (lower-seed s form nil))
          for name = (and core (symbol-name (core-function-name core))) while core
          do (egcl.abi::save-test name id 1 (core-function-arity core)
                                  (core-function-homes core) (core-function-operations core))
             (save-body (pathname (second sb-ext:*posix-argv*)) (concatenate 'string name "-HOT")
                        (specialize core id 1 nil)))))

(let* ((core (third (benchmark-cores)))
       (g (build-ssa core 102 1))
       (plan (allocate-registers g :x64)))
  (assert (equal (symbol-name (core-function-name core)) "BENCH-ARITHMETIC"))
  (dolist (*loop-copies* '(1 2 4 8))
    (dolist (*poll-each-copy* '(t nil))
      (let* ((order (emission-order plan))
             (polls (loop for (p index mode) in order
                          count (and (eq :poll (ssa-node-op (placement-node p)))
                                     (not (eq mode :shuffle))))))
        (assert (= polls (if *poll-each-copy* *loop-copies* 1)))
        (assert (= *loop-copies* (count :exit-ge order
                                        :key (lambda (entry)
                                               (ssa-node-op (placement-node (car entry)))))))))
    (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "UNROLL-~D" *loop-copies*)
               (specialize core 102 1 nil))))

;; A counter rewrite, a non-unit step, or a changed limit invalidates
;; the distance proof even if the rest of the loop has the same shape.
(flet ((group-p (body)
         (let* ((core (test-core 2 3
                        (append '((1 :label head) (2 :poll) (3 :exit-ge 0 1 end))
                                body '((8 :jump head) (9 :label end) (10 :return 0)))))
                (plan (allocate-registers (build-ssa core 400 1) :x64)))
           (find :group (emission-order plan) :key #'third))))
  (assert (group-p '((4 :constant 2 1) (5 :add 0 0 2))))
  (assert (not (group-p '((4 :constant 2 2) (5 :add 0 0 2)))))
  (assert (not (group-p '((4 :constant 2 1) (5 :add 0 0 2) (6 :copy 1 2)))))
  (assert (not (group-p '((4 :constant 2 1) (5 :add 0 0 2) (6 :add 0 0 2))))))

;; A dead call argument can flow straight from its incoming register.
;; A live-through one must have a writable home for the callee's polls.
(let* ((core (test-core 2 3 '((1 :call 2 0 1 0) (2 :return 0 2))))
       (g (progn (setf (core-function-recovery core) nil) (build-ssa core 157 1)))
       (plan (verify-register-plan g (allocate-registers g :x64)))
       (call (first (register-plan-placements plan))))
  (assert (equal (placement-inputs call) '((:reg 6) (:reg 7))))
  (assert (equal (placement-moves call) '(((:slot 0) (:reg 7)))))
  (assert (equal (aref (placement-after call) 0) '(:slot 0)))
  (assert (null (aref (placement-after call) 1)))
  (setf (placement-moves call) nil)
  (assert (handler-case (progn (verify-register-plan g plan) nil) (error () t))))

;; Force three two-register cycles and a collection before returning.
(egcl.abi::save-test "SIX" 158 1 6 6 '((1 :poll) (2 :return 0 1 2 3 4 5)))
(let* ((ops '((1 :forward-call nil 0 1 0 3 2 5 4)))
       (core (test-core 6 6 ops)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "SWAP-SIX" 159 1 6 6 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "SWAP-SIX-T2"
             (specialize core 159 1 nil)))

(let* ((ops '((1 :save-values 0 1 2 3) (2 :save-values)
              (3 :save-values 4 5) (4 :combine-values 3 0) (5 :return-saved)))
       (core (test-core 6 6 ops))
       (g (build-ssa core 160 1))
       (combine (fourth (graph-nodes g))))
  (assert (= 3 (frame-state-depth (ssa-node-before combine))))
  (assert (= 1 (frame-state-depth (ssa-node-after combine))))
  (egcl.abi::save-test "COMBINE-SIX" 160 1 6 6 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "COMBINE-SIX-T2"
             (specialize core 160 1 nil)))

(let ((ops '((1 :constant 1 16)
             (2 :cons 2 0 1)
             (3 :car 3 2)
             (4 :return 2 3))))
  (egcl.abi::save-test "STACK-ONLY" 46 1 1 4 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "STACK-ONLY-T2"
             (specialize (test-core 1 4 ops) 46 1 nil)))

;; Only the suspended caller retains the new pair during the T1 poll.
(let* ((ops '((1 :cons 2 0 1)
              (2 :call 3 0 0 1 0 1 0 1)
              (3 :car 4 2)
              (4 :cdr 5 2)
              (5 :return 2 4 5)))
       (core (test-core 2 6 ops)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "LIVE-PAIR" 161 1 2 6 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "LIVE-PAIR-T2"
             (specialize core 161 1 nil)))

;; A T1 callee returns more values than a frame has tagged homes.
(let* ((ops '((1 :save-call nil 0 0)
              (2 :nil 1)
              (3 :label head)
              (4 :pop-value 2 3)
              (5 :branch-nil 3 done)
              (6 :cons 1 2 1)
              (7 :poll)
              (8 :jump head)
              (9 :label done)
              (10 :bind-values)
              (11 :return 1)))
       (core (test-core 1 4 ops))
       (g (build-ssa core 162 1)))
  (assert (equal ops (allocated-core g)))
  (dolist (target '(:x64 :arm64))
    (verify-register-plan g (allocate-registers g target)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "DRAIN" 162 1 1 4 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "DRAIN-T2"
             (specialize core 162 1 nil)))

;; Keep the result packet suspended through every traversal backedge.
(let* ((ops '((1 :save-values)
              (2 :label head)
              (3 :extend-values 0 0)
              (4 :branch-nil 0 done)
              (5 :poll)
              (6 :jump head)
              (7 :label done)
              (8 :return-saved)))
       (core (test-core 1 1 ops))
       (g (build-ssa core 163 1)))
  (assert (equal ops (allocated-core g)))
  (assert (= 1 (frame-state-depth (ssa-node-before (fifth (graph-nodes g))))))
  (dolist (target '(:x64 :arm64))
    (verify-register-plan g (allocate-registers g target)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "VALUES-LIST" 163 1 1 1 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "VALUES-LIST-T2"
             (specialize core 163 1 nil)))

;; Four leading arguments put the last one in the saved packet's tail
;; before the first list element is appended.
(let* ((s (new-session)) (w (session-world s))
       (slots (list (cons (target-symbol w nil "SIX") 0))))
  (with-input-from-string (in "
      (defun spread-values (x xs) (apply #'values x 1 2 x xs))
      (defun spread-six (x xs) (apply #'six x 1 2 x xs))")
    (loop for id from 164 for form = (read-target w in nil nil)
          while form
          do (let* ((core (lower-seed s form slots))
                    (name (symbol-name (core-function-name core))))
               (egcl.abi::save-test name id 1 2 (core-function-homes core)
                                    (core-function-operations core))
               (save-body (pathname (second sb-ext:*posix-argv*))
                          (concatenate 'string name "-T2")
                          (specialize core id 1 nil))))))

;; Cross the stack padding and signed-immediate boundaries. The caller
;; reverses arguments so words must move between registers and the stack.
(loop for n in '(7 8 127 128 255 256)
      for first-id from 500 by 3
      for inputs = (loop for i below n collect i)
      do (flet ((fixture (kind id ops)
                  (let ((name (format nil "~A-~D" kind n))
                        (core (test-core n n ops)))
                    (setf (core-function-recovery core) nil)
                    (egcl.abi::save-test name id 1 n n ops)
                    (save-body (pathname (second sb-ext:*posix-argv*))
                               (concatenate 'string name "-T2")
                               (specialize core id 1 nil)))))
           (fixture "WIDE" first-id `((1 :poll) (2 :return ,@inputs)))
           (fixture "DIRECT" (1+ first-id)
                    `((1 :save-call nil 0 ,@(reverse inputs)) (2 :return-saved)))
           (fixture "PACKED" (+ first-id 2)
                    `((1 :save-values ,@(reverse inputs)) (2 :combine-values 1 0)
                      (3 :return-saved)))))

;; Stack width alone cannot distinguish seven arguments from 257.
(egcl.abi::save-test "SEVEN-PADDED" 700 1 7 257 '((1 :poll) (2 :return 0)))
(loop for n in '(257 513 1024)
      for id from 700
      for inputs = (loop for i below n collect i)
      do (let* ((ops `((1 :poll) (2 :return ,@inputs)))
                (core (test-core n n ops))
                (name (format nil "VECTOR-~D" n)))
           (egcl.abi::save-test name id 1 n n ops)
           (save-body (pathname (second sb-ext:*posix-argv*))
                      (concatenate 'string name "-T2") (specialize core id 1 nil))))
;; No source variable survives the call. The vector must keep the moved
;; element in the first chunk in sync with the remaining source packets.
(let* ((s (new-session)) (w (session-world s))
       (slots (list (cons (target-symbol w nil "DESTINATION") 0)))
       (core (with-input-from-string (in (format nil
                    "(defun pack (x) (multiple-value-call #'destination
                      (values 0 1 2 3 4 5 x) (values) (values ~{~D ~} x)))"
                    (loop for i from 7 below 256 collect i)))
               (lower-seed s (read-target w in) slots))))
  (egcl.abi::save-test "PACK" 704 1 1 (core-function-homes core)
                       (core-function-operations core))
  (save-body (pathname (second sb-ext:*posix-argv*)) "PACK-T2"
             (specialize core 704 1 nil)))

;; Install between OBSERVE-UNWIND and LEAVE-BOUND. The outer cleanup
;; must see its own binding after THROW crosses this optimized frame.
(let* ((ops '((1 :constant 1 99) (2 :bind-special 1 0)
              (3 :save-call nil 6 0) (4 :unbind-special) (5 :return-saved)))
       (core (test-core 1 2 ops)))
  (egcl.abi::save-test "BOUND-RELAY" 705 1 1 2 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "BOUND-RELAY-T2"
             (specialize core 705 1 nil)))

(let ((s (new-session)))
  (dolist (args '("x &aux x" "x &aux (y 1 2)" "x &aux &aux" "&aux (t 3)"
                  "x &optional x" "&optional (x 1 x)" "&optional (x 1 p) &aux p"
                  "&optional (x 1 nil)" "&optional (x 1 p 3)" "&optional &optional"))
    (with-input-from-string (in (format nil "(defun invalid (~A) 0)" args))
      (let ((form (read-target (session-world s) in)))
        (assert (handler-case (progn (lower-seed s form nil) nil)
                  (error () t)))))))

;; Expose normalized input homes directly, before Lisp default forms.
(let* ((ops '((1 :poll) (2 :return 257 0 6 255 256)))
       (core (test-core 258 258 ops))
       (path (pathname (second sb-ext:*posix-argv*))))
  (setf (core-function-minimum core) 1)
  (save-body path "RANGE" (egcl.abi::emit-baseline 706 1 258 258 ops 1))
  (save-body path "RANGE-T2" (specialize core 706 1 nil))
  (setf (core-function-minimum core) 2)
  (save-body path "OTHER-RANGE" (specialize core 706 1 nil)))

(let* ((s (new-session)) (w (session-world s))
       (path (pathname (second sb-ext:*posix-argv*))))
  (with-input-from-string (in "
    (defun rest-all (&rest xs) xs)
    (defun rest-seven (a b c d e f g &rest xs) (values g xs))")
    (loop for id from 707 for form = (read-target w in nil nil) while form
          do (let ((core (lower-seed s form nil)) (name (symbol-name (second form))))
               (save-body path name (compile-seed s form nil id 1))
               (save-body path (concatenate 'string name "-T2")
                          (specialize core id 1 nil)))))
  (dolist (args '("&rest" "&rest a b" "&rest &optional" "x &rest x" "&rest (x)"))
    (with-input-from-string (in (format nil "(defun invalid (~A) 0)" args))
      (let ((form (read-target w in)))
        (assert (handler-case (progn (lower-seed s form nil) nil)
                  (error () t)))))))
