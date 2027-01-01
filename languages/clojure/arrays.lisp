;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Arrays have identity and mutable slots. Keep them distinct from both
;; persistent vectors and the host's vectors used for other runtime data.
(defstruct (native-array (:constructor native-array (kind data))) kind data)
(defstruct opaque-object)

;; Boolean constructors allocate a distinct object. Only the canonical
;; false value branches like nil, even if another object compares equal.
(defstruct (boxed-boolean (:constructor boxed-boolean (value))) value)

(defun unbox-boolean (x)
  (if (boxed-boolean-p x) (boxed-boolean-value x) x))

(defun boolean-value-p (x)
  (member (unbox-boolean x) '(:true :false)))

(defun construct-boolean (x)
  (boxed-boolean
   (cond ((boolean-value-p x) (unbox-boolean x))
         ((null x) :false)
         ((stringp x) (if (string-equal x "true") :true :false))
         (t (error "expected a string or boolean")))))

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
    ((:byte :short :int) (small-int kind 0))
    (:long 0) (:float 0f0) (:double 0d0)))

(defun reference-array-p (x)
  (and (native-array-p x)
       (or (eq (native-array-kind x) :object) (native-class-p (native-array-kind x)))))

(defun array-value (kind x mode)
  ;; Sequence constructors narrow each Number. A scalar initializer
  ;; for byte or short must already have the correct type, as must
  ;; values written with aset. Floating writes allow float to double.
  (case kind
    (:object (return-from array-value x))
    (:boolean (when (boolean-value-p x) (return-from array-value (unbox-boolean x))))
    (:char (when (characterp x) (return-from array-value x)))
    ((:byte :short)
     (when (and (small-int-p x) (eq (small-int-kind x) kind)) (return-from array-value x))
     (when (eq mode :sequence)
       (let ((n (narrow-integer x 32)))
         (return-from array-value (small-int kind (narrow-integer n (if (eq kind :byte) 8 16)))))))
    ((:int :long)
     (when (or (not (eq mode :write)) (fixed-integer-p x))
       (return-from array-value (if (eq kind :int)
                                    (small-int :int (narrow-integer x 32))
                                    (narrow-integer x 64)))))
    ((:float :double)
     (when (or (not (eq mode :write))
               (if (eq kind :float) (typep x 'single-float) (floatp x)))
       (return-from array-value (if (eq kind :float) (as-single x)
                                    (as-double (require-number x))))))
    (otherwise
     (when (or (null x) (eq :true (instance-of kind x))) (return-from array-value x))))
  (error "invalid value for ~A array" kind))

(defun make-typed-array (class size &rest dimensions)
  ;; Validate even the dimensions hidden behind a zero-length outer row.
  (let ((sizes (mapcar #'array-index (cons size dimensions)))
        (kinds (list (component-kind class))))
    (when (some #'minusp sizes) (error "negative array size"))
    (when (> (length sizes) 255) (error "too many array dimensions"))
    (dotimes (i (length dimensions)) (push (array-class (car kinds)) kinds))
    (labels ((allocate (sizes kinds)
               (let* ((kind (car kinds))
                      (data (make-array (car sizes) :initial-element (array-default kind))))
                 (when (cdr sizes)
                   (dotimes (i (car sizes))
                     (setf (svref data i) (allocate (cdr sizes) (cdr kinds)))))
                 (native-array kind data))))
      (allocate sizes kinds))))

(defun into-array-value (kind x)
  ;; Unlike byte-array and short-array, into-array checks for overflow.
  (case kind
    ((:byte :short :int) (small-integer-cast kind x))
    (:long (checked-integer x -9223372036854775808 9223372036854775807))
    (:char (code-char (checked-integer x 0 65535)))
    ((:float :double) (array-value kind (if (characterp x) (char-code x) x) :sequence))
    (otherwise (array-value kind x :write))))

(defun into-array (class-or-items &optional (items nil typed))
  (let* ((kind (when typed (component-kind class-or-items)))
         (values (collect-items (if typed items class-or-items))))
    (unless typed
      (setf kind (if (car values) (component-kind (value-class (car values))) :object)))
    (native-array kind (map 'simple-vector (lambda (x) (into-array-value kind x)) values))))

(defun primitive-array (kind size-or-items &optional (init nil supplied))
  (let* ((sized (or supplied (numeric-value-p size-or-items)))
         (items (unless sized (collect-items size-or-items)))
         (n (if sized (array-index size-or-items) (length items))))
    (when (minusp n) (error "negative array size"))
    (let* ((scalar (or (numeric-value-p init) (characterp init) (boolean-value-p init)))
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
                 (as-single value) value)))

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
  (funcall bind "make-array" #'make-typed-array)
  (funcall bind "into-array" #'into-array)
  (funcall bind "to-array" (lambda (x)
                             (if (reference-array-p x) x (object-array-from x))))
  (funcall bind "alength" (lambda (x) (length (array-storage x))))
  (funcall bind "aget" #'array-get)
  (funcall bind "aset" #'array-set)
  (funcall bind "aclone" (lambda (x)
                           (let ((data (array-storage x)))
                             (native-array (native-array-kind x) (copy-seq data))))))
