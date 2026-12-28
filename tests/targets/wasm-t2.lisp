;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Random Core functions, each compiled as T1 and as T2, for
;;; runtime/examples/core_ops.rs. Case 2N-1 is T1 and case 2N is T2 with the
;;; same arguments, so the two must agree.
;;; sbcl --script wasm-t2.lisp BASE.LISP COUNT SEED OUTPUT
;;; BASE.LISP is what runtime/wasm/build.sh compiles the image from.
(load (second sb-ext:*posix-argv*))
(dolist (name '("facts" "cfg" "pruned" "loops" "ranges" "select" "regalloc" "live" "assign" "assigned-wasm64"))
  (load (format nil "../../compiler/~A.lisp" name)))
(in-package #:egcl.xc)

(defparameter *random* (sb-ext:seed-random-state (parse-integer (fourth sb-ext:*posix-argv*))))
(defun pick (n) (random n *random*))
(defun one-of (&rest choices) (nth (pick (length choices)) choices))

(defparameter *integers*
  (list 0 1 -1 2 3 7 100 -100 most-positive-fixnum most-negative-fixnum
        (ash 1 61) (- (ash 1 61)) (1- (ash 1 62)) (- (ash 1 62))))
(defun random-integer () (if (zerop (pick 4)) (nth (pick (length *integers*)) *integers*) (- (pick 20) 8)))

(defun random-body ()
  "Operations on two arguments and five variables. Home 7 counts down, so
every loop ends. Home 10 is the only factor, so products stay small."
  (let ((id 0) (ops nil) (labels (loop repeat (+ 1 (pick 5)) collect (gensym))) (out (gensym)))
    (labels ((op (name &rest operands) (push (list* (incf id) name operands) ops))
             (home () (pick 7))
             (branch (to)
               (ecase (pick 4)
                 (0 (op :exit-ge (home) (home) to))
                 (1 (op :exit-lt (home) (home) to))
                 (2 (op :branch-eq (home) (home) to))
                 (3 (op :branch-nil (home) to))))
             (work ()
               (case (pick 16)
                 ((0 1 2) (op :add (home) (home) (home)))
                 ((12 13) (op :rational-product (home) (home) 10))
                 (14 (op :ash-right (home) (home) (one-of 8 10 (home))))
                 (15 (op (one-of :logior :logxor) (home) (home) (home)))
                 ((3 4) (op :sub (home) (home) (home)))
                 (5 (op :logand (home) (home) (home)))
                 (6 (op :constant (home) (random-integer)))
                 ((7 8) (op :copy (home) (home)))
                 (9 (if (zerop (pick 6)) (op :nil (home)) (op :poll)))
                 (10 (op :fixnum-test (home) (home) (home) (- (ash 1 61)) (1- (ash 1 61))))
                 (11 (if (zerop (pick 3)) (op :poll)
                         (let ((a (home))) (op :cons a (home) (home)) (op :car (home) a)))))))
      (loop for h from 2 below 7 do (op :constant h (random-integer)))
      (op :constant 7 (+ 3 (pick 20)))
      (op :constant 8 1)
      (op :constant 9 0)
      (op :constant 10 (random-integer))
      (dolist (label labels)
        (op :label label)
        (loop repeat (pick 6) do (work))
        (when (zerop (pick 2)) (branch (nth (pick (length labels)) labels)))
        (op :sub 7 7 8)
        (op :exit-lt 7 9 out)
        (when (zerop (pick 2)) (op :jump (nth (pick (length labels)) labels))))
      (op :label out)
      (op :return (home) (home) (home)))
    ;; Fuel is spent before a branch can go back.
    (setf ops (loop for form in (reverse ops)
                    if (member (second form) '(:exit-ge :branch-eq :branch-nil :exit-lt))
                      append (if (eq (car (last form)) out) (list form)
                                 (list (list (incf id) :sub 7 7 8) (list (incf id) :exit-lt 7 9 out) form))
                    else collect form))
    ;; Each identity must rise in source order.
    (loop for form in ops for n from 1 collect (cons n (rest form)))))

(let ((count (parse-integer (third sb-ext:*posix-argv*))) (cases nil) (guards 0))
  (loop repeat count do
    (let* ((ops (random-body))
           (core (make-core-function :name 'f :arity 2 :homes 11 :operations ops))
           (machine (build-assigned-machine core 1 1 :guard-fixnums (one-of t :helper))))
      (loop for block across (machine-function-blocks machine)
            do (incf guards (count-if #'guarded-operation-p block)))
      (push (list (egcl.abi::emit-baseline-wasm64 1 1 2 11 ops) (emit-assigned-wasm64 machine)
                  (list (random-integer) (random-integer)) ops)
            cases)))
  (format t "~D functions, ~D guards~%" count guards)
  (with-open-file (out (fifth sb-ext:*posix-argv*) :direction :output
                       :element-type '(unsigned-byte 8) :if-exists :supersede)
    (flet ((word (n) (dotimes (i 8) (write-byte (ldb (byte 8 (* 8 i)) n) out))))
      (word (* 2 count))
      (loop for (t1 t2 args) in (reverse cases) do
        (dolist (body (list t1 t2))
          (word (length body))
          (write-sequence body out)
          (word (length args))
          (dolist (a args) (word (ldb (byte 64 0) (* 2 a))))))))
  (with-open-file (out (concatenate 'string (fifth sb-ext:*posix-argv*) ".ops") :direction :output :if-exists :supersede)
    (loop for (nil nil args ops) in (reverse cases) for n from 1
          do (format out "~D ~S~%~{  ~S~%~}" n args ops))))
