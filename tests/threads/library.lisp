;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with library.expected.
;;;
;;; Library tables shared by every thread: generic function caches while
;;; methods are added, class instantiation, the printer, reader and FORMAT,
;;; one synchronized table under growth, removal and iteration, and INTERN.

(defpackage :library-tests (:use :cl))
(in-package :library-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defun spawn (n fn)
  (loop for k below n collect
    (let ((k k))
      (egcl-thread:make-thread (lambda () (handler-case (funcall fn k) (error (e) (list :error (type-of e)))))))))
(defun join-all (threads) (mapcar #'egcl-thread:join-thread threads))

(defgeneric area (shape))
(defclass square () ((side :initarg :side)))
(defmethod area ((s square)) (* (slot-value s 'side) (slot-value s 'side)))

;; One thread loads 30 classes and their methods while three dispatch.
(defvar *classes* (merge-pathnames (format nil "egcl-thread-classes-~D.lisp" (random 1000000 (make-random-state t)))
                                   (uiop:temporary-directory)))
(with-open-file (out *classes* :direction :output :if-exists :supersede)
  (format out "(in-package :library-tests)~%")
  (dotimes (i 30)
    (format out "(defclass shape-~D () ())~%(defmethod area ((s shape-~D)) ~D)~%" i i i)))
(check "dispatch" (join-all (spawn 4 (lambda (k)
                                       (if (zerop k)
                                           (progn (load *classes*) :loaded)
                                           (let ((s (make-instance 'square :side 3)) (sum 0))
                                             (dotimes (i 20000) (incf sum (area s)))
                                             sum))))))
(check "new-methods" (loop for i below 30 sum (area (make-instance (find-symbol (format nil "SHAPE-~D" i))))))

(check "make-instance" (join-all (spawn 4 (lambda (k) k (loop for i below 3000 sum (area (make-instance 'square :side (mod i 7))))))))

(check "print-read" (join-all (spawn 4 (lambda (k)
                                         (loop for i below 3000
                                               for form = (list k i "s" 1.5d0 #\a :kw (vector i))
                                               count (equalp (read-from-string (prin1-to-string form)) form))))))
(check "format" (join-all (spawn 4 (lambda (k)
                                     (loop for i below 3000
                                           count (string= (format nil "~D-~A-~,2F" i k 1.5) (format nil "~D-~A-1.50" i k)))))))

;; Each thread adds 3000 keys and removes every other one, iterating as it goes.
(defvar *table* (make-hash-table :test 'equal :synchronized t))
(check "table" (join-all (spawn 4 (lambda (k)
                                    (dotimes (i 3000)
                                      (setf (gethash (list k i) *table*) i)
                                      (when (oddp i) (remhash (list k (1- i)) *table*))
                                      (when (zerop (mod i 500))
                                        (let ((n 0)) (maphash (lambda (key value) key value (incf n)) *table*))))
                                    (loop for i from 1 below 3000 by 2 count (eql (gethash (list k i) *table*) i))))))
(check "table-count" (hash-table-count *table*))

(check "intern" (join-all (spawn 4 (lambda (k) k
                                     (loop for i below 2000
                                           count (eq (intern (format nil "SYM-~D" (mod i 500)) :library-tests)
                                                     (intern (format nil "SYM-~D" (mod i 500)) :library-tests)))))))
(check "interned" (loop for i below 500 count (find-symbol (format nil "SYM-~D" i) :library-tests)))
