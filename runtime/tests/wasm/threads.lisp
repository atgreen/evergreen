;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Threads and fibers that take turns on WebAssembly's one native thread.
;;;   node runtime/wasm/egcl.mjs EGCL --load runtime/tests/wasm/threads.lisp
;;; tests/threads has the cases that every target shares.
(defpackage :wasm-threads (:use :cl :egcl-thread :egcl-fiber))
(in-package :wasm-threads)

(defvar *failed* 0)
(defmacro check (name expected form)
  `(let ((value (handler-case ,form (error (e) (list :error (princ-to-string e))))))
     (unless (equalp value ,expected)
       (incf *failed*)
       (format t "~A: ~S, not ~S~%" ,name value ,expected))))
(defun run (&rest functions)
  (mapcar #'join-thread (mapcar #'make-thread functions)))

;; Each fiber's frames hold a list that the collector moves while it waits.
(defun build (n tag)
  (let ((rows nil))
    (dotimes (i n rows)
      (push (list tag i (* i 1.5d0)) rows)
      (when (zerop (mod i 100)) (fiber-yield)))))
(defun intact-p (rows n tag)
  (and (= n (length rows))
       (loop for (this i x) in rows for k downfrom (1- n)
             always (and (eq this tag) (= i k) (= x (* k 1.5d0))))))
(check "collections" '(t t t t t t)
       (run-fibers (loop for k below 6
                         collect (let ((tag (list k)))
                                   (make-fiber (lambda ()
                                                 (let ((rows (build 5000 tag)))
                                                   (when (= (first tag) 3) (egcl-ext:gc))
                                                   (intact-p rows 5000 tag))))))
                   :carrier-count 2))

;; These loops call nothing, so only a poll can give way.
(defvar *flag* nil)
(check "thread in a loop" :seen
       (let ((thread (make-thread (lambda () (loop until *flag*) :seen))))
         (thread-yield)
         (setf *flag* t)
         (values (join-thread thread))))
(check "main in a loop" :seen
       (progn (setf *flag* nil)
              (make-thread (lambda () (setf *flag* t)))
              (loop until *flag*)
              :seen))

;; T2 keeps values in locals, which a poll must save.
(defun mix (n seed)
  (declare (optimize speed))
  (let ((a seed) (b 1) (c 2))
    (dotimes (i n (list a b c))
      (setf a (logand (+ a (* i 3) b) #xffffff) b (logxor b (logand a 255)) c (logand (+ c a) #xffffff)))))
(dotimes (i 200) (mix 5000 i))
(let ((expected (loop for k below 4 collect (mix 3000000 k))))
  (check "registers" expected
         (apply #'run (loop for k below 4 collect (let ((k k)) (lambda () (mix 3000000 k)))))))

;; Handlers run nested in the runtime, where a thread cannot return.
(check "yield in a handler" '(:left :left)
       (flet ((work ()
                (catch 'left
                  (handler-bind ((error (lambda (c) (declare (ignore c)) (thread-yield) (sleep 0.01)
                                          (throw 'left :left))))
                    (car (read-from-string "5"))))))
         (run #'work #'work)))
(defvar *lock* (make-mutex))
(check "wait in a handler for a lock" '(:held :got)
       (run (lambda () (with-mutex (*lock*) (sleep 0.05) :held))
            (lambda ()
              (catch 'left
                (handler-bind ((error (lambda (c) (declare (ignore c)) (with-mutex (*lock*) (throw 'left :got)))))
                  (car (read-from-string "5")))))))

(defvar *special* 0)
(check "bindings" '(0 1 2 3)
       (apply #'run (loop for k below 4
                          collect (let ((k k))
                                    (lambda ()
                                      (let ((*special* k))
                                        (dotimes (i 50 *special*)
                                          (thread-yield)
                                          (unless (= *special* k) (return :mixed)))))))))
(check "cleanup" '(:thrown :clean)
       (let ((log nil))
         (append (run (lambda ()
                        (catch 'out
                          (unwind-protect (progn (thread-yield) (throw 'out :thrown))
                            (thread-yield)
                            (push :clean log)))))
                 log)))

(defun depth (n) (if (zerop n) (progn (thread-yield) 0) (1+ (depth (1- n)))))
(defun endless (n) (1+ (endless n)))
(check "deep stacks" '(20000 20000) (run (lambda () (depth 20000)) (lambda () (depth 20000))))
(check "stack overflow" '(:storage)
       (run (lambda () (handler-case (endless 1) (storage-condition () :storage)))))

;; A thread runs above the one that waits for it, on the engine's one stack.
(defun join-at (n) (if (zerop n) (first (run (lambda () (depth 3000)))) (1+ (join-at (1- n)))))
(check "deep on deep" t (loop for n from 0 below 1500 by 25 always (= (join-at n) (+ n 3000))))

(check "sleep together" t
       (let ((start (get-internal-real-time)))
         (apply #'run (loop repeat 5 collect (lambda () (sleep 0.4))))
         (< (- (get-internal-real-time) start) (* 1.2 internal-time-units-per-second))))
(check "many fibers" 2000
       (reduce #'+ (run-fibers (loop repeat 2000 collect (make-fiber (lambda () (fiber-yield) 1)))
                               :carrier-count 1)))
(check "profiler" :unsupported
       (handler-case (egcl-profile:start-profiling) (error () :unsupported)))

(format t "Threads: ~:[~D failed~;all passed~]~%" (zerop *failed*) *failed*)
