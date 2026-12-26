;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with code-install.expected.

;;; Code installed by one thread must run correctly on the others at once.
;;; On AArch64 this depends on the installer's cache maintenance: new text
;;; is written while its pages are not executable, cleaned and invalidated
;;; before they become executable, and published only after that.

(defpackage :code-install-tests (:use :cl))
(in-package :code-install-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defconstant +installers+ 2)
(defconstant +runners+ 3)
(defconstant +functions+ 500)

;; Each installer publishes its newest function with the value it must return.
(defvar *latest* (make-array +installers+ :initial-element nil))
(defvar *done* nil)

(defun install (index)
  ;; Every function is new code at a new address.
  (let ((bad 0))
    (dotimes (i +functions+)
      (let* ((k (+ (* index 100000) i))
             (f (compile nil `(lambda (x) (+ x ,k)))))
        (unless (= (funcall f 1) (1+ k)) (incf bad))
        (setf (svref *latest* index) (cons k f))))
    bad))

(defun run ()
  ;; Call whatever was published last, as soon as it appears.
  (let ((calls 0) (bad 0))
    (loop until *done*
          do (dotimes (j +installers+)
               (let ((entry (svref *latest* j)))
                 (when entry
                   (incf calls)
                   (unless (= (funcall (cdr entry) 2) (+ (car entry) 2)) (incf bad))))))
    (list (plusp calls) bad)))

(check "concurrent-install"
       (let* ((runners (loop repeat +runners+ collect (egcl-thread:make-thread #'run :name "runner")))
              (installers (loop for i below +installers+
                                collect (let ((i i)) (egcl-thread:make-thread (lambda () (install i)) :name "installer")))))
         (let ((installed (mapcar #'egcl-thread:join-thread installers)))
           (setf *done* t)
           (list installed (mapcar #'egcl-thread:join-thread runners)))))

;; Every published function still returns its own value afterwards.
(check "final" (loop for entry across *latest* always (= (funcall (cdr entry) 0) (car entry))))
