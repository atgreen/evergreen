;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Arrays of rank other than one wrap a row-major storage vector. Like
;;; vectors.lisp, use TYPEP ranges rather than generic comparisons: the
;;; preview linker loads the number library before this one.

(defun %below (a b)
  (typep (- b a) '(integer 1 4611686018427387903)))

(defun %arrayp (x) (or (%vectorp x) (%array-p x)))
(defun %array-rank (array)
  (%check-array array)
  (if (%array-p array) (length (%md-dimensions array)) (progn (%require (%vectorp array)) 1)))

(defun %array-dimension (array axis)
  (%check-array array)
  (if (%array-p array)
      (let ((dimensions (%md-dimensions array)))
        (%require (and (typep axis '(integer 0 4294967293)) (%below axis (length dimensions))))
        (dotimes (i axis) (setf dimensions (cdr dimensions)))
        (car dimensions))
      (progn (%require (eq axis 0)) (array-total-size array))))

(defun %array-in-bounds-p (array &rest subscripts)
  (if (%array-p array)
      (let ((dimensions (%md-dimensions array)))
        (%require (eq (length subscripts) (length dimensions)))
        (loop for i in subscripts for n in dimensions
              always (and (typep i '(integer 0 4294967293)) (%below i n))))
      (progn
        (%require (%vectorp array))
        (%require (eq (length subscripts) 1))
        (let ((i (car subscripts)))
          (if (and (typep i '(integer 0 4294967293)) (%below i (array-total-size array))) t nil)))))

(defun %array-row-major-index (array &rest subscripts)
  (%require (apply #'%array-in-bounds-p array subscripts))
  (if (%array-p array)
      (let ((index 0))
        (loop for i in subscripts for n in (%md-dimensions array)
              do (setf index (+ (* index n) i)))
        index)
      (car subscripts)))

;;; Arrays of rank other than one. The compiler sends MAKE-ARRAY with
;;; such dimensions, and AREF with other than one subscript, here.
(defun %make-md-array (dimensions &key (element-type t) (initial-element nil initial-p)
                                       (initial-contents nil contents-p) adjustable
                                       fill-pointer displaced-to displaced-index-offset)
  (%require (listp dimensions))
  (when fill-pointer (error "An array of rank ~D cannot have a fill pointer" (length dimensions)))
  (%require (not (and initial-p contents-p)))
  (when (and displaced-to (or initial-p contents-p))
    (error "A displaced array takes no initial element or contents"))
  (let ((total 1)
        (checked (and (eq (%upgraded-array-element-type element-type) t)
                      (%md-checked-type element-type))))
    (when (and checked initial-p) (%md-check-element checked initial-element))
    (dolist (n dimensions)
      (%require (typep n '(integer 0 4294967293)))
      (setf total (* total n)))
    (%require (typep total '(integer 0 4294967293)))
    ;; A displaced array's storage is a vector displaced to the target,
    ;; or to the target's own storage when it too has rank other than one.
    ;; That vector checks the bounds and element type and shares cells.
    (let ((storage (if displaced-to
                       (make-array total :element-type element-type
                                         :displaced-to displaced-to
                                         :displaced-index-offset (or displaced-index-offset 0))
                       (%typed-storage total element-type initial-element initial-p)))
          (i 0))
      (when contents-p
        (labels ((walk (x dims)
                   (if (null dims)
                       (progn (when checked (%md-check-element checked x))
                              (setf (aref storage i) x) (setf i (+ i 1)))
                       (progn
                         (%require (eq (length x) (car dims)))
                         (if (listp x)
                             (loop while x do (walk (car x) (cdr dims)) (setf x (cdr x)))
                             (dotimes (k (car dims)) (walk (aref x k) (cdr dims))))))))
          (walk initial-contents dimensions)))
      (let ((array (%new-md-array (%copy-dimensions dimensions) storage)))
        (when adjustable (setf (%md-adjustable array) t))
        (setf (%md-checked array) checked)
        array))))

;;; Preserve the header referenced by displaced children. Check the new
;;; backing chain before mutating anything, including the dimensions.
(defun %replace-vector-header (old new)
  (loop for parent = new then (%vector-storage parent) while (%vector-p parent) do
    (when (eq parent old) (error "Circular array displacement")))
  (if (%vector-p new)
      (setf (%vector-storage old) (%vector-storage new)
            (%vector-capacity old) (%vector-capacity new)
            (%vector-offset old) (%vector-offset new)
            (%vector-adjustable old) (%vector-adjustable new)
            (%vector-fill old) (%vector-fill new))
      (setf (%vector-storage old) new (%vector-capacity old) (length new)
            (%vector-offset old) nil (%vector-adjustable old) t (%vector-fill old) nil))
  old)

;;; ADJUST-ARRAY for arrays of rank other than one (CLHS ADJUST-ARRAY). The
;;; elements whose subscripts are in both the old and new bounds keep
;;; their places; the rest come from INITIAL-ELEMENT. An adjustable array
;;; takes the new dimensions and storage in place.
(defun %adjust-md-array (array dimensions &key (element-type nil type-p)
                                            (initial-element nil initial-p)
                                            (initial-contents nil contents-p)
                                            fill-pointer displaced-to (displaced-index-offset 0))
  (%require (%array-p array))
  (%require (and (listp dimensions) (eq (length dimensions) (length (%md-dimensions array)))))
  (when fill-pointer (error "An array of rank ~D cannot have a fill pointer" (length dimensions)))
  (let* ((type (cond (type-p element-type) ((%md-checked array))
                     (t (array-element-type (%md-storage array)))))
         (new (apply #'%make-md-array dimensions :element-type type
                     (append (when initial-p (list :initial-element initial-element))
                             (when contents-p (list :initial-contents initial-contents))
                             (when displaced-to (list :displaced-to displaced-to
                                                      :displaced-index-offset displaced-index-offset))))))
    (unless (or contents-p displaced-to)
      (%copy-md-overlap array new))
    (if (%md-adjustable array)
        (let ((storage (%md-storage array)))
          (if (%vector-p storage)
              (%replace-vector-header storage (%md-storage new))
              (setf (%md-storage array) (%md-storage new)))
          (setf (%md-dimensions array) (%md-dimensions new)
                (%md-checked array) (%md-checked new))
          array)
        new)))

;;; Copy the elements of FROM whose subscripts are within TO's bounds.
(defun %copy-md-overlap (from to)
  (let ((old (%md-dimensions from)) (dims (%md-dimensions to)))
    (labels ((walk (old-dims new-dims old-index new-index)
               (if (null old-dims)
                   (setf (aref (%md-storage to) new-index) (aref (%md-storage from) old-index))
                   (let ((old-rest (cdr old-dims)) (new-rest (cdr new-dims)))
                     (dotimes (i (min (car old-dims) (car new-dims)))
                       (walk old-rest new-rest
                             (+ (* old-index (car old-dims)) i)
                             (+ (* new-index (car new-dims)) i)))))))
      (walk old dims 0 0))))

(defun %md-index (array subscripts)
  (if (%array-p array)
      (apply #'%array-row-major-index array subscripts)
      (error 'type-error :datum array
                         :expected-type (list 'array '* (length subscripts)))))

(defun %md-aref (array &rest subscripts)
  (let ((index (%md-index array subscripts)))
    (aref (%md-storage array) index)))

(defun %md-set-aref (array value &rest subscripts)
  (let ((index (%md-index array subscripts)) (checked (%md-checked array)))
    (when checked (%md-check-element checked value))
    (setf (aref (%md-storage array) index) value)))

;;; Two subscripts, the common case, without a subscript list. Anything
;;; unusual, including every error, takes the general path.
(defun %md-index2 (array i j)
  (and (%array-p array)
       (let* ((dimensions (%md-dimensions array)) (rest (cdr dimensions)))
         (and rest (null (cdr rest))
              (typep i '(integer 0 4294967293)) (%below i (car dimensions))
              (typep j '(integer 0 4294967293)) (%below j (car rest))
              (+ (* i (car rest)) j)))))

(defun %md-aref2 (array i j)
  (let ((index (%md-index2 array i j)))
    (if index (aref (%md-storage array) index) (%md-aref array i j))))

(defun %md-set-aref2 (array value i j)
  (let ((index (%md-index2 array i j)))
    (if index
        (let ((checked (%md-checked array)))
          (when checked (%md-check-element checked value))
          (setf (aref (%md-storage array) index) value))
        (%md-set-aref array value i j))))

(defun %md-total-size (array)
  (%check-array array)
  (if (%array-p array) (length (%md-storage array)) (array-total-size array)))

(defun %md-row-major-aref (array index)
  (if (%array-p array) (aref (%md-storage array) index) (row-major-aref array index)))

(defun %md-set-row-major-aref (array index value)
  (if (%array-p array)
      (let ((checked (%md-checked array)))
        (when checked (%md-check-element checked value))
        (setf (aref (%md-storage array) index) value))
      (setf (row-major-aref array index) value)))

(defun %md-same-shape (a b)
  (let ((x (%md-dimensions a)) (y (%md-dimensions b)))
    (loop while (and x y (eql (car x) (car y))) do (setf x (cdr x) y (cdr y)))
    (and (null x) (null y))))

;;; TYPEP for an array of rank other than one: (VALUES HIT KNOWN). The
;;; element type matches when it upgrades to the array's element type.
(defun %md-element-matches (array element)
  (or (eq element '*)
      (%same-storage-type-p (%upgraded-array-element-type element) (array-element-type array))))

(defun %md-dimensions-match (array dims)
  (let ((have (%md-dimensions array)))
    (cond ((eq dims '*) t)
          ((integerp dims) (eql dims (length have)))
          ((listp dims)
           (loop while (and dims have (or (eq (car dims) '*) (eql (car dims) (car have))))
                 do (setf dims (cdr dims) have (cdr have)))
           (and (null dims) (null have)))
          (t nil))))

(defun %md-typep (object type)
  (let ((head (if (consp type) (car type) type)) (args (if (consp type) (cdr type) nil)))
    (cond ((or (eq head 'array) (eq head 'simple-array))
           (values (and (or (eq head 'array)
                            ;; Adjustable and displaced arrays are not simple.
                            (and (not (%md-adjustable object))
                                 (not (array-displacement (%md-storage object)))))
                        (%md-element-matches object (if args (car args) '*))
                        (%md-dimensions-match object (if (and args (cdr args)) (car (cdr args)) '*)))
                   t))
          ((or (eq head 'vector) (eq head 'simple-vector) (eq head 'string)
               (eq head 'simple-string) (eq head 'bit-vector) (eq head 'simple-bit-vector)
               (eq head 'sequence) (eq head 'list) (eq head 'cons) (eq head 'null)
               (eq head 'atom) (eq head 'number) (eq head 'symbol) (eq head 'character))
           (values (eq head 'atom) t))
          (t (values nil nil)))))

;;; Rows for the printer: nested lists in row-major order.
(defun %md-rows (array)
  (let ((storage (%md-storage array)) (i 0))
    (labels ((build (dims)
               (if (null dims)
                   (prog1 (aref storage i) (setf i (+ i 1)))
                   (let* ((head (cons nil nil)) (last head))
                     (dotimes (k (car dims))
                       (let ((cell (cons (build (cdr dims)) nil)))
                         (setf (cdr last) cell last cell)))
                     (cdr head)))))
      (build (%md-dimensions array)))))

(defun %bit-storage (array)
  (let ((storage (if (%array-p array) (%md-storage array) array)))
    (unless (bit-vector-p storage)
      (error 'type-error :datum array :expected-type '(array bit)))
    storage))

(defun %simple-bit-storage (array)
  (let ((storage (%bit-storage array)))
    (unless (and (simple-bit-vector-p storage)
                 (or (not (%array-p array)) (not (%md-adjustable array))))
      (error 'type-error :datum array :expected-type '(simple-array bit)))
    storage))

(defun %bit-index (array i supplied more)
  ;; Keep the usual vector access free of subscript list allocation.
  (if (%array-p array)
      (%md-index array (if supplied (cons i more) nil))
      (progn (%require (and supplied (null more))) i)))

;; For a vector with one subscript, AREF already checks the index and
;; the stored bit. Other ranks need the row-major index calculation.
(defun %bit (array &optional (i nil supplied) &rest more)
  (if (and supplied (null more) (bit-vector-p array))
      (aref array i)
      (aref (%bit-storage array) (%bit-index array i supplied more))))

(defun %sbit (array &optional (i nil supplied) &rest more)
  (if (and supplied (null more) (simple-bit-vector-p array))
      (aref array i)
      (aref (%simple-bit-storage array) (%bit-index array i supplied more))))

(defun %set-bit (value array &optional (i nil supplied) &rest more)
  (if (and supplied (null more) (bit-vector-p array))
      (setf (aref array i) value)
      (setf (aref (%bit-storage array) (%bit-index array i supplied more)) value)))

(defun %set-sbit (value array &optional (i nil supplied) &rest more)
  (if (and supplied (null more) (simple-bit-vector-p array))
      (setf (aref array i) value)
      (setf (aref (%simple-bit-storage array) (%bit-index array i supplied more)) value)))

(defun %matching-bit-storage (array model)
  (let ((storage (%bit-storage array)))
    (%require (if (%array-p model)
                  (and (%array-p array) (%md-same-shape model array))
                  (and (not (%array-p array))
                       (eql (array-total-size model) (array-total-size array)))))
    storage))

;;; TABLE lists the result bit for the operand pairs 00, 01, 10 and 11.
;;; Walk the full row-major storage, including cells beyond a fill pointer.
(defun %bit-operation (table a b result)
  (let* ((left (%bit-storage a))
         (right (if (eq a b) left (%matching-bit-storage b a)))
         (out (cond ((eq result t) a)
                    (result result)
                    ((%array-p a) (%make-md-array (%md-dimensions a) :element-type 'bit))
                    (t (make-array (array-total-size a) :element-type 'bit))))
         (dest (cond ((eq out a) left)
                     ((eq out b) right)
                     (t (%matching-bit-storage out a)))))
    (dotimes (i (array-total-size left))
      (let ((x (aref left i)) (y (aref right i)))
        (setf (aref dest i)
              (if (eq x 0)
                  (if (eq y 0) (first table) (second table))
                  (if (eq y 0) (third table) (fourth table))))))
    out))

(defun %bit-and (a b &optional result) (%bit-operation '(0 0 0 1) a b result))
(defun %bit-ior (a b &optional result) (%bit-operation '(0 1 1 1) a b result))
(defun %bit-xor (a b &optional result) (%bit-operation '(0 1 1 0) a b result))
(defun %bit-eqv (a b &optional result) (%bit-operation '(1 0 0 1) a b result))
(defun %bit-nand (a b &optional result) (%bit-operation '(1 1 1 0) a b result))
(defun %bit-nor (a b &optional result) (%bit-operation '(1 0 0 0) a b result))
(defun %bit-andc1 (a b &optional result) (%bit-operation '(0 1 0 0) a b result))
(defun %bit-andc2 (a b &optional result) (%bit-operation '(0 0 1 0) a b result))
(defun %bit-orc1 (a b &optional result) (%bit-operation '(1 1 0 1) a b result))
(defun %bit-orc2 (a b &optional result) (%bit-operation '(1 0 1 1) a b result))
(defun %bit-not (a &optional result) (%bit-operation '(1 1 0 0) a a result))

;;; Adjustable vectors change in place. Other arrays are copied.
(defun %adjust-array (array dimensions &key (element-type nil type-p)
                                          (initial-element nil initial-p)
                                          (initial-contents nil contents-p)
                                          (fill-pointer nil fill-p)
                                          displaced-to (displaced-index-offset 0))
  ;; Rank other than one has its own path.
  (when (or (%array-p array) (and (consp dimensions) (cdr dimensions)))
    (return-from %adjust-array
      (apply #'%adjust-md-array array dimensions
             (append (when type-p (list :element-type element-type))
                     (when initial-p (list :initial-element initial-element))
                     (when contents-p (list :initial-contents initial-contents))
                     (when fill-p (list :fill-pointer fill-pointer))
                     (when displaced-to (list :displaced-to displaced-to
                                              :displaced-index-offset displaced-index-offset))))))
  (unless displaced-to (%require (eq displaced-index-offset 0)))
  (let* ((size (if (consp dimensions)
                   (progn (%require (null (cdr dimensions))) (car dimensions))
                   dimensions))
         (type (if type-p element-type (%array-element-type array)))
         (adjustable (%adjustable-array-p array))
         (fill (cond ((null fill-pointer)
                      (when (%array-has-fill-pointer-p array)
                        (let ((f (fill-pointer array))) (if (%below size f) size f))))
                     ((eq fill-pointer t) size)
                     (t fill-pointer))))
    (%require (typep size '(integer 0 4294967293)))
    (when displaced-to
      ;; MAKE-ARRAY's checks apply. An adjustable array takes over the
      ;; new header in place, so existing references see the target.
      (let ((new (%displaced size type displaced-to displaced-index-offset fill adjustable
                             initial-element initial-p initial-contents contents-p)))
        (return-from %adjust-array
          (if adjustable (%replace-vector-header array new) new))))
    (let ((storage (%typed-storage size type initial-element initial-p))
          (old (if (%array-has-fill-pointer-p array) (array-total-size array) (length array))))
      (if contents-p
          (%initialize storage initial-contents)
          (when type
            (dotimes (i (if (%below old size) old size))
              (setf (aref storage i) (aref array i)))))
      (if adjustable
          (progn
            (setf (%vector-storage array) storage (%vector-capacity array) size
                  (%vector-offset array) nil (%vector-adjustable array) t)
            (when fill (setf (%vector-fill array) (%checked-fill size fill)))
            array)
          (%wrap storage fill nil)))))
