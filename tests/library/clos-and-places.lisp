;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defgeneric lib-shape (x) (declare (optimize speed)) (:documentation "x")) t)
(defstruct lib-base a)
(defstruct (lib-child (:include lib-base)) b)
(progn (defmethod lib-shape ((x lib-base)) (list :base)) t)
(progn (defmethod lib-shape ((x lib-child)) (cons :child (call-next-method))) t)
(progn (defmethod lib-shape ((x t)) :other) t)
(list (lib-shape (make-lib-base)) (lib-shape (make-lib-child)) (lib-shape 3))
(let ((type 'lib-base)) (list (typep (make-lib-child) type) (typep 3 type)))
(progn (defgeneric lib-closed (x)) (defmethod lib-closed ((x t)) :base) t)
(progn (let ((offset 41)) (defmethod lib-closed ((x integer)) (list (+ offset x) (call-next-method) (next-method-p)))) t)
(list (lib-closed 1) (lib-closed :k))
(let ((s (copy-seq "abcdef"))) (list (setf (subseq s 1 3) "XY") s))
(let ((l (list 1 2 3 4))) (list (setf (subseq l 2) '(9 9 9)) l))
(let ((v (vector 1 2))) (incf (the fixnum (svref v 0)) 5) v)
(let ((x 3)) (list (setf (the fixnum x) 9) x))
(length (make-array 3 :element-type 'fixnum :initial-element 0))
(make-array 2 :element-type 'double-float :initial-element 1d0)
(make-array 3 :element-type '(unsigned-byte 4) :initial-element 2)
(let ((v (make-array 0 :element-type 'fixnum :adjustable t :fill-pointer 0))) (vector-push-extend 5 v) v)
(defvar *lib-ltv-count* 0)
(defun lib-ltv () (load-time-value (incf *lib-ltv-count*)))
(list (lib-ltv) (lib-ltv) *lib-ltv-count*)
(progn (defpackage :lib-iter (:use) (:export #:a1)) (intern "B2" :lib-iter) t)
(let ((r nil)) (with-package-iterator (next :lib-iter :internal :external) (loop (multiple-value-bind (more sym status) (next) (unless more (return)) (push (list (symbol-name sym) status) r)))) (sort r #'string< :key #'car))
(let ((x (random 1.0d0))) (list (typep x 'double-float) (<= 0 x) (< x 1)))
(let ((x (random 2.5))) (list (typep x 'single-float) (<= 0 x) (< x 2.5)))
(make-sequence 'list 2 :initial-element 'a)
(sort (set-exclusive-or (list 1 2) (list 2 3)) #'<)
(delete-duplicates (list 1 1 2))
(let ((type 'list)) (concatenate type '(1) '(2)))
(nth 1 '(a b c))
(nthcdr 1 '(a b c))
(string-equal "abc" "ABC")
(symbol-plist (make-symbol "LIB-PLIST"))
(progn (defvar *lib-flag* nil) (declaim (boolean *lib-flag*)) t)
(defstruct lib-typed (s "" :type (simple-array character (*))))
(lib-typed-s (make-lib-typed :s "xyz"))
(progn (defclass lib-ef () ((h :accessor lib-ef-h) (tb :accessor lib-ef-tb))) t)
(let ((o (make-instance 'lib-ef))) (with-accessors ((h lib-ef-h) (tb lib-ef-tb)) o (declare (integer h)) (multiple-value-setq (h tb) (values 1 2))) (list (lib-ef-h o) (lib-ef-tb o)))
(let ((a 1) (b 2)) (list (multiple-value-setq (a b) (values 9)) a b))
(defun lib-set-later (o v) (setf (lib-later-slot o) v))
(progn (defclass lib-later () ((s :initform 0 :accessor lib-later-slot))) t)
(let ((o (make-instance 'lib-later))) (list (lib-set-later o 7) (lib-later-slot o)))
(progn (deftype lib-small (&optional n) (list 'integer 0 n)) t)
(progn (deftype lib-char () 'character) t)
(let ((spec '(lib-small 5)) (char 'lib-char)) (list (typep 3 spec) (typep 9 spec) (subtypep char 'character) (typep #\x char)))
(defun lib-2d-decl (x) (declare (type (array * (* 2)) x)) x)

;; A retained continuation must validate replacements against the whole
;; chain and preserve multiple values across both next-method calls.
(progn (defgeneric lib-retain (x &optional y)) t)
(progn (defmethod lib-retain (x &optional y) (values x y (next-method-p))) t)
(progn (defmethod lib-retain ((x number) &optional y) (call-next-method)) t)
(progn (defmethod lib-retain ((x integer) &optional y)
         (lambda (z) (if z (call-next-method z y) (call-next-method)))) t)
(let ((resume (lib-retain 3 :saved)))
  (list (multiple-value-list (funcall resume nil))
        (multiple-value-list (funcall resume 4))))

;; One required argument with optional data still orders EQL, classes
;; and T. Replacing the argument must recompute the applicable methods.
(progn (defgeneric lib-unary (x &optional y)) t)
(progn (defmethod lib-unary (x &optional y) (list :any y)) t)
(progn (defmethod lib-unary ((x number) &optional y) (cons :number (call-next-method))) t)
(progn (defmethod lib-unary ((x integer) &optional y) (cons :integer (call-next-method))) t)
(progn (defmethod lib-unary ((x (eql 7)) &optional y) (cons :seven (call-next-method x :new))) t)
(list (lib-unary 7 :old) (lib-unary 8 :other) (lib-unary 1.5) (lib-unary nil :nil))

;; Reuse the order only while the complete method list is unchanged.
(progn (defgeneric lib-order (x &key label)) t)
(progn (defmethod lib-order (x &key label) (list :any label)) t)
(progn (defmethod lib-order ((x integer) &key label) (cons :int (call-next-method))) t)
(list (lib-order 2 :label :old) (lib-order 3 :label :new) (lib-order 2.5 :label :float))
(handler-case (lib-order 4 :unknown 1) (error () :invalid))
(progn (defmethod lib-order ((x integer) &key label) (list :new x label)) t)
(list (lib-order 2 :label :a) (lib-order 3 :label :b))
(progn (defmethod lib-order ((x (eql 3)) &key label) (cons :three (call-next-method))) t)
(list (lib-order 2 :label :a) (lib-order 3 :label :b) (lib-order 4 :label :c))

;; A hit shares the order, while each continuation keeps its own arguments.
(let ((a (lib-retain 1 :one)) (b (lib-retain 2 :two))) (list (multiple-value-list (funcall b nil)) (multiple-value-list (funcall a 9))))
(progn (defvar *lib-events* nil) t)
(progn (defmethod lib-retain :before ((x integer) &optional y) (push (list :before x y) *lib-events*)) t)
(progn (defmethod lib-retain :after ((x integer) &optional y) (push (list :after x y) *lib-events*)) t)
(let ((*lib-events* nil)) (lib-retain 1 :one) (lib-retain 2 :two) (reverse *lib-events*))

;; Exercise optional arguments after warming a generic. A primary
;; that ignores NEXT can return multiple values directly. Replacing it
;; with one that calls the next method must restore the continuation.
(progn (defgeneric lib-render (x &optional out)) t)
(progn (defmethod lib-render ((x t) &optional out) (values :base out)) t)
(progn (defmethod lib-render ((x integer) &optional out) (values x out)) t)
(progn (defmethod lib-render ((x (eql 0)) &optional out) (values :zero out)) t)
(dotimes (i 40) (lib-render i :warm))
(multiple-value-list (lib-render 3 :fresh))
(multiple-value-list (lib-render 0))
(progn (defmethod lib-render ((x integer) &optional out) (call-next-method)) t)
(multiple-value-list (lib-render 3 :again))

;; A class hit must still respect exact values, multiple values,
;; changed methods and auxiliary effects on every call.
(progn (defgeneric lib-primitive (x)) t)
(progn (defmethod lib-primitive ((x t)) :other) t)
(progn (defmethod lib-primitive ((x integer)) (values :integer x)) t)
(progn (defmethod lib-primitive ((x (eql 0))) :zero) t)
(list (lib-primitive 1) (multiple-value-list (lib-primitive 2)) (lib-primitive 0) (lib-primitive 3))
(progn (defmethod lib-primitive ((x integer)) (list :new (call-next-method))) t)
(list (lib-primitive 3) (lib-primitive 4) (lib-primitive 0))
(progn (defmethod lib-primitive :before ((x integer)) (push x *lib-events*)) t)
(let ((*lib-events* nil)) (list (lib-primitive 3) (lib-primitive 4) (lib-primitive 0) *lib-events*))

;; Dispatch depends on the required argument alone. Passing NIL must
;; remain distinguishable from omitting the optional argument.
(progn (defgeneric lib-optional-hit (x &optional y &key label)) t)
(progn (defmethod lib-optional-hit ((x t) &optional y &key label) :other) t)
(progn (defmethod lib-optional-hit ((x integer) &optional (y :default supplied) &key label) (values x y supplied label)) t)
(progn (defmethod lib-optional-hit ((x (eql 7)) &optional y &key label) :seven) t)
(list (lib-optional-hit 1 :warm) (multiple-value-list (lib-optional-hit 2 nil)) (multiple-value-list (lib-optional-hit 3)) (lib-optional-hit 7 nil))
(list (multiple-value-list (lib-optional-hit 4 :extra :label :ok)) (handler-case (lib-optional-hit 5 nil :bad t) (error () :invalid)))
(progn (defmethod lib-optional-hit ((x integer) &optional y &key label) (list :new (call-next-method) y)) t)
(list (lib-optional-hit 3 :a) (lib-optional-hit 4 :b) (lib-optional-hit 7 :c))

;; Test the continuation with an omitted argument and an escaped closure.
(progn (defgeneric lib-live-next (x &optional y)) t)
(progn (defmethod lib-live-next ((x t) &optional y) (values x y)) t)
(progn (defmethod lib-live-next ((x integer) &optional (y nil supplied)) (if supplied y (next-method-p))) t)
(list (lib-live-next 1 :warm) (lib-live-next 2) (lib-live-next 3 nil))
(progn (defmethod lib-live-next ((x integer) &optional y) (lambda () (call-next-method))) t)
(progn (defparameter *old-next* (lib-live-next 1 :saved)) t)
(progn (defmethod lib-live-next ((x integer) &optional y) (values y x)) t)
(list (multiple-value-list (funcall *old-next*)) (multiple-value-list (lib-live-next 2 :new)))

;; The unary generic entry accepts a second value in a register. It
;; still has to enforce the live lambda list and preserve longer tails.
(handler-case (funcall #'lib-primitive 2 nil) (error () :too-many))
(handler-case (funcall #'lib-optional-hit) (error () :missing))
(handler-case (funcall #'lib-order 3 :label) (error () :missing-key-value))
(progn (defgeneric lib-collect-tail (x &rest tail)) t)
(progn (defmethod lib-collect-tail ((x t) &rest tail) (cons :other tail)) t)
(progn (defmethod lib-collect-tail ((x integer) &rest tail) (cons x tail)) t)
(list (lib-collect-tail 1) (lib-collect-tail 2 nil) (lib-collect-tail 3 :one :two nil))
