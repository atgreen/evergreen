;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)
(defun save-test (file definition revision arity homes operations &optional minimum rest-p)
  (with-open-file (out (merge-pathnames file (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output
                       :if-exists :supersede)
    (write-sequence (emit-baseline definition revision arity homes operations minimum rest-p) out)))

;; Reusing a dead temporary does not keep the preceding predicate live.
;; A read at a label can observe either lifetime, so keep both in that case.
(let ((ops '((1 :symbol 1 0) (2 :tag-test 2 0 1 :character) (3 :branch-nil 2 miss)
             (4 :symbol 2 0) (5 :fixnum-test 1 0 2 1 9) (6 :branch-nil 1 miss)
             (7 :return 0) (8 :label miss) (9 :return 0))))
  (assert (= 6 (hash-table-count (t1-type-branches ops 3))))
  (dolist (h '(1 2))
    (let ((other (copy-tree ops)))
      (setf (third (car (last other))) h)
      (assert (null (t1-type-branches other 3))))))

(save-test "TYPE-BRANCH" 1793 1 3 5
           '((1 :symbol 3 0) (2 :fixnum-test 4 0 3 -4 3) (3 :branch-nil 4 miss)
             (4 :return 1) (5 :label miss) (6 :return 2)))

;; Force a dense exit before the branch with a boolean unrelated to the
;; original input. Repeating the predicate would give the wrong answer.
(let ((selected (make-hash-table)))
  (setf (gethash 3 selected) t)
  (dolist (truth '(nil t))
    (with-open-file (out (merge-pathnames (if truth "TYPE-TRUE" "TYPE-FALSE")
                                         (pathname (second sb-ext:*posix-argv*)))
                         :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
      (write-sequence
       (emit-baseline 1793 1 3 5
                      (list (if truth '(1 :constant 4 1) '(1 :nil 4))
                            '(3 :copy 3 0) '(4 :return 2))
                      nil nil selected
                      (lambda (op c load store)
                        (declare (ignore op load store))
                        (octets c #x49 #xff #x47 +exec-deopts+
                                  #x4d #x8d #x5f +exec-deopts+ #xe9)
                        (reference c 4 3)))
       out))))

;; The first binding is at byte zero. A second mark must still fail,
;; and a distinct uninterned symbol must remain unresolved.
(let ((code (make-body-code)) (label (make-symbol "L")))
  (mark-label code label)
  (octets code 0)
  (assert (handler-case (progn (mark-label code label) nil) (error () t)))
  (assert (eql 0 (gethash label (body-code-labels code))))
  (reference code 0 (make-symbol "L"))
  (assert (handler-case (progn (finish-object code 1 1 0 0 0) nil)
            (error (e) (search "Undefined label" (princ-to-string e))))))

;; Include both endpoint parities and both transitions in the entry
;; clear. The odd case includes an optional argument and its tagged count.
(loop for n in '(3 4 5) do
  (save-test (format nil "EVEN-CLEAR-~D" n) 599 1 2 (+ 2 n)
             `((1 :poll) (2 :return 0 1 2 ,(+ 1 n)))))
(loop for n in '(4 5 6 7 8 9 382 383 384 385 1021) do
  (save-test (format nil "CLEAR-~D" n) 600 1 3 (+ 3 n)
             `((1 :poll) (2 :return 0 1 2 3 ,(+ 2 n))) 1))
(save-test "THREAD-RETURN" 602 1 0 2
           '((1 :environment 0) (2 :poll) (3 :constant 1 99) (4 :return 0 1)))
;; While parked, only the dynamic binding and saved value packet keep
;; operands 2 and 3 alive. Collect again before consuming the worker result.
(save-test "THREAD-PARK" 604 1 4 6
           '((1 :bind-special 2 0) (2 :save-values 3)
             (3 :process-env 4 31 0) (4 :constant 0 0)
             (5 :constant 2 0) (6 :constant 3 0)
             (7 :poll) (8 :poll) (9 :process-env 4 32)
             (10 :read-special 2 0) (11 :unbind-special)
             (12 :bind-values 3) (13 :read-special 5 0)
             (14 :return 1 2 3 4 5)))
;; Force GC with a queued closure, a parked worker and a completed result.
;; Threads run in parallel, so yield until the worker's status is final.
(save-test "TEAM-PARK" 607 1 4 8
           '((1 :bind-special 2 0) (2 :save-values 3)
             (3 :constant 4 1) (4 :process-env 5 33 4 0 1)
             (5 :constant 0 0) (6 :constant 2 0) (7 :constant 3 0)
             (8 :constant 4 6) (9 :process-env 6 33 4) (10 :poll)
             (11 :process-env 6 33 4) (12 :poll) (13 :poll)
             (14 :label wait) (15 :constant 4 2) (16 :process-env 6 33 4 5)
             (17 :constant 4 0) (18 :branch-eq 6 4 again) (19 :jump joined)
             (20 :label again) (21 :constant 4 6) (22 :process-env 6 33 4)
             (23 :poll) (24 :jump wait) (25 :label joined)
             (26 :constant 4 5) (27 :process-env 4 33 4 5)
             (28 :read-special 2 0) (29 :unbind-special)
             (30 :bind-values 3) (31 :read-special 7 0)
             (32 :return 1 2 3 4 7)))
;; Both fibers must yield once before either can finish. GC at every
;; poll moves the two environments across carrier and sibling execution.
(save-test "FIBER-PAIR" 609 1 2 8
           '((1 :constant 2 13) (2 :constant 3 524288)
             (3 :process-env 4 33 2 0 2 3) (4 :process-env 5 33 2 1 2 3)
             (5 :constant 0 0) (6 :constant 1 0)
             (7 :constant 2 6) (8 :process-env 6 33 2) (9 :poll)
             (10 :process-env 6 33 2) (11 :poll) (12 :poll)
             (13 :constant 2 5) (14 :process-env 6 33 2 4)
             (15 :process-env 7 33 2 5) (16 :return 6 7)))
(save-test "FIBER-CHILD" 610 1 0 5
           '((1 :environment 0) (2 :bind-special 0 0)
             (3 :constant 0 0) (4 :constant 1 6) (5 :process-env 2 33 1)
             (6 :poll) (7 :read-special 3 0) (8 :unbind-special)
             (9 :process-env 4 33 0) (10 :cons 3 3 4) (11 :return 3)))
(save-test "TEAM-CHILD" 608 1 0 3
           '((1 :environment 0) (2 :constant 1 6) (3 :process-env 2 33 1)
             (4 :poll) (5 :constant 1 123) (6 :write-special 1 0) (7 :return 0)))
