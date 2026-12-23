;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Shared by the cross-compiler and the native image. Each bit denotes
;;; one disjoint region: standard, remaining Latin-1, extended, other.
(defun %character-type-mask (name)
  (cond ((null name) 0)
        ((eq name 'standard-char) 1)
        ((eq name 'base-char) 3)
        ((eq name 'extended-char) 4)
        ((eq name 'character) 7)
        ((eq name t) 15)))

(defun %type-class (type)
  (cond ((%meta-p type) type)
        #+egcl ((symbolp type) (find-class type nil))))

;;; An integer type as an inclusive interval: two values, each an
;;; integer or NIL for unbounded, or NIL NIL :NONE when TYPE is not
;;; recognized as one. Exclusive bounds are written (N).
(defun %integer-bound (bound adjust)
  (cond ((or (null bound) (eq bound '*)) nil)
        ((and (consp bound) (integerp (car bound)) (null (cdr bound))) (+ (car bound) adjust))
        ((integerp bound) bound)
        (t :none)))

(defun %integer-interval (type)
  (let ((head (if (consp type) (car type) type))
        (args (if (consp type) (cdr type) nil)))
    (flet ((size (n) (if (or (null n) (eq n '*)) nil (and (integerp n) (< 0 n) n))))
      (cond ((eq type 'integer) (values nil nil))
            ((eq type 'bit) (values 0 1))
            ((eq head 'integer)
             (let ((low (%integer-bound (car args) 1))
                   (high (%integer-bound (cadr args) -1)))
               (if (or (eq low :none) (eq high :none) (cddr args))
                   (values nil nil :none)
                   (values low high))))
            ((and (eq head 'mod) (consp type) (integerp (car args)) (< 0 (car args)))
             (values 0 (- (car args) 1)))
            ((eq head 'unsigned-byte)
             (let ((n (size (car args))))
               (if (or n (null args) (eq (car args) '*))
                   (values 0 (and n (- (ash 1 n) 1)))
                   (values nil nil :none))))
            ((eq head 'signed-byte)
             (let ((n (size (car args))))
               (cond (n (values (- (ash 1 (- n 1))) (- (ash 1 (- n 1)) 1)))
                     ((or (null args) (eq (car args) '*)) (values nil nil))
                     (t (values nil nil :none)))))
            ((and (eq head 'eql) (consp type) (integerp (car args))) (values (car args) (car args)))
            (t (values nil nil :none))))))

(defun %interval-subtypep (left right)
  ;; Second value NIL when either is not an integer interval.
  (multiple-value-bind (low high none) (%integer-interval left)
    (if none
        (values nil nil)
        (multiple-value-bind (low2 high2 none2) (%integer-interval right)
          (cond ((and (not none2))
                 (values (or (and low high (< high low))
                             (and (or (null low2) (and low (<= low2 low)))
                                  (or (null high2) (and high (<= high high2)))))
                         t))
                ((member right '(rational real number atom t)) (values t t))
                ((%character-type-mask right) (values nil t))
                (t (values nil nil)))))))

(defun %subtypep (left right &optional environment)
  ;; An environment, NIL or one a macro received with &ENVIRONMENT, adds no
  ;; type definitions this global lookup does not already see.
  (declare (ignore environment))
  #+egcl (setf left (%expand-type left) right (%expand-type right))
  ;; Compound types may contain EQL objects that are EQUAL but distinct.
  (when (eq left right) (return-from %subtypep (values t t)))
  ;; The type algebra in types.lisp, when this image has it.
  (when (fboundp '%ctype-subtypep)
    (multiple-value-bind (hit known) (funcall '%ctype-subtypep left right)
      (when known (return-from %subtypep (values hit t)))))
  (multiple-value-bind (hit known) (%interval-subtypep left right)
    (when known (return-from %subtypep (values hit t))))
  (let ((a (%character-type-mask left)) (b (%character-type-mask right)))
    (cond ((and a b) (values (eq (logand a b) a) t))
          ((and a (eql a 0)) (values t t))
          ((and a (not (eql a 0)) (not (eq (nth-value 2 (%integer-interval right)) :none)))
           (values nil t))
          (t (let ((child (%type-class left)) (parent (%type-class right)))
               (if (and child parent)
                   (values (%subclass-p child parent) t)
                   (values nil nil)))))))
