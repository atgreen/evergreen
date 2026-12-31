;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Arrays have identity and mutable slots. Keep them distinct from both
;; persistent vectors and the host's vectors used for other runtime data.
(defstruct (native-array (:constructor native-array (kind data))) kind data)
(defstruct opaque-object)

(defun array-storage (x)
  (unless (native-array-p x) (error "expected an array"))
  (native-array-data x))

(defun array-index (x)
  (checked-integer x -2147483648 2147483647))

(defun array-element (x index)
  (let ((data (array-storage x)) (i (array-index index)))
    (unless (<= 0 i (1- (length data))) (error "array index ~A out of bounds" i))
    (svref data i)))

(defun array-get (x index &rest more)
  (setf x (array-element x index))
  (dolist (i more x) (setf x (array-element x i))))

(defun array-default (kind)
  (case kind
    (:boolean :false) (:char (code-char 0))
    ((:byte :short) (small-int kind 0))
    ((:int :long) 0) (:float 0f0) (:double 0d0)))

(defun array-value (kind x mode)
  ;; Sequence constructors narrow each Number. A scalar initializer
  ;; for byte or short must already have the correct type, as must
  ;; values written with aset. Floating writes allow float to double.
  (case kind
    (:object (return-from array-value x))
    (:boolean (when (member x '(:true :false)) (return-from array-value x)))
    (:char (when (characterp x) (return-from array-value x)))
    ((:byte :short)
     (when (and (small-int-p x) (eq (small-int-kind x) kind)) (return-from array-value x))
     (when (eq mode :sequence)
       (let ((n (narrow-integer x 32)))
         (return-from array-value (small-int kind (narrow-integer n (if (eq kind :byte) 8 16)))))))
    ((:int :long)
     (when (or (not (eq mode :write)) (fixed-integer-p x))
       (return-from array-value (narrow-integer x (if (eq kind :int) 32 64)))))
    ((:float :double)
     (when (or (not (eq mode :write))
               (if (eq kind :float) (typep x 'single-float) (floatp x)))
       (return-from array-value (float (require-number x) (if (eq kind :float) 1f0 1d0))))))
  (error "invalid value for ~A array" kind))

(defun primitive-array (kind size-or-items &optional (init nil supplied))
  (let* ((sized (or supplied (numeric-value-p size-or-items)))
         (items (unless sized (collect-items size-or-items)))
         (n (if sized (array-index size-or-items) (length items))))
    (when (minusp n) (error "negative array size"))
    (let* ((scalar (or (numeric-value-p init) (characterp init) (member init '(:true :false))))
           (default (if scalar (array-value kind init :scalar) (array-default kind)))
           (data (make-array n :initial-element default)))
      (cond (items
             (loop for x in items for i from 0 do
               (setf (svref data i) (array-value kind x :sequence))))
            ((and init (not scalar))
             ;; Never realize the rest of an unbounded initializer.
             (loop for i below n for s = (as-seq init) then (seq-next s) while s do
               (setf (svref data i) (array-value kind (seq-head s) :sequence)))))
      (native-array kind data))))

(defun bind-primitive-array (bind kind)
  (let ((name (string-downcase (symbol-name kind))))
    (funcall bind (concatenate 'string name "-array")
             (lambda (x &optional (init nil supplied))
               (if supplied (primitive-array kind x init) (primitive-array kind x))))
    (funcall bind (concatenate 'string name "s")
             (lambda (x)
               (unless (or (null x) (and (native-array-p x) (eq (native-array-kind x) kind)))
                 (error "expected a ~A array" name))
               x))))

(defun array-set (x index value &rest more)
  ;; Intermediate indices select the array to edit. The last argument
  ;; alone is a value, even when it happens to be another array.
  (dolist (next more)
    (setf x (array-element x index) index value value next))
  (let ((data (array-storage x)) (i (array-index index)))
    (unless (<= 0 i (1- (length data))) (error "array index ~A out of bounds" i))
    (setf (svref data i) (array-value (native-array-kind x) value :write))))

(defun array-set-double (x index value)
  ;; The direct primitive overload narrows a double for float[].
  ;; Calling the function through apply uses the boxed write rules.
  (array-set x index
             (if (and (native-array-p x) (eq (native-array-kind x) :float) (floatp value))
                 (float value 1f0) value)))

(defun object-array-from (xs)
  (native-array :object (coerce (collect-items xs) 'simple-vector)))

(defun object-array (x)
  (if (numeric-value-p x)
      (let ((n (array-index x)))
        (when (minusp n) (error "negative array size"))
        (native-array :object (make-array n :initial-element nil)))
      (object-array-from x)))

(defun array-procedures (bind)
  (dolist (kind '(:byte :short :int :long :float :double :boolean :char))
    (bind-primitive-array bind kind))
  (funcall bind "Object." #'make-opaque-object)
  (funcall bind "object-array" #'object-array)
  (funcall bind "to-array" (lambda (x)
                             (if (and (native-array-p x) (eq (native-array-kind x) :object))
                                 x (object-array-from x))))
  (funcall bind "alength" (lambda (x) (length (array-storage x))))
  (funcall bind "aget" #'array-get)
  (funcall bind "aset" #'array-set)
  (funcall bind "aclone" (lambda (x)
                           (let ((data (array-storage x)))
                             (native-array (native-array-kind x) (copy-seq data))))))