(save-test "THREAD-CHILD" 605 1 0 2
           '((1 :environment 0) (2 :poll) (3 :constant 1 123)
             (4 :write-special 1 0) (5 :return 0)))
(save-test "THREAD-ESCAPE" 606 1 0 1
           '((1 :environment 0) (2 :poll) (3 :save-values 0)
             (4 :throw 0) (5 :return)))
(save-test "THREAD-EMPTY" 603 1 0 1
           '((1 :poll) (2 :return)))
(save-test "CLEAR-REST" 601 1 1 391
           '((1 :environment 1) (2 :bind-values 2)
             (3 :poll) (4 :return 1 2 0 390)) 0 t)

(loop for n in '(1 2) do
  (save-test (format nil "add~D" n) 1 n 1 2
             `((1 :constant 1 ,n)
               (2 :fixnum-add 1 0 1 slow)
               (3 :return 1)
               (4 :label slow)
               (5 :constant 1 -1)
               (6 :return 1))))
(save-test "caller" 2 1 1 3
           '((10 :call 1 0 0)
             (11 :call 2 0 1)
             (12 :return 2 1 0)))
(let ((*compact-object-records* t))
  (save-test "compact-caller" 2 1 1 3
             '((10 :call 1 0 0) (11 :call 2 0 1) (12 :return 2 1 0)))
  (dolist (id '(65535 65536))
    (save-test (format nil "record~D" id) 2 1 1 2
               `((,id :call 1 ,id 0) (1 :return 1)))))
(save-test "wrong" 3 1 0 1
           '((20 :call 0 0)
             (21 :return 0)))
(dolist (ops '(((1 :jump missing) (2 :return 0))
               ((1 :constant 0 1) (1 :return 0))
               ((1 :return 1))
               ((1 :constant 0 4611686018427387904) (2 :return 0))))
  (assert (handler-case (progn (emit-baseline 1 1 1 1 ops) nil)
            (error () t))))

