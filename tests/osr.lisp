;;; Exercise the same header state and Lisp source on both targets.
(in-package #:egcl.xc)
(defparameter *osr-test-path* *load-truename*)

(defun packet-loop-core ()
  (make-core-function :arity 3 :homes 8 :operations
    '((1 :save-values 2) (2 :constant 2 0) (3 :constant 3 0)
      (4 :constant 4 0) (5 :constant 5 1) (6 :bind-special 5 0)
      (7 :label head) (8 :add 3 3 5) (9 :add 4 4 1)
      (10 :branch-eq 3 0 done) (11 :jump head) (12 :label done)
      (13 :poll) (14 :bind-values 6) (15 :read-special 7 0)
      (16 :unbind-special) (17 :return 3 4 6 7))))

(defun nested-loop-core ()
  (let ((session (new-session)))
    (with-input-from-string (in "(defun counted (n m x)
                 (dotimes (i n (values i x))
                   (dotimes (j m) (+ x j))))")
      (lower-seed session (read-target (session-world session) in) nil))))

(defun protected-loop-caller (suspended)
  ;; Keep a caller packet across CATCH. THROW delivers either the loop
  ;; result or the original arguments while cleanup runs the loop.
  (make-core-function :arity 3 :homes 10 :operations
    `((1 :constant 3 0) (2 :bind-special 3 0) (3 :save-values 2)
      (4 :push-catch 2 done) (5 :push-cleanup cleanup)
      ,(if suspended '(6 :save-values 0 1 2) '(6 :save-call nil 0 0 1 2))
      (7 :throw 2)
      (8 :label cleanup)
      ,@(when suspended '((9 :call 4 0 0 1 2)))
      (10 :read-special 4 0) (11 :constant 5 1) (12 :add 4 4 5)
      (13 :write-special 4 0) (14 :end-cleanup)
      (15 :label done) (16 :bind-values 6 7 8) (17 :bind-values 9)
      ,@(when (eq suspended :retry) '((21 :call 4 0 0 1 2)))
      (18 :read-special 4 0) (19 :unbind-special) (20 :return 6 7 8 9 4))))

(defun recursive-loop-core ()
  (make-core-function :arity 2 :homes 6 :operations
    '((1 :constant 2 0) (2 :constant 3 1) (3 :branch-eq 0 2 ready)
      (4 :sub 4 0 3) (14 :sub 5 1 3) (5 :save-call nil 0 4 5) (6 :bind-values 5)
      (7 :label ready) (8 :label head) (9 :add 2 2 3)
      (10 :branch-eq 2 1 done) (11 :jump head) (12 :label done)
      (13 :return 0 2))))

(defun local-loop-core (&optional (source "preview/protected.lisp"))
  (let ((session (new-session)))
    (with-open-file (in (merge-pathnames source *osr-test-path*))
      (lower-seed session (read-target (session-world session) in) nil))))
