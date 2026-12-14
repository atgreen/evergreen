;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun profile-caller ()
  (make-core-function :arity 1 :homes 3
    :operations '((1 :constant 2 0) (2 :write-special 2 0)
                  (3 :call 1 1 0) (4 :read-special 2 0) (5 :return 1 2))))

(defun profile-leaf ()
  ;; Recovery must not repeat the special increment before the second add.
  (make-core-function :arity 1 :homes 3
    :operations '((1 :read-special 1 0) (2 :constant 2 1)
                  (3 :add 1 1 2) (4 :write-special 1 0)
                  (5 :add 0 0 1) (6 :poll) (7 :return 0))))

(defun test-profiled-path (leaf target)
  (let* ((caller (profile-caller))
         (token (1+ (ash 33 32)))
         (call egcl.abi::+profile-call+)
         (tags egcl.abi::+profile-tags+))
    (labels ((resolve (def rev)
               (when (= rev 1) (case def (131 caller) (33 leaf))))
             (job (bins &optional (parent caller) (child leaf))
               (let* ((batch `(:egcl-profile 1 (131 1 3 ,call 9000 0 ,@bins)
                                               (33 1 5 ,tags 9000 0 (1 300))))
                      (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) #'resolve)))
                 (profiled-inline-job
                  (build-pruned-ssa parent 131 1) snapshot
                  (lambda (def rev) (when (and (= def 33) (= rev 1)) child))
                  :target target))))
      (let* ((hot (list (list token 300)))
             (selected (job hot))
             (opaque (copy-core-function caller))
             (wrong (copy-core-function leaf)))
        (setf (core-function-notinline opaque) '(3)
              (core-function-arity wrong) 2)
        (when (eq target :arm64)
          (let ((large (copy-core-function leaf)))
            (setf (core-function-homes large) 28)
            (assert (null (job hot caller large)))))
        (assert (null (job hot opaque)))
        (assert (null (job hot caller wrong)))
        (assert (null (job (list (list token 255)))))
        (assert (null (job (list (list (1+ token) 300)))))
        (assert (null (job (list (list token 150) (list (+ token (ash 1 32)) 150)))))
        (assert (equal '(131 33) (mapcar #'first (inline-job-path selected))))
        (let ((guards (selected-guards (inline-job-machine selected))))
          (assert (= 1 (length guards)))
          (let ((frames (gethash (caar guards) (inline-job-sites selected))))
            (assert (equal '(3 5) (mapcar #'inline-frame-site frames)))))
        (values caller selected)))))

(defun branching-path (packet)
  ;; Caller and child deliberately reuse DONE. The early caller return
  ;; bypasses the selected call entirely. The early child returns no values.
  (let ((parent (make-core-function :arity 3 :homes 5
                  :operations `((1 :branch-nil 0 done) (7 :write-special 0 0)
                                ,@(if packet '((2 :save-call nil 0 0 1 2) (3 :bind-values 3 4))
                                      '((2 :call 3 0 0 1 2) (3 :copy 4 3)))
                                (8 :read-special 1 0) (4 :return 3 4 2 1)
                                (9 :add 1 1 1) ; dead after RETURN
                                (5 :label done) (6 :return 0))))
        (child (make-core-function :arity 3 :homes 6
                 :operations '((1 :constant 3 0) (2 :constant 4 1)
                               (3 :branch-eq 0 3 done)
                               (4 :label head) (5 :poll)
                               (7 :add 3 3 4) (8 :exit-ge 0 3 head)
                               (9 :write-special 3 0) (10 :add 5 1 0) (11 :return 5 2)
                               (12 :label done) (13 :return)))))
    (list (list (if packet 342 341) parent 2) (list 340 child nil))))

(defun pressure-core ()
  (make-core-function :arity 2 :homes 4
    :operations '((1 :branch-eq 0 1 right)
                  (2 :poll) (3 :copy 2 0) (10 :constant 3 0) (4 :jump done)
                  (5 :label right) (6 :poll) (7 :copy 2 1) (11 :constant 3 1)
                  (8 :label done) (9 :return 2 3))))

(defun pressure-machine (target hot)
  (let* ((batch `(:egcl-profile 1 (360 1 1 ,egcl.abi::+profile-branch+ 1000 0
                                       (,(1+ hot) 1000))))
         (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t)))
         (m (build-profiled-machine (pressure-core) 360 1 snapshot :target target)))
    (attach-assignment m (list (first (register-bank target))))))
