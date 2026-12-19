;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with profiler.expected.
;;;
;;; EGCL-PROFILE samples Lisp stacks from a sampler thread (lisp/profile.lisp,
;;; runtime/src/code/sampler.rs).

(defpackage :profiler-tests (:use :cl))
(in-package :profiler-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defun hot-loop (n) (let ((s 0)) (dotimes (i n s) (setf s (logand (+ s (* i 3)) #xffffff)))))
(defun driver (seconds)
  (let ((end (+ (get-internal-real-time) (* seconds internal-time-units-per-second))))
    (loop while (< (get-internal-real-time) end) sum (hot-loop 200000))))

;; A leaf with no poll of its own: at the caller's backedge poll it has
;; already returned, so only the observed PC can charge it.
(declaim (notinline small-leaf))
(defun small-leaf (x) (logand (+ (* x 7) (ash x -3) (logxor x 12345)) #xfffff))
(defun outer-loop (n) (let ((s 0)) (dotimes (i n s) (setf s (logand (+ s (small-leaf i)) #xffffff)))))

(defun entry (profile name &rest options)
  (find name (apply #'egcl-profile:flat profile options) :key #'egcl-profile:entry-name :test #'string=))

(defvar *p* (progn (egcl-profile:with-profiling (:interval 0.002) (driver 0.5))
                   egcl-profile:*profile*))

(check "hot" (let* ((n (egcl-profile:profile-sample-count *p*))
                    (e (entry *p* "PROFILER-TESTS::HOT-LOOP")))
               (list (> n 50) (> (egcl-profile:entry-self e) (* 0.8 n))
                     (> (egcl-profile:entry-observed-self e) (* 0.8 n))
                     (= n (egcl-profile:entry-total (entry *p* "PROFILER-TESTS::DRIVER"))))))

(check "tiers" (every (lambda (s) (member (egcl-profile:sample-tier s) '(1 2)))
                      (egcl-profile:profile-samples *p*)))

(check "callers" (list (car (first (egcl-profile:callers *p* 'hot-loop)))
                       (car (first (egcl-profile:callees *p* 'driver)))))

(check "tree" (let ((tree (egcl-profile:call-tree *p*)))
                (labels ((find-path (node names)
                           (or (null names)
                               (let ((child (find (first names) (cddr node) :key #'first :test #'string=)))
                                 (and child (find-path child (rest names))))))
                         (deep (node)
                           (or (find-path node '("PROFILER-TESTS::DRIVER" "PROFILER-TESTS::HOT-LOOP"))
                               (some #'deep (cddr node)))))
                  (list (= (second tree) (egcl-profile:profile-sample-count *p*)) (deep tree)))))

(check "reports" (let ((text (with-output-to-string (s)
                               (egcl-profile:report *p* :stream s :limit 3)
                               (egcl-profile:report *p* :type :graph :stream s))))
                   (and (search "PROFILER-TESTS::HOT-LOOP" text) t)))

;; Safepoint bias: the corrected self count charges the leaf the signal
;; found running (Linux x86-64). The polled one charges its caller.
(check "bias" (progn
               (egcl-profile:with-profiling (:interval 0.001)
                 (let ((end (+ (get-internal-real-time) (* 0.4 internal-time-units-per-second))))
                   (loop while (< (get-internal-real-time) end) do (outer-loop 100000))))
               (let* ((p egcl-profile:*profile*)
                      (leaf (entry p "PROFILER-TESTS::SMALL-LEAF"))
                      (observed (entry p "PROFILER-TESTS::SMALL-LEAF" :attribution :observed)))
                 (list (zerop (if observed (egcl-profile:entry-self observed) 0))
                       (if (and (member :x86-64 *features*) (member :linux *features*))
                           (and leaf (> (egcl-profile:entry-corrected-self leaf) 0)
                                (= (egcl-profile:entry-corrected-self leaf) (egcl-profile:entry-self leaf))
                                (zerop (egcl-profile:entry-observed-self leaf)))
                           t)))))

;;; A minimal JSON reader: signals an error unless TEXT is one JSON value.
(defun parse-json (text)
  (let ((i 0) (n (length text)))
    (labels ((peek () (and (< i n) (char text i)))
             (next () (prog1 (char text i) (incf i)))
             (ws () (loop while (and (peek) (member (peek) '(#\Space #\Tab #\Newline #\Return))) do (incf i)))
             (expect (c) (ws) (unless (eql (peek) c) (error "Expected ~C at ~D" c i)) (incf i))
             (str () (expect #\")
               (with-output-to-string (o)
                 (loop (let ((c (next)))
                         (cond ((eql c #\") (return))
                               ((eql c #\\) (let ((e (next)))
                                              (if (eql e #\u) (progn (parse-integer text :start i :end (+ i 4) :radix 16) (incf i 4))
                                                  (unless (find e "\"\\/bfnrt") (error "Bad escape")))))
                               ((< (char-code c) 32) (error "Control character"))
                               (t (write-char c o)))))))
             (num () (let ((start i))
                       (loop while (and (peek) (find (peek) "-+.eE0123456789")) do (incf i))
                       (when (= start i) (error "Expected a value at ~D" i))
                       (read-from-string text t nil :start start :end i)))
             (value () (ws)
               (case (peek)
                 (#\{ (incf i) (ws)
                  (if (eql (peek) #\}) (progn (incf i) '(:object))
                      (cons :object (loop collect (let ((k (str))) (expect #\:) (cons k (value)))
                                          do (ws) until (eql (peek) #\}) do (expect #\,)
                                          finally (incf i)))))
                 (#\[ (incf i) (ws)
                  (if (eql (peek) #\]) (progn (incf i) #())
                      (coerce (loop collect (value) do (ws) until (eql (peek) #\]) do (expect #\,)
                                    finally (incf i))
                              'vector)))
                 (#\" (str))
                 (t (cond ((and (<= (+ i 4) n) (string= text "true" :start1 i :end1 (+ i 4))) (incf i 4) t)
                          ((and (<= (+ i 5) n) (string= text "false" :start1 i :end1 (+ i 5))) (incf i 5) :false)
                          ((and (<= (+ i 4) n) (string= text "null" :start1 i :end1 (+ i 4))) (incf i 4) :null)
                          (t (num)))))))
      (prog1 (value) (ws) (when (< i n) (error "Trailing text at ~D" i))))))

(defun field (object &rest keys)
  (dolist (k keys object)
    (setf object (if (stringp k) (cdr (assoc k (cdr object) :test #'string=)) (aref object k)))))

(defun scratch (name) (format nil "~A/egcl-profiler-test-~D-~A" (or (uiop:getenv "TMPDIR") "/tmp") (egcl-posix:getpid) name))

(check "speedscope" (let ((file (scratch "speedscope.json")))
                      (unwind-protect
                           (let* ((json (parse-json (with-open-file (in (egcl-profile:write-speedscope *p* file))
                                                      (let ((s (make-string (file-length in))))
                                                        (subseq s 0 (read-sequence s in))))))
                                  (frames (field json "shared" "frames"))
                                  (profile (field json "profiles" 0))
                                  (samples (field profile "samples")))
                             (list (field json "$schema")
                                   (field profile "type")
                                   (= (length samples) (length (field profile "weights"))
                                      (egcl-profile:profile-sample-count *p*))
                                   (every (lambda (stack) (every (lambda (k) (< -1 k (length frames))) stack)) samples)
                                   (and (find "PROFILER-TESTS::HOT-LOOP" frames :key (lambda (f) (field f "name")) :test #'equal) t)))
                        (when (probe-file file) (delete-file file)))))

(defun rows (profile)
  (mapcar (lambda (e) (list (egcl-profile:entry-name e) (egcl-profile:entry-self e)
                            (egcl-profile:entry-observed-self e) (egcl-profile:entry-total e)
                            (egcl-profile:entry-t1 e) (egcl-profile:entry-t2 e)))
          (egcl-profile:flat profile)))

(defun stacks (profile)
  (map 'list (lambda (s)
               (list (egcl-profile:sample-time s) (egcl-profile:sample-thread s) (egcl-profile:sample-tier s)
                     (mapcar (lambda (f) (list (egcl-profile:function-info-name f) (egcl-profile:function-info-tier f)))
                             (egcl-profile:sample-frames profile s))))
       (egcl-profile:profile-samples profile)))

(check "round-trip" (let ((file (scratch "saved.prof")))
                      (unwind-protect
                           (let ((copy (egcl-profile:load-profile (egcl-profile:save-profile *p* file))))
                             (list (= (egcl-profile:profile-sample-count copy) (egcl-profile:profile-sample-count *p*))
                                   (equal (rows copy) (rows *p*))
                                   (equal (stacks copy) (stacks *p*))
                                   (every (lambda (c) (zerop (egcl-profile:change-delta c)))
                                          (egcl-profile:compare *p* copy))
                                   (progn (with-open-file (out file :direction :output :if-exists :append)
                                            (write-string "(junk" out))
                                          (handler-case (progn (egcl-profile:load-profile file) :loaded)
                                            (egcl-profile:invalid-profile () :invalid)))))
                        (when (probe-file file) (delete-file file)))))

(check "compare" (let* ((q (egcl-profile:with-profiling (:interval 0.002)
                             (let ((end (+ (get-internal-real-time) (* 0.3 internal-time-units-per-second))))
                               (loop while (< (get-internal-real-time) end) do (outer-loop 100000)))
                             egcl-profile:*profile*))
                        (changes (egcl-profile:compare *p* q))
                        (hot (find "PROFILER-TESTS::HOT-LOOP" changes :key #'egcl-profile:change-name :test #'string=)))
                   (list (< (egcl-profile:change-delta hot) -0.5)
                         (= (egcl-profile:change-after-share hot) 0)
                         (progn (egcl-profile:print-comparison changes :stream (make-broadcast-stream)) t))))

;; Only the selected thread, and never more samples than asked for.
(check "threads" (let* ((done (list nil))
                        (th (egcl-thread:make-thread (lambda () (loop until (car done) do (hot-loop 100000))))))
                   (egcl-profile:with-profiling (:interval 0.002 :threads (list th) :max-samples 20)
                     (driver 0.3))
                   (setf (car done) t)
                   (egcl-thread:join-thread th)
                   (let ((p egcl-profile:*profile*))
                     (list (length (egcl-profile:profile-threads p))
                           (not (member 0 (egcl-profile:profile-threads p)))
                           (= 20 (egcl-profile:profile-sample-count p))
                           (plusp (egcl-profile:profile-dropped p))))))

(check "errors" (list (handler-case (egcl-profile:stop-profiling) (error () :not-recording))
                      (progn (egcl-profile:start-profiling)
                             (prog1 (handler-case (egcl-profile:start-profiling) (error () :already))
                               (egcl-profile:stop-profiling)))
                      (egcl-profile:profiling-p)))

;; A profile holds names and numbers, not code: redefining a sampled
;; function leaves the profile intact.
(check "retired" (progn (defun hot-loop (n) n)
                        (list (every (lambda (f) (and (stringp (egcl-profile:function-info-name f))
                                                      (integerp (egcl-profile:function-info-definition f))))
                                     (egcl-profile:profile-functions *p*))
                              (egcl-profile:entry-name (first (egcl-profile:flat *p*))))))