(load "../compiler/bootstrap/world.lisp")
(load "../compiler/bootstrap/literals.lisp")
(load "../compiler/bootstrap/reader.lisp")
(load "../compiler/bootstrap/expand.lisp")
(load "../compiler/bootstrap/environment.lisp")
(load "../compiler/bootstrap/places.lisp")
(load "../compiler/bootstrap/cltl2.lisp")
(load "../compiler/bootstrap/structures.lisp")
(load "../compiler/front.lisp")
(load "../compiler/interface.lisp")
(load "../tests/bootstrap/interface.lisp")
(in-package #:egcl.xc)
(let* ((s (new-session)) (w (session-world s))
       (helper (target-symbol w nil "BIAS-FORM"))
       (add (target-symbol w nil "ADD"))
       (slots (list (cons helper 0) (cons add 1))))
  (let ((objects (with-open-file (input "../tests/bootstrap/seed.lisp")
                   (compile-seed-file s input slots))))
    (assert (equal (expand-for-core (list (target-symbol w nil "WITH-BIAS") '+ 7)
                                    (environment s))
                   '(+ 7 3)))
    (loop for (name . object) in objects
          for file = (merge-pathnames (symbol-name name)
                                      (pathname (second sb-ext:*posix-argv*)))
          do (with-open-file (out file :element-type '(unsigned-byte 8)
                                       :direction :output :if-exists :error)
               (write-sequence object out)))))

(let* ((s (new-session)) (w (session-world s))
       (objects (with-open-file (in "../lisp/seed.lisp")
                  (compile-seed-library s in)))
       (env (environment s)))
  (with-input-from-string (in "(when 1 2 3) (unless 1 2 3)")
    (assert (equal (expand-for-core (read-target w in) env)
                   '(if 1 (progn 2 3) nil)))
    (assert (equal (expand-for-core (read-target w in) env)
                   '(if 1 nil (progn 2 3)))))
  (assert (equalp (session-symbol-pool s) #(if progn)))
  (assert (handler-case
              (with-input-from-string (in "(defmacro when () 1)")
                (process-source s in) nil)
            (error () t)))
  (loop for (name . bytes) in objects
        do (with-open-file (f (merge-pathnames (symbol-name name)
                                              (pathname (second sb-ext:*posix-argv*)))
                           :element-type '(unsigned-byte 8)
                           :direction :output :if-exists :error)
             (write-sequence bytes f))))

(load "../compiler/cfg.lisp")
(load "../compiler/pruned.lisp")
(load "../compiler/regalloc.lisp")
(load "../compiler/facts.lisp")
(load "../compiler/loops.lisp")
(load "../compiler/ranges.lisp")
(load "../compiler/select.lisp")
(load "../compiler/live.lisp")
(load "../compiler/assign.lisp")
(load "../compiler/assigned.lisp")
(load "../compiler/rewrites.lisp")
(load "../compiler/assigned-x64.lisp")
(load "../compiler/osr.lisp")
(load "../compiler/inline.lisp")
(load "../compiler/profiles.lisp")
(load "../tests/bootstrap/transforms.lisp")
(load "../tests/core.lisp")
(load "../tests/ssa.lisp")
(load "../tests/cfg.lisp")
(load "../tests/ranges.lisp")
(load "../tests/select.lisp")
(load "../tests/profiles.lisp")
(load "../bench/compile.lisp")
(let ((start (compile-monotonic-ns)))
  (assert (<= 0 start (compile-monotonic-ns))))
(load "../tests/live.lisp")
(load "../tests/assign.lisp")
(compile-kernels (pathname (second sb-ext:*posix-argv*)))
(load "../tests/regalloc.lisp")

(in-package #:egcl.abi)
(save-test "GC-CLEANUP" 201 1 0 1
           '((1 :poll) (2 :constant 0 99) (3 :return 0 0 0 0 0 0)))
(save-test "DISCARD" 202 1 0 1
           '((1 :call 0 0) (2 :poll) (3 :return 0)))
(save-test "LONG" 204 1 1 1 `((1 :return ,@(make-list 130 :initial-element 0))))
(save-test "FAIL-AFTER-SAVE" 205 1 0 1
           '((1 :save-call nil 0) (2 :call 0 1 0) (3 :return-saved)))

(in-package #:egcl.xc)
(let* ((s (new-session)) (w (session-world s))
       (slots (loop for name in '("PRODUCE" "CLEAN" "INNER") for i from 0
                    collect (cons (target-symbol w nil name) i))))
  (with-input-from-string (in "
      (defun produce () (values 1 (cons 2 nil) 3 (cons 4 nil) 5))
      (defun inner () (multiple-value-prog1 (produce) (clean)))
      (defun outer () (multiple-value-prog1 (produce) (inner) (clean)))
      (defun mutate (x) (values x (setf x 9) x))
      (defun pass (x) (let ((y x)) (if y (progn (produce)) (dotimes (i 7 (values i 8))))))
      (defun order-list (x) (list x (setf x 9)))
      (defun order-cons (x) (cons x (setf x nil)))
      (defun none () (values))")
    (loop for (name . bytes) in (compile-seed-file s in slots)
          do (save-body (pathname (second sb-ext:*posix-argv*)) (symbol-name name) bytes))))

(let* ((s (new-session)) (w (session-world s))
       (slots (loop for name in '("CLEAN" "ESCAPE" "PROTECT" "REPLACE-EXIT") for i from 0
                    collect (cons (target-symbol w nil name) i))))
  (with-open-file (in "../tests/bootstrap/control.lisp")
    (loop for (name . bytes) in (compile-seed-file s in slots)
          do (save-body (pathname (second sb-ext:*posix-argv*)) (symbol-name name) bytes))))

(in-package #:egcl.abi)
;; Explicit hidden token arguments model a closed-over lexical target.
(save-test "LEAVE-BLOCK" 220 1 1 2
           '((1 :constant 1 7) (2 :save-values 1 1 1 1)
             (3 :return-from 0) (4 :return 1)))
(save-test "LEAVE-TAGS" 221 1 1 1 '((1 :go 0 1) (2 :return 0)))
(save-test "REMOTE-BLOCK" 222 1 0 2
           '((1 :push-block 0 done) (2 :save-call nil 4 0)
             (3 :pop-target) (4 :label done) (5 :return-saved)))
(save-test "REMOTE-GO" 223 1 0 2
           '((1 :push-tags 0 first done) (2 :label first)
             (3 :call 1 5 0) (4 :constant 1 -10) (5 :jump exit)
             (6 :label done) (7 :constant 1 18) (8 :label exit)
             (9 :pop-target) (10 :return 1)))
(save-test "TOKEN" 224 1 0 1 '((1 :push-block 0 done) (2 :pop-target)
                                (3 :label done) (4 :return 0)))

(in-package #:egcl.xc)
(let* ((s (new-session)) (w (session-world s))
       (slots (loop for name in '("CLEAN" "READ-CURRENT" "SET-CURRENT" "INSTALL-PAIR"
                                  "NOTE-CURRENT" "LEAVE-BOUND") for i from 0
                    collect (cons (target-symbol w nil name) i))))
  (with-open-file (in "../tests/bootstrap/bindings.lisp")
    (loop for (name . bytes) in (compile-seed-file s in slots)
          do (save-body (pathname (second sb-ext:*posix-argv*)) (symbol-name name) bytes)))
  (assert (equal (map 'list #'symbol-name (session-symbol-pool s)) '("CURRENT" "TRAIL"))))

(in-package #:egcl.abi)
;; The fifth value is a fresh object reachable only through the packet.
(save-test "step" 300 1 3 8
           '((1 :read-special 3 0) (2 :cons 3 0 3) (3 :write-special 3 0)
             (4 :constant 4 1) (5 :exit-ge 0 1 check) (6 :jump ready)
             (7 :label check) (8 :exit-ge 1 0 half) (9 :jump ready)
             (10 :label half) (11 :copy 4 2) (12 :label ready)
             (13 :constant 5 11) (14 :constant 6 12) (15 :cons 7 0 6)
             (16 :return 4 0 5 6 7)))

;; Different instruction offsets, identical continuation keys and homes.
(loop for (name revision alternate) in '(("loop" 1 nil) ("alternate" 1 t) ("stale" 2 t))
      do (save-test name 301 revision 3 16
           `((1 :nil 3) (2 :bind-special 3 0) (3 :constant 4 0)
             (4 :constant 5 0) (5 :constant 6 1)
             ,(if alternate '(6 :copy 15 4) '(6 :constant 15 0))
             (9 :label head) (10 :checkpoint :before) (11 :exit-ge 4 0 done)
             (12 :cons 7 5 3) (13 :nil 5)
             ,@(when alternate '((14 :add 15 15 6)))
             (20 :save-call nil 0 4 1 2) (21 :checkpoint :after-call)
             (22 :bind-values 8 9 10 11 12 13)
             (23 :car 14 7) (24 :add 5 14 8)
             (25 :car 14 12) (26 :add 4 14 6)
             (27 :jump head) (28 :label done) (29 :read-special 3 0)
             (30 :unbind-special) (31 :return 5 3 9 10 11 13 15))))

(save-test "char-layout" 302 1 1 3
           '((1 :constant 1 0) (2 :char 2 0 1) (3 :return 2)))

(in-package #:egcl.xc)
(let* ((ops '((1 :numeric-failure)))
       (core (test-core 0 1 ops)))
  (check-t2-support core)
  (egcl.abi::save-test "NUMERIC-FAILURE" 309 1 0 1 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "NUMERIC-FAILURE-T2"
             (forced-t2 core 309 1)))

(let* ((desc '(:read 1 ((#.egcl.abi::+first-instance-layout+ nil))))
       (core (test-core 1 2 '((1 :call 1 1 0) (2 :return 1)))))
  (egcl.abi::save-test "PACKED-READER" 2 1 1 2
                       `((1 :structure 1 ,desc 0) (2 :return 1)))
  (egcl.abi::save-test "PACKED-REPLACEMENT" 2 2 1 1 '((1 :return 0)))
  (save-body (pathname (second sb-ext:*posix-argv*)) "PACKED-CALLER"
             (emit-assigned-x64
              (build-assigned-machine core 1 1)
              :reader-guard
              (lambda (c id slot count &optional load)
                (assert (and (= id 1) (= slot 1) (= count 1) (null load)))
                (x64-linked-reader c slot desc)))))

(let* ((ops `((1 :structure 2 (:write 0 ((,egcl.abi::+first-instance-layout+ (0 5)))) 0 1) (2 :return 2)))
       (core (test-core 2 3 ops)))
  (egcl.abi::save-test "STORE-SLOT" 303 1 2 3 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "STORE-SLOT-T2"
             (forced-t2 core 303 1)))

(let* ((ops `((1 :structure 2 (:write 0 ((,egcl.abi::+first-instance-layout+ nil))) 0 1)
              (2 :return 2)))
       (core (test-core 2 3 ops)))
  (egcl.abi::save-test "STORE-REF" 303 1 2 3 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "STORE-REF-T2"
             (forced-t2 core 303 1)))

;; A parent emitted while reading its definition would miss the child.
(let ((s (new-session)))
  (with-input-from-string (in "(defstruct parent x) (defstruct (child (:include parent) (:constructor make-child (x y))) y)")
    (let ((bodies (compile-seed-file s in nil)))
      (dolist (key '("PARENT-X" "MAKE-CHILD"))
        (save-body (pathname (second sb-ext:*posix-argv*)) key
                   (cdr (assoc (target-symbol (session-world s) nil key) bodies)))))))

(let* ((ops '((1 :literal 0 0) (2 :poll) (3 :literal 1 0) (4 :return 0 1)))
       (core (test-core 0 2 ops)))
  (egcl.abi::save-test "LITERAL" 1 1 0 2 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "LITERAL-T2"
             (forced-t2 core 1 1)))

(let* ((reader (test-core 1 2 '((1 :car 1 0) (2 :return 1))))
       (caller (test-core 2 3 '((1 :cons 2 0 1) (2 :forward-call nil 0 2))))
       (escape (test-core 1 1 '((1 :return 0)))))
  (egcl.abi::save-test "PAIR-READ" 1 1 1 2 (core-function-operations reader))
  (egcl.abi::save-test "PAIR-CALL" 2 1 2 3 (core-function-operations caller))
  (egcl.abi::save-test "PAIR-ESCAPE" 3 1 1 1 (core-function-operations escape))
  (assert (not (pair-reader-summary escape)))
  (assert (not (pair-reader-summary (test-core 1 2 '((1 :poll) (2 :call 1 0 0) (3 :return 1))))))
  (assert (not (pair-reader-summary (test-core 1 2 '((1 :car 1 0) (2 :return 0 1))))))
  (dolist (name '("PAIR-VIRTUAL" "PAIR-BORROW"))
    (when (equal name "PAIR-BORROW") (setf (core-function-notinline caller) '(2)))
    (save-body (pathname (second sb-ext:*posix-argv*)) name
               (guarded-aggregate-reader caller 2 (lambda (id rev)
                                               (assert (= id rev 1))
                                               reader)))))

(let* ((reader (test-core 1 4 '((1 :car 1 0) (2 :poll) (3 :cdr 2 0)
                                 (4 :poll) (5 :car 3 0) (6 :return 1 2 3))))
       (caller (test-core 2 3 '((1 :cons 2 0 1) (2 :forward-call nil 0 2)))))
  (egcl.abi::save-test "PAIR-POLL" 1 1 1 4 (core-function-operations reader))
  (save-body (pathname (second sb-ext:*posix-argv*)) "PAIR-ROOTED"
             (or (guarded-aggregate-reader caller 2
                   (lambda (id rev) (assert (= id rev 1)) reader))
                 (error "Missing rooted pair call"))))

;; For three and four arguments only the named or computed callee polls.
(egcl.abi::save-test "SAME-POLL" 1 1 1 1 '((1 :poll) (2 :return 0)))
(dolist (count '(2 3 4 6))
  (let* ((last (1- count))
         (reader (test-core count 10
                   `((1 :copy 6 0)
                     ,@(case count (3 nil) (4 '((2 :function 9 0))) (t '((2 :poll))))
                     (3 :constant 7 0)
                     (4 :branch-eq 6 ,last same) (5 :jump done)
                     (6 :label same) (7 :constant 7 1) (8 :label done)
                     ,(case count (3 '(9 :call 8 0 7)) (4 '(9 :invoke 8 9 7)) (t '(9 :poll)))
                     (10 :car 8 ,last) (11 :cdr 9 0) (12 :return 7 8 9))))
         (args (loop repeat last collect 3))
         (caller (test-core 2 4 `((1 :cons 2 0 1) (2 :copy 3 2)
                                  (3 :save-call nil 1 ,@args 2) (4 :return-saved))))
         (suffix (write-to-string count)))
    (egcl.abi::save-test (concatenate 'string "SAME-READ" suffix) 2 1 count 10
                         (core-function-operations reader))
    (egcl.abi::save-test (concatenate 'string "SAME-CALL" suffix) 3 1 2 4
                         (core-function-operations caller))
    (egcl.abi::save-test (concatenate 'string "SAME-ESCAPE" suffix) 4 1 count count
                         `((1 :return 0 ,last)))
    (save-body (pathname (second sb-ext:*posix-argv*)) (concatenate 'string "SAME-HOT" suffix)
               (guarded-aggregate-reader caller 3 (lambda (id rev) (assert (and (= id 2) (= rev 1))) reader)))
    (assert (not (guarded-aggregate-reader
                  (test-core 2 3 '((1 :cons 2 0 1) (2 :forward-call nil 1 2 1)))
                  3 (lambda (id rev) (declare (ignore id rev)) reader))))))

(dolist (ops '(((1 :copy 2 1) (2 :copy 3 2) (3 :return 3))
               ;; Only one arm overwrites the alias. It still escapes at the join.
               ((1 :copy 2 1) (2 :car 3 0) (3 :branch-nil 3 done)
                (4 :nil 2) (5 :label done) (6 :return 2))
               ((1 :call 2 0 1) (2 :return 2))
               ((1 :nil 2) (2 :label top) (3 :call 3 0 2) (4 :copy 2 0)
                (5 :branch-nil 3 top) (6 :return 3))
               ((1 :call 1 0) (2 :car 3 1) (3 :return 3))
               ;; Identity hashing, foreign operations and stores require
               ;; heap ownership even for a copied formal.
               ((1 :copy 2 1) (2 :key-call 3 0 2) (3 :return 3))
               ((1 :copy 2 1) (2 :process-env 3 35 2) (3 :return 3))
               ((1 :copy 2 1) (2 :symbol-cell 3 6 2 0) (3 :return 3))
               ((1 :rplaca 2 0 1) (2 :return 2))
               ((1 :car 2 0) (2 :return 2 1))))
  (assert (not (shared-pair-reader-p (test-core 2 4 ops) 2))))

;; An unconditional overwrite kills the alias. A later copy into a packed
;; slot cannot expose the pair through an earlier call without a backedge.
(assert (shared-pair-reader-p
         (test-core 2 4 '((1 :copy 2 1) (2 :nil 2) (3 :return 2))) 2))
(assert (shared-pair-reader-p
         (test-core 2 4 '((1 :nil 2) (2 :call 3 0 2) (3 :copy 2 0) (4 :return 3))) 2))

(assert (not (shared-pair-reader-p
              (test-core 2 5 '((1 :copy 2 1) (2 :copy 3 2) (3 :call 4 0 3) (4 :return 4))) 2)))
(assert (shared-pair-reader-p
         (test-core 2 4 '((1 :car 2 1) (2 :call 3 0 2) (3 :return 3))) 2))

;; A computed call can expose a borrowed value through the designator,
;; the arguments, the truth operand or either input to the resolver probe.
(dolist (op '((3 :invoke 4 2 3) (3 :invoke 4 3 2)
              (3 :tag-test 4 2 3 :function) (3 :tag-test 4 3 2 :function)
              (3 :symbol-cell 4 14 2 3) (3 :symbol-cell 4 14 3 2)
              (3 :symbol-cell 4 7 3 3)))
  (assert (not (shared-pair-reader-p
                (test-core 2 5 `((1 :copy 2 1) (2 :nil 3) ,op (4 :return 4))) 2))))

(assert (pair-results-valid-p '(:cons 0 1 :pair 0 :pair) '(0 1) '(2 :pair) 2))
(assert (pair-results-valid-p '(:cons :pair :pair :pair) '(0 1) '(2 :pair) 2))
(dolist (invalid '((:cons 0 1 0) (:cons :pair 1 0) (:cons 0 99 :pair)
                   (:cons 0 1 :pair 0 1 0) (:cons 0 1 :pair 99)))
  (assert (not (pair-results-valid-p invalid '(0 1) '(2 :pair) 2))))

;; Request a yield immediately before entering the borrowing caller.
;; Its reader is the first poll, so the parked frame owns a live pair.
(egcl.abi::save-test "ROOTED-CHILD" 611 1 0 4
                     '((1 :environment 0) (2 :constant 1 6) (3 :process-env 2 33 1)
                       (4 :call 3 1 0 0) (5 :return 3)))
(egcl.abi::save-test "ROOTED-CLOSURE" 612 1 1 3
                     '((1 :function 1 2) (2 :closure 2 1 0) (3 :return 2)))

(let* ((session (new-session)) (world (session-world session)))
  (with-input-from-string (source "
    (defun last-local (x &rest xs)
      (declare (dynamic-extent xs))
      (tagbody next (if xs (progn (setq x (car xs) xs (cdr xs)) (go next)) nil)) x)
    (defun ordered-local (&rest xs)
      (declare (dynamic-extent xs))
      (let ((acc 1))
        (tagbody next
          (if xs (progn (setq acc (+ (+ acc acc) (if (car xs) (car xs) 0))
                              xs (cdr xs))
                        (go next)) nil))
        acc))
    (defun escape-local (&rest xs)
      (declare (dynamic-extent xs))
      (let ((alias xs)) alias))
    (defun unknown-local (&rest xs)
      (declare (dynamic-extent xs))
      (sink xs))")
    (let* ((slots (list (cons (target-symbol world nil "SINK") 0)))
           (core (lower-seed session (read-target world source) slots))
           (site (core-function-stack-rest-site core)))
      (assert site)
      (let* ((ordered (lower-seed session (read-target world source) slots))
             (local (core-function-stack-rest-site ordered)))
        (assert local)
        (save-body (pathname (second sb-ext:*posix-argv*)) "ORDERED-REST" (emit-seed ordered 1 1))
        (save-body (pathname (second sb-ext:*posix-argv*)) "ORDERED-REST-T2"
                   (emit-assigned-x64 (build-assigned-machine ordered 1 1) :stack-rest-site local)))
      (assert (null (core-function-stack-rest-site (lower-seed session (read-target world source) slots))))
      (assert (null (core-function-stack-rest-site (lower-seed session (read-target world source) slots))))
      (save-body (pathname (second sb-ext:*posix-argv*)) "LOCAL-REST" (emit-seed core 1 1))
      (save-body (pathname (second sb-ext:*posix-argv*)) "LOCAL-REST-T2"
                 (emit-assigned-x64 (build-assigned-machine core 1 1) :stack-rest-site site)))))

(loop for (name mode width fill access) in '(("WIDE" :string 7 #x1f332 :schar)
                                              ("BYTES" :octets 27 255 :aref)
                                              ("BITS" :bits 129 1 :aref))
      for read = (test-core 1 5
                   `((1 :constant 1 0) (2 ,access 2 0 1)
                     (3 :constant 3 ,(1- width)) (4 ,access 4 0 3) (5 :return 2 4)))
      for wrapper = (test-core 0 4
                      `((1 :constant 0 ,width) (2 :copy 1 0)
                        (3 ,(if (eq mode :string) :character :constant) 2 ,fill)
                        (4 :poll) (5 :vector-call 3 ,mode 1 2) (6 :forward-call nil 0 3)))
      do (egcl.abi::save-test (concatenate 'string name "-READ") 1 1 1 5
                             (core-function-operations read))
         (egcl.abi::save-test (concatenate 'string name "-CALL") 2 1 0 4
                             (core-function-operations wrapper))
         (save-body (pathname (second sb-ext:*posix-argv*)) name
                    (guarded-aggregate-reader wrapper 2
                      (lambda (id rev) (assert (= id rev 1)) read))))
(dolist (spec '((:octets 4 256) (:octets 33 0) (:string 2 42) (:bits 1 2)))
  (destructuring-bind (kind n value) spec
    (let* ((op (list 3 :vector-call 2 kind 0 1))
           (ops (list (list 1 :constant 0 n) (list 2 :constant 1 value) op)))
      (assert (null (packed-reader-shape ops op 3))))))

(let* ((ctor (test-core 2 4 '((1 :copy 2 0) (2 :poll)
                              (3 :structure 3 (:allocate #.egcl.abi::+first-instance-layout+ (nil nil)) 2 1) (4 :return 3))))
       (reader (test-core 1 2 '((1 :structure 1 (:read 1 ((#.egcl.abi::+first-instance-layout+ nil))) 0) (2 :return 1))))
       (caller (test-core 2 5 '((1 :copy 2 0) (2 :call 3 0 2 1) (3 :call 4 1 3) (4 :return 4)))))
  (egcl.abi::save-test "BOX-CTOR" 1 1 2 4 (core-function-operations ctor))
  (egcl.abi::save-test "BOX-READ" 2 1 1 2 (core-function-operations reader))
  (egcl.abi::save-test "BOX-CALL" 3 1 2 5 (core-function-operations caller))
  (egcl.abi::save-test "BOX-ESCAPE" 4 1 1 1 '((1 :return 0)))
  (egcl.abi::save-test "BOX-SWAP" 5 1 2 3
                       '((1 :poll) (2 :structure 2 (:allocate #.egcl.abi::+first-instance-layout+ (nil nil)) 1 0) (3 :return 2)))
  (flet ((compile-box ()
           (guarded-aggregate-reader caller 3
             (lambda (id rev) (assert (= rev 1)) (ecase id (1 ctor) (2 reader))))))
    (save-body (pathname (second sb-ext:*posix-argv*)) "BOX-VIRTUAL" (compile-box))
    (setf (core-function-notinline caller) '(3))
    (save-body (pathname (second sb-ext:*posix-argv*)) "BOX-BORROW" (compile-box))
    (setf (core-function-notinline caller) '(2))
    (assert (null (compile-box)))
    (assert (null (instance-reader-fields reader (1+ egcl.abi::+first-instance-layout+) 2)))
    (assert (null (instance-reader-fields reader #.egcl.abi::+first-instance-layout+ 1)))
    (dolist (spec '((:allocate #.egcl.abi::+first-instance-layout+ (nil (0 10))) (:allocate #.egcl.abi::+first-instance-layout+ (nil nil))))
      (assert (null (positional-instance-layout
                      (test-core 2 3 `((1 :structure 2 ,spec ,@(if (second (third spec)) '(0 1) '(1 0)))
                                       (2 :return 2))) 2))))))

(let* ((sink (test-core 1 2 '((1 :copy 1 0) (2 :save-invoke nil 1) (3 :return-saved))))
       (body (test-core 0 3 '((3 :environment 0) (4 :car 1 0) (1 :car 2 1) (2 :return 2))))
       (caller (test-core 1 7 '((8 :nil 6) (9 :cons 1 0 6) (1 :function 2 1)
                                (2 :nil 3) (3 :cons 4 1 3) (4 :poll)
                                (5 :closure 5 2 4) (6 :forward-call nil 0 5)))))
  (egcl.abi::save-test "DOWN-SINK" 1 1 1 2 (core-function-operations sink))
  (egcl.abi::save-test "DOWN-BODY" 2 1 0 3 (core-function-operations body))
  (egcl.abi::save-test "DOWN-CALL" 3 1 1 7 (core-function-operations caller))
  (egcl.abi::save-test "DOWN-OTHER" 5 1 0 2 '((1 :environment 0) (2 :constant 1 17) (3 :return 1)))
  (assert (not (immediate-invoker-p (test-core 1 1 '((1 :return 0))))))
  (assert (not (captured-value-reader-p (test-core 0 2 '((1 :environment 0) (2 :return 0))))))
  ;; The callable itself lives below the mapped pairs. Neither function
  ;; may reach a safepoint, even when the captured cell would be safe.
  (assert (not (immediate-invoker-p
                (test-core 1 1 '((1 :poll) (2 :save-invoke nil 0) (3 :return-saved))))))
  (assert (not (captured-value-reader-p
                (test-core 0 3 '((1 :environment 0) (2 :car 1 0) (3 :poll)
                                 (4 :car 2 1) (5 :return 2))))))
  (save-body (pathname (second sb-ext:*posix-argv*)) "DOWN-HOT"
             (guarded-aggregate-reader caller 3
               (lambda (id rev) (assert (= rev 1)) (ecase id (1 sink) (2 body))))))

(let* ((reader (test-core 1 5 '((1 :constant 1 1) (2 :svref 2 0 1)
                                (3 :cdr 3 2) (4 :car 4 3) (5 :return 4))))
       (tail '((8 :cons 4 0 1) (9 :copy 5 4) (10 :cons 6 4 5)
               (11 :poll) (12 :vector-call 7 :elements 5 6)
               (13 :forward-call nil 0 7)))
       (caller (test-core 2 8 tail))
       (looping (test-core 2 8
                 (append '((1 :constant 2 0) (2 :constant 3 1) (3 :label head)
                           (4 :add 2 2 3) (5 :branch-eq 2 1 done)
                           (6 :jump head) (7 :label done) (8 :cons 4 0 2)) (cdr tail)))))
  (egcl.abi::save-test "GRAPH-READ" 1 1 1 5 (core-function-operations reader))
  (let ((egcl.abi::*profile-t1* :heat))
    (egcl.abi::save-test "GRAPH-COUNT" 2 1 2 8 tail))
  (egcl.abi::save-test "GRAPH-DRIVE" 3 1 2 5
    '((1 :constant 2 1) (2 :constant 3 0) (3 :label again)
      (4 :call 4 1 0 1) (5 :sub 1 1 2) (6 :branch-eq 1 3 done)
      (7 :jump again) (8 :label done) (9 :return 4)))
  (egcl.abi::save-test "GRAPH-CALL" 2 1 2 8 tail)
  (flet ((resolve (id rev) (assert (= id rev 1)) reader))
    (save-body (pathname (second sb-ext:*posix-argv*)) "GRAPH-HOT"
               (guarded-aggregate-reader caller 2 #'resolve))
    (multiple-value-bind (base hot) (compile-osr-pair looping 2 1 :resolve #'resolve)
      (save-body (pathname (second sb-ext:*posix-argv*)) "GRAPH-BASE" base)
      (save-body (pathname (second sb-ext:*posix-argv*)) "GRAPH-OSR" hot))
    (setf (core-function-notinline caller) '(13))
    (assert (null (guarded-graph-reader caller 2 #'resolve)))
    (setf (core-function-notinline caller) nil)
    (dolist (op '((9 :copy 0 4) (9 :cell-store 4 0) (9 :copy 4 4)))
      (assert (null (plan-graph-exit caller (list* (car tail) op (cddr tail)) 2 #'resolve))))
    (dolist (ops '(((1 :return 0)) ((1 :return))
                   ((1 :constant 1 2) (2 :svref 2 0 1) (3 :return 2))))
      (setf (core-function-operations reader) ops)
      (assert (null (guarded-graph-reader caller 2 #'resolve))))))
(let* ((reader (test-core 1 3 '((1 :car 1 0) (2 :double-high 2 1) (3 :return 2))))
       (caller (test-core 2 5 '((1 :poll) (2 :words-double 2 0 1)
                                (3 :copy 3 2) (4 :cons 4 2 3) (5 :forward-call nil 0 4))))
       (local (test-core 2 4 '((1 :poll) (2 :words-double 2 0 1)
                               (3 :double-low 3 2) (4 :return 3)))))
  (egcl.abi::save-test "D-READ" 1 1 1 3 (core-function-operations reader))
  (egcl.abi::save-test "D-PAIR" 2 1 2 5 (core-function-operations caller))
  (egcl.abi::save-test "D-LOCAL" 3 1 2 4 (core-function-operations local))
  (flet ((resolve (id rev) (assert (= id rev 1)) reader))
    (save-body (pathname (second sb-ext:*posix-argv*)) "D-PAIR-HOT"
               (guarded-aggregate-reader caller 2 #'resolve))
    (save-body (pathname (second sb-ext:*posix-argv*)) "D-LOCAL-HOT"
               (guarded-aggregate-reader local 3 #'resolve))))
(let ((core (test-core 2 7 '((1 :add 2 0 1) (2 :copy 3 2) (3 :add 4 3 0)
                             (4 :copy 5 4) (5 :copy 6 3) (6 :return 5 6 3)))))
  (egcl.abi::save-test "F64-CHAIN" 1 1 2 7 (core-function-operations core))
  (save-body (pathname (second sb-ext:*posix-argv*)) "F64-HOT"
             (guarded-aggregate-reader core 1 nil)))
(egcl.abi::save-test "F64-VECTOR" 1 1 2 3
                      '((1 :vector-call 2 :doubles 0 1) (2 :return 2)))
(egcl.abi::save-test "F64-WRITE" 2 1 3 4
                      '((1 :store 3 0 1 2) (2 :return 3)))
(let ((core (test-core 2 16
              '((1 :constant 2 0) (2 :constant 3 0) (3 :poll) (4 :words-double 4 2 3)
                (5 :copy 5 4) (6 :array-size 6 0) (7 :copy 7 6) (8 :constant 8 0)
                (9 :label head) (10 :poll) (11 :exit-ge 8 7 done) (12 :aref 9 0 8)
                (13 :copy 10 9) (14 :aref 11 1 8) (15 :rational-product 12 10 11)
                (16 :add 13 5 12) (17 :copy 14 13) (18 :copy 5 14) (19 :constant 15 1)
                (20 :add 8 8 15) (21 :jump head) (22 :label done) (23 :return 5)))))
  (egcl.abi::save-test "F64-DOT" 3 1 2 16 (core-function-operations core))
  (save-body (pathname (second sb-ext:*posix-argv*)) "F64-DOT-HOT"
             (guarded-aggregate-reader core 3 nil)))
(egcl.abi::save-test "F64-POLL" 1 1 1 1 '((1 :poll) (2 :return 0 0)))
(flet ((pair (name arity homes ops)
         (egcl.abi::save-test name 2 1 arity homes ops)
         (save-body (pathname (second sb-ext:*posix-argv*)) (concatenate 'string name "-HOT")
                    (guarded-aggregate-reader (test-core arity homes ops) 2 nil))))
  (pair "F64-SUM" 3 7
        '((1 :copy 3 0) (2 :constant 4 0) (3 :label head) (4 :poll)
          (5 :exit-ge 4 3 done) (6 :add 5 1 2) (7 :copy 1 5) (8 :constant 6 1)
          (9 :add 4 4 6) (10 :jump head) (11 :label done) (12 :return 1)))
  (pair "F64-ACROSS" 2 7
        '((1 :add 2 0 1) (2 :save-call nil 0 0) (3 :bind-values 3 4)
          (4 :double-low 5 2) (5 :double-high 6 2) (6 :return 5 6 3 4)))
  (pair "F64-ESCAPE" 3 8
        '((1 :rational-product 3 0 1) (2 :sub 4 3 2) (3 :rational-divide 5 4 2)
          (4 :save-call nil 0 5) (5 :bind-values 6 7) (6 :return 5 6 7))))
;; The resident DEFUN exit follows RETURN even in straight-line bodies.
;; Peeling the vector exposes both pair projections to the existing pass.
(let* ((ops '((1 :cons 2 0 1) (2 :cons 3 1 0) (3 :poll)
              (4 :vector-call 4 :elements 2 3) (5 :copy 5 4)
              (6 :constant 6 0) (7 :constant 7 1)
              (8 :svref 8 5 6) (9 :aref 9 4 7)
              (10 :car 10 8) (11 :car 11 9) (12 :return 10 11)
              (13 :label end) (14 :return-saved)))
       (result (eliminate-temporaries ops 12 14 2 '(2 3) nil nil 0 t)))
  (assert (find :poll result :key #'second))
  (assert (notany (lambda (op) (member (second op) '(:cons :car :vector-call :svref :aref)))
                  result)))

(flet ((unchanged (ops)
         (assert (equal ops (eliminate-temporaries ops 6 6 2 nil nil nil 0 t)))))
  (dolist (use '((3 :return 3) (3 :svstore 5 2 4 0) (3 :call 5 0 3)
                 (3 :aref 5 2 0) (3 :svref 5 2 4) (3 :copy 0 1)))
    (unchanged (list '(1 :vector-call 2 :elements 0 1) '(2 :copy 3 2)
                     '(4 :constant 4 2) use)))
  (unchanged '((1 :constant 2 1) (2 :constant 3 256)
               (3 :vector-call 4 :octets 2 3) (4 :return 0))))

(let* ((reader (test-core 1 3 '((1 :constant 1 1) (2 :svref 2 0 1) (3 :return 2))))
       (caller (test-core 2 3 '((1 :vector-call 2 :elements 0 1) (2 :forward-call nil 0 2)))))
  (assert (not (vector-reader-summary reader 1)))
  (assert (not (vector-reader-summary (test-core 1 1 '((1 :return 0))) 2)))
  (assert (not (vector-reader-summary (test-core 1 3 '((1 :poll) (2 :constant 1 1)
                                                       (3 :svref 2 0 1) (4 :return 2))) 2)))
  (egcl.abi::save-test "VECTOR-READ" 1 1 1 3 (core-function-operations reader))
  (egcl.abi::save-test "VECTOR-CALL" 2 1 2 3 (core-function-operations caller))
  (dolist (name '("VECTOR-VIRTUAL" "VECTOR-BORROW"))
    (when (equal name "VECTOR-BORROW") (setf (core-function-notinline caller) '(2)))
    (save-body (pathname (second sb-ext:*posix-argv*)) name
               (guarded-aggregate-reader caller 2 (lambda (id rev)
                                                    (assert (= id rev 1))
                                                    reader)))))

(egcl.abi::save-test "OCTET-BUFFER" 304 1 2 3
                     '((1 :vector-call 2 :octets 0 1) (2 :return 2)))
(let* ((leaf (test-core 2 3 '((1 :aref 2 0 1) (2 :return 2))))
       (caller (test-core 2 3 '((1 :poll) (2 :call 2 0 0 1) (3 :return 2 0))))
       (batch `(:egcl-profile 1
                 (307 1 2 ,egcl.abi::+profile-call+ 9000 0 (,(1+ (ash 305 32)) 300))
                 (305 1 1 ,egcl.abi::+profile-layout+ 9000 0 (,(1+ egcl.abi::+octet-vector-layout+) 300))))
       (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t)))
       (job (profiled-inline-job (build-pruned-ssa caller 307 1) snapshot
                                 (lambda (def rev) (and (= def 305) (= rev 1) leaf)))))
  (assert (eq :guard-aref (second (first (selected-guards (inline-job-machine job))))))
  (egcl.abi::save-test "OCTET-READ" 305 1 2 3 (core-function-operations leaf))
  (egcl.abi::save-test "ARRAY-CALLER" 307 1 2 3 (core-function-operations caller))
  (egcl.abi::save-test "ARRAY-WORDS" 308 1 2 3 '((1 :vector-call 2 :fill 0 1) (2 :return 2)))
  (save-body (pathname (second sb-ext:*posix-argv*)) "ARRAY-INLINE" (emit-inline-job job)))
(let* ((ops '((1 :vector-call 3 :store 0 1 2) (2 :return 3)))
       (core (test-core 3 4 ops)))
  (egcl.abi::save-test "OCTET-STORE" 306 1 3 4 ops)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OCTET-STORE-T2"
             (forced-t2 core 306 1)))

(in-package #:egcl.abi)
(loop for revision from 1 to 6 do
  (save-test (format nil "PROFILE-LEAF-~D" revision) 902 revision 1 2
             `((1 :constant 1 ,revision) (2 :add 0 0 1) (3 :return 0))))
(let ((ops '((1 :constant 2 1) (2 :label head) (3 :exit-ge 0 1 done)
             (4 :add 0 0 2) (5 :jump head) (6 :label done) (7 :return 0))))
  (let ((*profile-t1* :heat))
    (save-test "HEAT-ONLY" 903 1 2 3 ops))
  (let ((*profile-t1* '(4)))
    (save-test "BOUNDED-TAGS" 903 1 2 3 ops)))
(let ((*profile-t1* t))
  (save-test "PROFILE" 901 7 2 4
             '((1 :constant 2 1) (2 :label head) (3 :exit-ge 0 1 done)
               (4 :call 0 0 0) (5 :add 3 3 2) (6 :jump head)
               (7 :label done) (8 :return 0 3))))
