;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with basic.expected.

(defpackage :thread-tests (:use :cl))
(in-package :thread-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

;; Join values, names and liveness.
(check "join" (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (+ 40 2)) :name "adder")))
(check "name" (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (egcl-thread:thread-name (egcl-thread:current-thread))) :name "named")))

;; Each thread allocates and keeps a private list across collections.
(defun build (n tag) (let ((l nil)) (dotimes (i n) (push (cons tag i) l)) (reduce #'+ l :key #'cdr)))
(check "alloc" (let ((ts (loop for k below 4 collect (let ((k k)) (egcl-thread:make-thread (lambda () (build 200000 k)))))))
                 (mapcar #'egcl-thread:join-thread ts)))

;; Strings, vectors and bignums go through runtime helpers.
(check "objects" (let ((ts (loop repeat 3 collect (egcl-thread:make-thread (lambda () (let ((acc 0)) (dotimes (i 20000) (incf acc (length (format nil "~D" (expt 3 (mod i 50)))))) acc))))))
                   (mapcar #'egcl-thread:join-thread ts)))

;; Special bindings are per thread; global values are shared.
(defvar *special* :global)
(check "specials" (let ((ts (loop for k below 3 collect (let ((k k)) (egcl-thread:make-thread (lambda () (let ((*special* k)) (dotimes (i 1000) (egcl-thread:thread-yield)) *special*)))))))
                    (list (mapcar #'egcl-thread:join-thread ts) *special*)))
(check "setq-global" (progn (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (setq *special* :changed)))) (prog1 *special* (setq *special* :global))))

;; A heap symbol's local binding masks a global published by another thread.
(check "heap-cell"
       (let ((s (make-symbol "SHARED")))
         (set s :initial)
         (list (progv (list s) '(:local)
                 (egcl-thread:join-thread
                  (egcl-thread:make-thread (lambda () (set s (list 42)))))
                 (symbol-value s))
               (symbol-value s))))

;; Share the names across workers. Cross the short-list limit in a
;; nested scope and check restoration after a collection and a throw.
(check "progv-boundary"
       (let* ((names (loop repeat 33 collect (make-symbol "LOCAL")))
              (short (cdr names))
              (key (car short)))
         (set key :global)
         (flet ((worker (n)
                  (egcl-thread:make-thread
                   (lambda ()
                     (progv short (list n)
                       (list (catch :out
                               (progv names (list nil (+ n 10))
                                 (egcl-ext:gc :full t)
                                 (throw :out (symbol-value key))))
                             (symbol-value key)
                             (boundp (cadr short))))))))
           (list (mapcar #'egcl-thread:join-thread (mapcar #'worker '(1 2 3)))
                 (symbol-value key)))))

;; Fibers sharing a carrier must each see their own dynamic binding.
(check "fiber-cell"
       (let ((s (make-symbol "SHARED")))
         (set s 7)
         (flet ((reader (n)
                  (egcl-fiber:make-fiber
                   (lambda ()
                     (progv (list s) (list n)
                       (let ((before (symbol-value s)))
                         (egcl-fiber:fiber-yield)
                         (list before (symbol-value s))))))))
           (let ((a (reader 8)) (b (reader 9)))
             (egcl-fiber:run-fibers (list a b) :carrier-count 1)
             (list (egcl-fiber:fiber-join a) (egcl-fiber:fiber-join b) (symbol-value s))))))

;; A mutex protects a shared counter.
(defvar *count* 0)
(defvar *lock* (egcl-thread:make-mutex :name "count"))
(check "mutex" (let ((ts (loop repeat 4 collect (egcl-thread:make-thread (lambda () (dotimes (i 5000) (egcl-thread:with-mutex (*lock*) (incf *count*))))))))
                 (mapc #'egcl-thread:join-thread ts) *count*))

;; Condition variables hand work between threads.
(defvar *queue* nil)
(defvar *cv* (egcl-thread:make-condition-variable))
(check "condvar" (let ((consumer (egcl-thread:make-thread (lambda () (let ((got nil)) (loop while (< (length got) 100) do (egcl-thread:with-mutex (*lock*) (loop until *queue* do (egcl-thread:condition-wait *cv* *lock*)) (push (pop *queue*) got))) (reduce #'+ got))))))
                   (dotimes (i 100) (egcl-thread:with-mutex (*lock*) (setf *queue* (append *queue* (list i))) (egcl-thread:condition-notify *cv*)))
                   (egcl-thread:join-thread consumer)))

;; An error in a thread is reported at join.
(check "error" (handler-case (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (error "boom")))) (error () :joined-error)))

;; Hash tables owned by one thread each, forced collection in between.
(check "tables" (let ((ts (loop for k below 3 collect (let ((k k)) (egcl-thread:make-thread (lambda () (let ((h (make-hash-table :test 'equal))) (dotimes (i 3000) (setf (gethash (format nil "~D-~D" k i) h) i)) (egcl-ext:gc :full t) (loop for i below 3000 sum (gethash (format nil "~D-~D" k i) h)))))))))
                  (mapcar #'egcl-thread:join-thread ts)))

;; Waiters park until an event or their timeout.
(defvar *gate* nil)
(check "join-timeout" (let ((th (egcl-thread:make-thread (lambda () (loop until *gate* do (egcl-thread:thread-yield)) :done))))
                        (prog1 (list (multiple-value-list (egcl-thread:join-thread th :timeout 0.05))
                                     (progn (setq *gate* t) (egcl-thread:join-thread th)))
                          (setq *gate* nil))))
(check "grab-timeout" (let* ((held (egcl-thread:make-mutex :name "held"))
                             (owner (egcl-thread:make-thread (lambda () (egcl-thread:with-mutex (held) (loop until *gate* do (egcl-thread:thread-yield))) :released))))
                        (loop until (not (egcl-thread:grab-mutex held :waitp nil)) do (egcl-thread:release-mutex held) (egcl-thread:thread-yield))
                        (prog1 (list (egcl-thread:grab-mutex held :timeout 0.05)
                                     (progn (setq *gate* t) (egcl-thread:join-thread owner))
                                     (egcl-thread:grab-mutex held :timeout 1))
                          (egcl-thread:release-mutex held)
                          (setq *gate* nil))))
(check "wait-timeout" (egcl-thread:with-mutex (*lock*) (egcl-thread:condition-wait *cv* *lock* :timeout 0.05)))

;; Shared generic dispatch caches: several classes with different slot
;; layouts, called from every thread at once. A torn cache line would
;; read another class's slot.
(defclass tt-a () ((x :initarg :x :reader tt-x)))
(defclass tt-b () ((pad1 :initform :pad) (x :initarg :x :reader tt-x)))
(defclass tt-c () ((pad1 :initform :pad) (pad2 :initform :pad) (x :initarg :x :reader tt-x)))
(defclass tt-d () ((pad1 :initform :pad) (pad2 :initform :pad) (pad3 :initform :pad) (x :initarg :x :reader tt-x)))
(defgeneric tt-pair (a b))
(defmethod tt-pair ((a tt-a) (b tt-b)) (+ (tt-x a) (tt-x b)))
(defmethod tt-pair ((a tt-b) (b tt-a)) (- (tt-x a) (tt-x b)))
(check "dispatch" (let* ((objects (list (make-instance 'tt-a :x 1) (make-instance 'tt-b :x 2)
                                        (make-instance 'tt-c :x 3) (make-instance 'tt-d :x 4)))
                         (ts (loop for k below 4 collect
                               (let ((k k))
                                 (egcl-thread:make-thread
                                  (lambda ()
                                    (let ((sum 0))
                                      (dotimes (i 50000 sum)
                                        (incf sum (tt-x (nth (mod (+ i k) 4) objects)))
                                        (incf sum (tt-pair (first objects) (second objects)))
                                        (incf sum (tt-pair (second objects) (first objects)))))))))))
                    (mapcar #'egcl-thread:join-thread ts)))

;; INTERN from every thread at once yields one symbol per name.
(check "intern" (let* ((names (loop for i below 300 collect (format nil "TT-SYM-~D" i)))
                       (ts (loop repeat 4 collect (egcl-thread:make-thread (lambda () (mapcar (lambda (n) (intern n :cl-user)) names)))))
                       (results (mapcar #'egcl-thread:join-thread ts)))
                  (list (every (lambda (r) (every #'eq r (first results))) results)
                        (every (lambda (s) (eq s (find-symbol (symbol-name s) :cl-user))) (first results)))))

;; A synchronized table survives concurrent growth and removal.
(check "synchronized" (let* ((h (make-hash-table :test 'equal :synchronized t))
                             (ts (loop for k below 4 collect
                                   (let ((k k))
                                     (egcl-thread:make-thread
                                      (lambda ()
                                        (dotimes (i 3000)
                                          (setf (gethash (list k i) h) i)
                                          (assert (eql i (gethash (list k i) h))))
                                        (dotimes (i 1000) (remhash (list k (* 3 i)) h))))))))
                        (mapc #'egcl-thread:join-thread ts)
                        (list (hash-table-count h) (gethash (list 2 1) h) (gethash (list 2 3) h))))

;; Packages created from several threads force registry growth during lookup.
(check "packages" (let ((ts (loop for k below 4 collect
                              (let ((k k))
                                (egcl-thread:make-thread
                                 (lambda () (dotimes (i 200)
                                              (let ((name (format nil "TT-PKG-~D-~D" k i)))
                                                (make-package name :use nil)
                                                (export (intern "X" name) name)))
                                   :ok))))))
                    (list (mapcar #'egcl-thread:join-thread ts)
                          (loop for k below 4 sum (loop for i below 200 count (find-package (format nil "TT-PKG-~D-~D" k i)))))))

;; A thread sleeping in C does not hold up collections needed by others.
(check "native-call" (let* ((usleep (egcl-ffi:foreign-symbol-pointer "usleep"))
                            (labs (egcl-ffi:foreign-symbol-pointer "labs"))
                            (t0 (get-internal-real-time))
                            (sleeper (egcl-thread:make-thread
                                      (lambda () (egcl-ffi:foreign-call usleep :int '(:unsigned-int) '(1000000)))))
                            (worker (egcl-thread:make-thread
                                     (lambda ()
                                       (let ((l nil)) (dotimes (i 400000) (push (list i) l)) (egcl-ext:gc :full t))
                                       (list (egcl-ffi:foreign-call labs :long '(:long) '(-42))
                                             (< (- (get-internal-real-time) t0) (* 0.9 internal-time-units-per-second)))))))
                       (list (egcl-thread:join-thread worker) (egcl-thread:join-thread sleeper))))

;; A thread waiting on a socket does not hold up collections needed by others.
(check "socket-wait" (let* ((listener (egcl::%socket-listen "127.0.0.1" 0))
                            (client (egcl::%socket-connect "127.0.0.1" (egcl::%socket-local-port listener) 5000))
                            (server (egcl::%socket-accept listener))
                            (t0 (get-internal-real-time))
                            (reader (egcl-thread:make-thread (lambda () (read-byte server nil :eof))))
                            (worker (egcl-thread:make-thread
                                     (lambda ()
                                       (let ((l nil)) (dotimes (i 400000) (push (list i) l)) (egcl-ext:gc :full t))
                                       (< (- (get-internal-real-time) t0) (* 2 internal-time-units-per-second))))))
                       (prog1 (list (egcl-thread:join-thread worker)
                                    (progn (write-byte 7 client) (finish-output client)
                                           (egcl-thread:join-thread reader)))
                         (close client) (close server) (egcl::%socket-close listener))))

;; Hardware compare-and-swap: returns the value observed; exact counts
;; under contention.
(check "cas" (let ((c (list 0)) (v (vector 0 :a)))
               (list (egcl-ext:cas (car c) 0 1) (egcl-ext:cas (car c) 0 2) (car c)
                     (egcl-ext:cas (cdr c) nil :tail) (cdr c)
                     (egcl-ext:cas (svref v 1) :a :b) (svref v 1)
                     (egcl-ext:atomic-incf (car c) 5) (egcl-ext:atomic-decf (svref v 0) 3) v)))
(check "atomic-incf" (let* ((cell (list 0)) (v (vector 0))
                            (ts (loop repeat 6 collect
                                  (egcl-thread:make-thread
                                   (lambda () (dotimes (i 20000) (egcl-ext:atomic-incf (car cell)) (egcl-ext:atomic-decf (svref v 0))))))))
                       (mapc #'egcl-thread:join-thread ts)
                       (list (car cell) (svref v 0))))

;; APPLY spreads a list into the thread's own value packet without the
;; heap lock: young and old lists, longer than one 32-cell step.
(defvar *old-list* (loop for i below 100 collect i))
(egcl-ext:gc :full t)
(check "apply-lists" (let ((ts (loop for k below 4 collect
                                 (let ((k k))
                                   (egcl-thread:make-thread
                                    (lambda ()
                                      (let ((sum 0))
                                        (dotimes (i 2000 sum)
                                          (incf sum (apply #'+ *old-list*))
                                          (incf sum (apply #'+ k (loop for j below 70 collect j)))))))))))
                       (mapcar #'egcl-thread:join-thread ts)))

;; Mutexes, condition variables and threads are built-in classes of
;; EGCL-THREAD: CLASS-OF, TYPE-OF and TYPEP agree, and methods dispatch
;; on them, including by a class object read with #. (serapeum).
(defgeneric thread-object-kind (x))
(defmethod thread-object-kind ((x #.(class-of (egcl-thread:make-mutex :recursive t)))) :mutex)
(defmethod thread-object-kind ((x egcl-thread:condition-variable)) :condition-variable)
(defmethod thread-object-kind ((x egcl-thread:thread)) :thread)
(defmethod thread-object-kind ((x t)) :other)
(check "thread-classes"
       (let ((m (egcl-thread:make-mutex :name "m")) (cv (egcl-thread:make-condition-variable))
             (th (egcl-thread:make-thread (lambda () 1))))
         (egcl-thread:join-thread th)
         (list (mapcar #'type-of (list m cv th))
               (mapcar (lambda (o) (class-name (class-of o))) (list m cv th))
               (eq (class-of m) (find-class 'egcl-thread:mutex))
               (typep (class-of th) 'built-in-class)
               (list (typep m 'egcl-thread:mutex) (typep cv 'egcl-thread:mutex)
                     (egcl-thread:thread-p th) (egcl-thread:thread-p m))
               (mapcar #'thread-object-kind (list m cv th (egcl-thread:current-thread) 7)))))

;; FBOUNDP and SYMBOL-FUNCTION from several threads, while the main
;; thread redefines and then removes a function. Image functions read
;; their slot without the heap lock until a definition is displaced.
(defun read-function-probe () :first)
(check "read-function"
       (let ((ts (loop repeat 4 collect
                   (egcl-thread:make-thread
                    (lambda ()
                      (let ((seen nil))
                        (dotimes (i 20000 (sort (remove-duplicates seen) #'string< :key #'prin1-to-string))
                          (unless (and (fboundp 'car) (eq (symbol-function 'car) #'car))
                            (push :car-lost seen))
                          (push (if (fboundp 'read-function-probe)
                                    (ignore-errors (funcall 'read-function-probe))
                                    :unbound)
                                seen))))))))
         (dotimes (i 50) (egcl-thread:thread-yield))
         (setf (symbol-function 'read-function-probe) (lambda () :second))
         (dotimes (i 50) (egcl-thread:thread-yield))
         (fmakunbound 'read-function-probe)
         (list (every (lambda (seen) (subsetp seen '(:first :second :unbound nil)))
                      (mapcar #'egcl-thread:join-thread ts))
               (fboundp 'read-function-probe)
               (fboundp 'car))))

;; Atomic updates of an old vector's fixnum, which need no barrier and
;; so no heap lock, lose no increments.
(defvar *old-counter* (vector 0 0))
(egcl-ext:gc :full t)
(check "atomic-old" (let ((ts (loop for k below 6 collect
                                (let ((k k))
                                  (egcl-thread:make-thread
                                   (lambda () (dotimes (i 20000) (egcl-ext:atomic-incf (svref *old-counter* (mod k 2))))))))))
                      (mapc #'egcl-thread:join-thread ts)
                      (coerce *old-counter* 'list)))

;; Doubles boxed privately by several threads survive collections,
;; including when stored into an old vector before their first one.
(defvar *old-floats* (make-array 1000 :initial-element 0.0d0))
(egcl-ext:gc :full t)
(check "private-floats"
       (let ((ts (loop for k below 6 collect
                   (let ((k k))
                     (egcl-thread:make-thread
                      (lambda ()
                        (let ((x 0.0d0))
                          (dotimes (i 100000 x)
                            (setq x (+ x 0.5d0))
                            (when (zerop (mod i 997)) (setf (svref *old-floats* (mod (+ i k) 1000)) x))
                            (when (zerop (mod i 30000)) (egcl-ext:gc))))))))))
         (list (mapcar #'egcl-thread:join-thread ts)
               (progn (egcl-ext:gc :full t)
                      (loop for x across *old-floats* always (typep x 'double-float))))))

;; Single floats are immediates: threads compute with them, mixed with
;; fixnums, without the heap lock, and get the same results as one thread.
(check "single-floats"
       (let ((ts (loop for k below 4 collect
                   (let ((k k))
                     (egcl-thread:make-thread
                      (lambda ()
                        (let ((x 0.0) (above 0))
                          (dotimes (i 20000 (list x above))
                            (setq x (+ x (* 0.5 (mod i 4))))
                            (when (> (* 1.5 i) (+ k 29000)) (incf above))))))))))
         (mapcar #'egcl-thread:join-thread ts)))

;; Closures made on a thread's private pages survive collections, work
;; from other threads and can start new threads.
(defvar *old-closures* (make-array 500 :initial-element nil))
(egcl-ext:gc :full t)
(check "private-closures"
       (let ((ts (loop for k below 6 collect
                   (let ((k k))
                     (egcl-thread:make-thread
                      (lambda ()
                        (let ((s 0))
                          (dotimes (i 60000 s)
                            (let ((f (let ((i i)) (lambda () (+ i k)))))
                              (incf s (funcall f))
                              (when (zerop (mod i 499)) (setf (svref *old-closures* (mod (+ i k) 500)) f))
                              (when (zerop (mod i 20000)) (egcl-ext:gc)))))))))))
         (list (mapcar #'egcl-thread:join-thread ts)
               (progn (egcl-ext:gc :full t)
                      (loop for f across *old-closures* always (or (null f) (integerp (funcall f)))))
               (egcl-thread:join-thread
                (egcl-thread:make-thread
                 (lambda () (egcl-thread:join-thread (egcl-thread:make-thread (let ((x 41)) (lambda () (1+ x)))))))))))

;; Threads LOAD source in different packages at once. Each reader keeps
;; its own current package, and none leaks into this file's LOAD.
(defpackage :load-a (:use :cl))
(defpackage :load-b (:use :cl))
(defvar *load-dir* (merge-pathnames (format nil "egcl-thread-load-~D/" (random 1000000 (make-random-state t)))
                                    (uiop:temporary-directory)))
(check "load" (progn
                (ensure-directories-exist *load-dir*)
                (dolist (p '("LOAD-A" "LOAD-B"))
                  (with-open-file (out (merge-pathnames (format nil "~A.lisp" p) *load-dir*) :direction :output :if-exists :supersede)
                    (format out "(in-package :~A)~%" p)
                    (dotimes (i 30) (format out "(defun f~D () 'sym~D)~%" i i))))
                (mapc #'egcl-thread:join-thread
                      (loop for k below 4 collect
                        (let ((file (merge-pathnames (if (evenp k) "LOAD-A.lisp" "LOAD-B.lisp") *load-dir*)))
                          (egcl-thread:make-thread (lambda () (dotimes (r 5) (load file)))))))
                (list (loop for p in '("LOAD-A" "LOAD-B") sum
                        (loop for i below 30
                              for f = (find-symbol (format nil "F~D" i) p)
                              count (not (and f (fboundp f) (equal (package-name (symbol-package (funcall f))) p))))))))
;; LOAD sets *PACKAGE* from its reader after each form, so a leak shows here.
(check "load-package" (package-name *package*))

;; FMAKUNBOUND of an image function displaces its definition; from then
;; on READ-FUNCTION takes the locked path, and other threads see it gone.
;; Last: the rest of this process reads functions under the lock.
(check "displaced-image-function"
       (flet ((probe () (egcl-thread:join-thread
                         (egcl-thread:make-thread
                          (lambda () (list (fboundp 'uiop:getenv)
                                           (handler-case (progn (funcall 'uiop:getenv "HOME") :called)
                                             (undefined-function () :undefined))))))))
         (let ((before (probe)))
           (fmakunbound 'uiop:getenv)
           (list before (probe)))))

;; Bignum arithmetic, comparison and kernels (shifts, logical operations,
;; division, GCD, ISQRT and printed digits) allocate in a worker's own
;; buffer while threads run.
;; Their results must match the main thread's, computed alone.
(defun bignum-kernels (i)
  (let ((big (+ (expt 3 90) i)) (other (- (expt 2 100) (* 7 i))))
    (list (+ big other) (- big other) (* big other) (/ (* big 6) 3) (/ big 7)
          (< big other) (= big (+ big 0)) (- most-negative-fixnum) (/ most-negative-fixnum -1)
          (ash big 5) (ash big -40) (logand big other) (logior big other) (logxor big (- other))
          (multiple-value-list (floor big other)) (multiple-value-list (round (- big) 1000003))
          (gcd big (* other 12)) (isqrt big) (integer-length big) (logcount big)
          (format nil "~D ~X ~36R" big (- big) other))))
(check "bignum-kernels"
       (let ((expected (loop for i below 200 collect (bignum-kernels i))))
         (mapcar (lambda (thread) (equal (egcl-thread:join-thread thread) expected))
                 (loop repeat 4 collect
                   (egcl-thread:make-thread
                    (lambda () (loop for i below 200 collect (bignum-kernels i))))))))

;; RESTART-CASE, restarts and handlers in threads, which see the global
;; condition state rather than the main thread's bindings.
(check "restarts" (mapcar #'egcl-thread:join-thread
                          (list (egcl-thread:make-thread (lambda () (loop (restart-case (return 4) (again () nil)))))
                                (egcl-thread:make-thread (lambda () (restart-case (invoke-restart 'bar 7) (bar (v) (* v 2)))))
                                (egcl-thread:make-thread
                                 (lambda () (handler-bind ((error (lambda (c) (invoke-restart (find-restart 'use-value c) 9))))
                                              (restart-case (error "y") (use-value (v) v))))))))

;; SBCL parity relied on by bordeaux-threads: run-time TYPEP of the
;; thread classes, the initial thread's name and JOIN-THREAD :DEFAULT.
(defun typep-at-run-time (object type) (typep object type))
(check "run-time-typep" (list (typep-at-run-time (egcl-thread:make-mutex) 'egcl-thread:mutex)
                              (typep-at-run-time (egcl-thread:make-condition-variable) 'egcl-thread:condition-variable)
                              (typep-at-run-time (egcl-thread:current-thread) 'egcl-thread:thread)
                              (typep-at-run-time (egcl-thread:make-mutex) 'egcl-thread:condition-variable)
                              (typep-at-run-time 42 'egcl-thread:thread)))
(check "main-thread-name" (egcl-thread:thread-name (first (egcl-thread:all-threads))))
(check "join-default" (let ((thread (egcl-thread:make-thread (lambda () (sleep 5)))))
                        (sleep 0.1)
                        (egcl-thread:terminate-thread thread)
                        (multiple-value-list (egcl-thread:join-thread thread :default :failed))))
(check "join-no-default" (let ((thread (egcl-thread:make-thread (lambda () (sleep 5)))))
                           (sleep 0.1)
                           (egcl-thread:terminate-thread thread)
                           (egcl-thread:join-thread thread)))
