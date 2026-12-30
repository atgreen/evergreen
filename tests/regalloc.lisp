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
             (forced-t2 core 61 1 :bank '(7 6))))

(dolist (case '((:add 4611686018427387903 1 nil)
                (:sub -4611686018427387904 1 nil)
                (:sub 4611686018427387903 -1 nil)
                (:add -4611686018427387904 -1 nil)
                (:add 4611686018427387902 1 t)
                (:sub -4611686018427387903 1 t)))
  (destructuring-bind (op a b safe) case
    (assert (eq safe (nth-value 1 (numeric-range op (cons a a) (cons b b)))))))

;; Declarations guide specialization. Even out-of-range tagged inputs must
;; recover at the entry PC before using those facts to remove guards.
(let* ((s (new-session)) (w (session-world s))
       (core (with-input-from-string (in "
          (defun bounded (x xs)
            (declare (type (integer -2 2) x) (type (simple-vector 5) xs))
            (aref xs (+ x 2)))")
               (lower-seed s (read-target w in) nil))))
  (egcl.abi::save-test "BOUNDED-PADDED" 216 1 2 (+ 2 (core-function-homes core))
                       (core-function-operations core))
  (egcl.abi::save-test "BOUNDED" 216 1 2 (core-function-homes core)
                       (core-function-operations core))
  (save-body (pathname (second sb-ext:*posix-argv*)) "BOUNDED-SPEC"
             (forced-t2 core 216 1))
  ;; A free declaration for B must neither allocate a home nor constrain A.
  (let ((free (with-input-from-string (in "(defun free (a) (declare (type fixnum b)) a)")
                (lower-seed s (read-target w in) nil))))
    (assert (= 1 (core-function-homes free))))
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
                        (forced-t2 core id 1)))))

;; Force three two-register cycles and a collection before returning.
(egcl.abi::save-test "SIX" 158 1 6 6 '((1 :poll) (2 :return 0 1 2 3 4 5)))
(let* ((ops '((1 :forward-call nil 0 1 0 3 2 5 4)))
       (core (test-core 6 6 ops)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "SWAP-SIX" 159 1 6 6 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "SWAP-SIX-T2"
             (forced-t2 core 159 1)))

(let* ((ops '((1 :save-values 0 1 2 3) (2 :save-values)
              (3 :save-values 4 5) (4 :combine-values 3 0) (5 :return-saved)))
       (core (test-core 6 6 ops)))
  (egcl.abi::save-test "COMBINE-SIX" 160 1 6 6 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "COMBINE-SIX-T2"
             (forced-t2 core 160 1)))

(let ((ops '((1 :constant 1 16)
             (2 :cons 2 0 1)
             (3 :car 3 2)
             (4 :return 2 3))))
  (egcl.abi::save-test "STACK-ONLY" 46 1 1 4 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "STACK-ONLY-T2"
             (forced-t2 (test-core 1 4 ops) 46 1)))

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
             (forced-t2 core 161 1)))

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
       (core (test-core 1 4 ops)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "DRAIN" 162 1 1 4 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "DRAIN-T2"
             (forced-t2 core 162 1)))

;; Keep the result packet suspended through every traversal backedge.
(let* ((ops '((1 :save-values)
              (2 :label head)
              (3 :extend-values 0 0)
              (4 :branch-nil 0 done)
              (5 :poll)
              (6 :jump head)
              (7 :label done)
              (8 :return-saved)))
       (core (test-core 1 1 ops)))
  (setf (core-function-recovery core) nil)
  (egcl.abi::save-test "VALUES-LIST" 163 1 1 1 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "VALUES-LIST-T2"
             (forced-t2 core 163 1)))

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
                          (forced-t2 core id 1))))))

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
                               (forced-t2 core id 1)))))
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
                      (concatenate 'string name "-T2") (forced-t2 core id 1))))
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
             (forced-t2 core 704 1)))

;; Install between OBSERVE-UNWIND and LEAVE-BOUND. The outer cleanup
;; must see its own binding after THROW crosses this optimized frame.
(let* ((ops '((1 :constant 1 99) (2 :bind-special 1 0)
              (3 :save-call nil 6 0) (4 :unbind-special) (5 :return-saved)))
       (core (test-core 1 2 ops)))
  (egcl.abi::save-test "BOUND-RELAY" 705 1 1 2 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "BOUND-RELAY-T2"
             (forced-t2 core 705 1)))

(let ((s (new-session)))
  (dolist (args '("x &aux (y 1 2)" "x &aux &aux" "&aux (t 3)"
                  "x &optional x" "&optional (x 1 x)" "&optional (x 1 p) &rest p"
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
  (save-body path "RANGE-T2" (forced-t2 core 706 1))
  (setf (core-function-minimum core) 2)
  (save-body path "OTHER-RANGE" (forced-t2 core 706 1)))

(let* ((s (new-session)) (w (session-world s))
       (path (pathname (second sb-ext:*posix-argv*))))
  (with-input-from-string (in "
    (defun rest-all (&rest xs) xs)
    (defun rest-seven (a b c d e f g &rest xs) (values g xs))")
    (loop for id from 707 for form = (read-target w in nil nil) while form
          do (let ((core (lower-seed s form nil)) (name (symbol-name (second form))))
               (save-body path name (compile-seed s form nil id 1))
               (save-body path (concatenate 'string name "-T2")
                          (forced-t2 core id 1)))))
  (dolist (args '("&rest" "&rest a b" "&rest &optional" "x &rest x" "&rest (x)"))
    (with-input-from-string (in (format nil "(defun invalid (~A) 0)" args))
      (let ((form (read-target w in)))
        (assert (handler-case (progn (lower-seed s form nil) nil)
                  (error () t)))))))
