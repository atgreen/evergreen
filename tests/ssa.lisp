;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Loaded by the native integration test after bootstrap compilation.
(in-package #:egcl.xc)

(defun test-core (arity homes ops)
  (make-core-function :name 'fixture :arity arity :homes homes :operations ops))

;; A CONS safepoint precedes consumption of both operands. At the next
;; call only the pair survives. Its result slot is still uninitialized.
(let* ((ops '((1 :cons 2 0 1) (2 :call 3 0 0) (3 :poll) (4 :return 2 3)))
       (core (test-core 2 4 ops))
       (roots (saved-t1-roots core)))
  (assert (= #b0011 (gethash 1 roots)))
  (assert (= #b0100 (gethash 2 roots)))
  (assert (= #b1100 (gethash 3 roots))))
;; Both branch arms need roots while the callee runs, even though
;; neither input is an argument to that call.
(let* ((ops '((1 :call 2 0) (2 :branch-nil 2 skip)
              (3 :return 0) (4 :label skip) (5 :return 1)))
       (roots (saved-t1-roots (test-core 2 4 ops))))
  (assert (= #b11 (gethash 1 roots))))
;; Keep the dense entry if a path reads an initially zero local, a
;; recovery path consumes a saved packet, or a landing pad is present.
(dolist (ops '(((1 :branch-nil 0 skip) (2 :copy 1 0) (3 :label skip) (4 :return 1))
               ((1 :save-call nil 0 0) (2 :return-saved))
               ((1 :push-catch 0 done) (2 :pop-catch) (3 :return 0)
                (4 :label done) (5 :return-saved))))
  (assert (not (saved-t1-roots (test-core 1 3 ops)))))

;; A copied value is a snapshot until its final read. Neither a write
;; to the source after that read nor a repeated input needs a new home.
(flet ((forward (ops &optional types)
         (let ((core (test-core 1 5 (copy-tree ops))))
           (setf (core-function-types core) types)
           (forward-block-copies core)
           (core-function-operations core))))
  (assert (equal '((2 :add 3 0 0) (3 :nil 0) (4 :return 3))
                 (forward '((1 :copy 2 0) (2 :add 3 2 2) (3 :nil 0) (4 :return 3)))))
  (assert (equal '((2 :save-values 0 0) (3 :bind-values 3 4) (4 :return 3 4))
                 (forward '((1 :copy 2 0) (2 :save-values 2 0)
                            (3 :bind-values 3 4) (4 :return 3 4)))))
  (let ((ops '((1 :copy 2 0) (2 :return 2))))
    (assert (equal ops (forward ops '((2 . fixnum))))))
  (dolist (ops '(((1 :copy 2 0) (2 :nil 0) (3 :return 2 0))
                 ((1 :copy 2 0) (2 :save-values 2) (3 :bind-values 0) (4 :return 2))
                 ((1 :copy 2 0) (2 :add 0 2 2) (3 :return 0))
                 ((1 :copy 2 0) (2 :label join) (3 :return 2))
                 ((1 :copy 2 0) (2 :nil 2) (3 :return 2))
                 ((1 :nil 2) (2 :copy 2 0) (3 :return 2))
                 ((1 :copy 0 2) (2 :return 0))))
    (assert (equal ops (forward ops))))
  (assert (equal '((2 :copy 3 0) (3 :nil 0) (4 :return 3))
                 (forward '((1 :copy 2 0) (2 :copy 3 2) (3 :nil 0) (4 :return 3))))))

;; A fresh result can flow through a chain of copies into its final home.
;; The last read, a label, and an aliased destination each constrain this.
(flet ((packed (ops)
         (let ((core (test-core 1 5 (copy-tree ops))))
           (pack-local-homes core)
           (core-function-operations core))))
  (let ((ops (packed '((1 :car 2 0) (2 :copy 3 2) (3 :copy 4 3) (4 :return 4)))))
    (assert (equal '(1 4) (mapcar #'first ops)))
    (assert (eql (third (first ops)) (third (second ops)))))
  (dolist (ops '(((1 :car 2 0) (2 :copy 3 2) (3 :return 2 3))
                 ((1 :car 2 0) (2 :copy 0 2) (3 :return 0))
                 ((1 :car 2 0) (2 :label join) (3 :copy 3 2) (4 :return 3))))
    (assert (find :copy (packed ops) :key #'second))))

;; The count and environment keep their positions. The typed local
;; moves before the two temporaries, whose lifetimes do not overlap.
(let ((core (make-core-function
             :name 'typed-frame :arity 2 :minimum 1 :rest-p t :homes 6
             :types '((0 . fixnum) (5 . fixnum))
             :operations (copy-tree '((1 :environment 2) (2 :copy 3 0)
                                      (3 :copy 5 3) (4 :copy 4 5) (5 :return 4 5))))))
  (dotimes (i 2)
    (pack-local-homes core)
    (assert (= 5 (core-function-homes core)))
    (assert (equal '((0 . fixnum) (3 . fixnum)) (core-function-types core)))
    (assert (equal '((1 :environment 2) (2 :copy 4 0) (3 :copy 3 4)
                     (4 :copy 4 3) (5 :return 4 3))
                   (core-function-operations core)))))

(let ((ops '((1 :constant 1 2)
             (2 :constant 2 3)
             (3 :fixnum-add 1 1 2 slow)
             (4 :constant 3 17)
             (5 :call 4 0 0 1)
             (6 :return 4)
             (7 :label slow)
             (8 :return 1))))
  (egcl.abi::save-test "CALL-SUM" 42 1 1 5 ops))

(load "../tests/single.lisp")
(let* ((core (single-core))
       (ops (core-function-operations core)))
  (egcl.abi::save-test "F32-TEMPLATE" 43 1 3 5 ops))

;; The tagged owner and tagged byte offset are ordinary recovery operands.
;; No base+offset address is formed until after returning from the poll.
(egcl.abi::save-test "POLL-BASE" 44 1 2 3
  '((1 :poll)
    (2 :cons-ref 2 0 1)
    (3 :return 2)))
(egcl.abi::save-test "POLL-OUTER" 45 1 2 5
  '((1 :call 2 0 0 1)
    (2 :cons-ref 3 0 1)
    (3 :cons 4 2 0)
    (4 :return 2 3 4)))
