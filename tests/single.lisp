;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun product-core ()
  (make-core-function :arity 2 :homes 3
    :operations '((1 :rational-product 2 0 1) (2 :return 2 0 1))))

(defun u16le-core ()
  (make-core-function :arity 2 :homes 3
    :operations '((1 :u16le 2 0 1) (2 :return 2 0 1))))

(defun right-shift-core ()
  (make-core-function :arity 2 :homes 3
    :operations '((1 :ash-right 2 0 1) (2 :return 2 0 1))))

(defun single-cast-core ()
  (make-core-function :arity 2 :homes 5
    :operations '((1 :bits-single 2 0)
                  (2 :single-bits 3 1)
                  (3 :tag-test 4 1 0 :single-float)
                  (4 :return 2 3 4))))

(defun single-core ()
  (make-core-function :arity 3 :homes 5
    :operations '((1 :single-mul 3 0 1)
                  (2 :single-add 4 3 2)
                  (3 :return 4 3 0))))

(defun single-exit-core ()
  ;; A rational fourth argument resumes T1 between the two FP operations.
  (make-core-function :arity 4 :homes 6
    :operations '((1 :single-mul 4 0 1)
                  (2 :add 3 3 3)
                  (3 :single-add 5 4 2)
                  (4 :return 5 4 0))))

(defun single-pressure-core ()
  ;; The first product survives two uses of another result and a poll.
  (make-core-function :arity 4 :homes 8
    :operations '((1 :single-mul 4 0 1)
                  (2 :single-add 5 2 3)
                  (3 :single-mul 6 5 5)
                  (4 :single-add 7 4 6)
                  (5 :single-add 5 7 4)
                  (6 :poll)
                  (7 :single-add 6 5 4)
                  (8 :return 6 7 4))))

(defun single-pressure-machine (target n)
  (let* ((machine (build-live-machine (single-pressure-core) 366 1 :target target))
         (bank (subseq (reverse (single-register-bank target)) 0 n))
         (plan (assign-machine machine :bank (subseq (register-bank target) 0 n)
                                      :single-bank bank)))
    (setf (machine-function-assignment machine) plan)
    machine))

(defun single-reuse-core ()
  ;; The first pair is needed again while the product is still live.
  (make-core-function :arity 2 :homes 6
    :operations '((1 :single-mul 2 0 1)
                  (2 :single-add 3 1 0)
                  (3 :single-mul 4 0 0)
                  (4 :single-add 5 2 3)
                  (5 :poll)
                  (6 :single-add 3 0 1)
                  (7 :return 5 4 3))))

(defun single-reuse-machine (target n)
  (let* ((machine (build-live-machine (single-reuse-core) 374 1 :target target))
         (bank (subseq (reverse (single-register-bank target)) 0 n)))
    (setf (machine-function-assignment machine) (assign-machine machine :single-bank bank))
    machine))

(defun double-cast-core ()
  (make-core-function :arity 2 :homes 6
    :operations '((1 :words-double 2 0 1)
                  (2 :poll)
                  (3 :double-low 3 2)
                  (4 :double-high 4 2)
                  (5 :tag-test 5 2 1 :double-float)
                  (6 :return 3 4 5))))

(defun progv-core ()
  (make-core-function :arity 2 :homes 4
    :operations '((1 :bind-special 1 0)
                  (2 :bind-progv 0)
                  (3 :poll)
                  (4 :read-special 2 0)
                  (5 :end-progv)
                  (6 :read-special 3 0)
                  (7 :unbind-special)
                  (8 :return 2 3))))

(defun character-core ()
  (make-core-function :arity 2 :homes 4
    :operations '((1 :code-char 2 0)
                  (2 :char-code 3 1)
                  (3 :return 2 3))))

(defun generic-sum-core ()
  ;; Both helpers can destroy caller registers. Keep X and Y live until
  ;; return, and consume Z after the first slow path.
  (make-core-function :arity 3 :homes 4
    :operations '((1 :add 3 0 1) (2 :sub 3 3 2) (3 :return 3 0 1))))

(defun rational-core ()
  (make-core-function :arity 2 :homes 5
    :operations '((1 :rational-divide 2 0 1)
                  (2 :rational-numerator 3 2)
                  (3 :rational-denominator 4 2)
                  (4 :return 3 4))))

(defun complex-core ()
  (make-core-function :arity 2 :homes 6
    :operations '((1 :make-complex 2 0 1)
                  (2 :poll)
                  (3 :complex-real 3 2)
                  (4 :complex-imag 4 2)
                  (5 :tag-test 5 2 1 :complex)
                  (6 :return 3 4 5))))
