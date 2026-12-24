;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Layout 9. STORAGE is the immediate backing array. A NIL offset means
;;; owned storage, while displaced arrays may start at offset zero.
;;; Native indexing follows STORAGE through vector descriptors. For a
;;; non-vector parent keep (adjustable . parent) in the Lisp-only flag
;;; slot so ARRAY-DISPLACEMENT can return the original array as well.
;;; A simple (VECTOR NIL) uses a zero flag, reserved for this descriptor
;;; by the native SIMPLE-STRING-P tests. Its capacity is the dimension,
;;; but its backing string is empty. No index can ever access an element.
(defstruct (%vector (:constructor %make (storage fill adjustable capacity offset))
                    (:copier nil))
  storage fill adjustable capacity offset)

;;; Arrays of rank other than one keep their elements in row-major
;;; order in a rank-one STORAGE array. The native vector operations do
;;; not apply to them; the array functions below dispatch on %ARRAY-P.
(defstruct (%array (:constructor %new-md-array (dimensions storage)) (:copier nil)
                   (:conc-name %md-))
  dimensions storage
  ;; Made with :ADJUSTABLE T: ADJUST-ARRAY changes this array in place.
  adjustable
  ;; The type every stored element must have when STORAGE is a T vector
  ;; for a narrower declared element type, or NIL (see %MD-CHECKED-TYPE).
  checked)

(defun %array-displacement (v)
  (%check-array v)
  (when (%array-p v) (setf v (%md-storage v)))
  (if (and (%vector-p v) (%vector-offset v))
      (let ((flag (%vector-adjustable v)))
        (values (if (consp flag) (cdr flag) (%vector-storage v)) (%vector-offset v)))
      (progn (array-total-size v) (values nil 0))))

;; Rank-one dimensions include storage beyond an active fill pointer.
;;; The array accessors signal a TYPE-ERROR naming a non-array (#669).
(defun %check-array (x)
  (unless (or (%array-p x) (%vectorp x))
    (error 'type-error :datum x :expected-type 'array))
  x)

(defun %array-dimensions (v)
  (%check-array v)
  (if (%array-p v) (%copy-dimensions (%md-dimensions v)) (list (array-total-size v))))

;; A fresh list in the same order. The vector library uses no sequence
;; functions, so walk with CAR and CDR.
(defun %copy-dimensions (list)
  (let ((head (cons nil nil)))
    (let ((last head))
      (loop while list do
        (let ((cell (cons (car list) nil)))
          (setf (cdr last) cell last cell list (cdr list)))))
    (cdr head)))

(defun %checked-fill (capacity fill)
  (%require (typep fill '(integer 0 4294967293)))
  (%require (typep (- capacity fill) '(integer 0 4294967293)))
  fill)

(defun %wrap (storage fill adjustable)
  (if (or fill adjustable)
      (let ((size (array-total-size storage)))
        (%make storage (when fill (if (eq fill t) size (%checked-fill size fill)))
               (if adjustable t nil) size nil))
      storage))

(defun %owned-storage (v)
  ;; The caller must bound a bulk read by the original logical length.
  ;; Displaced views need their offset, even when the storage is simple.
  (if (and (%vector-p v) (null (%vector-offset v))) (%vector-storage v) v))

;; Private to the metadata encoder. The builder owns its packed storage
;; and the literal graph has already rejected displaced octet sources.
(defun %copy-packed-octets (out at source n)
  (let ((i 0))
    (loop until (eq i n) do
      ;; %BELOW, not MIN: the number library loads before this one.
      (let ((size (if (%below (- n i) 4096) (- n i) 4096)))
        (%require (egcl-prim:copy-octets out (+ at i) source i size))
        (incf i size)))))

(defun %append-octets (builder source)
  (let* ((at (%vector-fill builder)) (n (length source))
         (end (+ at n)) (capacity (%vector-capacity builder))
         (storage (%vector-storage builder)))
    (when (%below capacity end)
      ;; Keep space for records following a large payload.
      (%require (typep end '(integer 0 4294967293)))
      (let* ((wanted (if (%below (+ end 64) (+ capacity capacity))
                         (+ capacity capacity)
                         (+ end 64)))
             (size (if (%below wanted 4294967293) wanted 4294967293))
             (next (make-array size :element-type '(unsigned-byte 8))))
        (%copy-packed-octets next 0 storage at)
        (setq storage next)))
    (%copy-packed-octets storage at source n)
    (when (%below capacity end)
      (setf (%vector-storage builder) storage
            (%vector-capacity builder) (length storage)))
    (setf (%vector-fill builder) end)))

(defun %vectorp (v)
  (or (%vector-p v) (simple-vector-p v) (simple-string-p v)
      (simple-bit-vector-p v) (typep v '(vector double-float)) (typep v '(vector (unsigned-byte 8)))
      (typep v '(vector (unsigned-byte 16)))
      (typep v '(vector (signed-byte 16)))))

(defun %array-element-type (array)
  ;; Literal packing does not change the Lisp element type.
  (%check-array array)
  (let ((v (if (%array-p array) (%md-storage array) array)))
    (loop while (%vector-p v) do
      (when (eq (%vector-adjustable v) 0) (return-from %array-element-type nil))
      (setf v (%vector-storage v)))
    (cond ((simple-string-p v) (if (egcl-prim:base-string-storage-p v) 'base-char 'character))
          ((simple-bit-vector-p v) 'bit)
          ((typep v '(vector double-float)) 'double-float)
          ((typep v '(vector (unsigned-byte 8))) '(unsigned-byte 8))
          ((typep v '(vector (unsigned-byte 16))) '(unsigned-byte 16))
          ((typep v '(vector (signed-byte 16))) '(signed-byte 16))
          (t (%require (simple-vector-p v)) t))))

(defun %storage-width (type)
  ;; Width of a packed integer store, negative for signed storage.
  ;; Wider integer types upgrade to T.
  ;; TYPEP ranges, not INTEGERP or <=: the number library loads first.
  (cond ((eq type 'bit) 1)
        ((not (consp type)) nil)
        ((and (eq (car type) 'signed-byte) (consp (cdr type)) (null (cddr type))
              (typep (second type) '(integer 1 16))) -16)
        ((and (eq (car type) 'unsigned-byte) (consp (cdr type)) (null (cddr type))
              (typep (second type) '(integer 1 16)))
         (cond ((eql (second type) 1) 1) ((typep (second type) '(integer 2 8)) 8) (t 16)))
        ((and (eq (car type) 'mod) (consp (cdr type)) (null (cddr type))
              (typep (second type) '(integer 1 65536)))
         (cond ((typep (second type) '(integer 1 2)) 1)
               ((typep (second type) '(integer 3 256)) 8) (t 16)))
        ((and (eq (car type) 'integer) (consp (cdr type)) (consp (cddr type))
              (null (cdddr type))
              (typep (second type) '(integer -32768 -1))
              (typep (third type) '(signed-byte 16))) -16)
        ((and (eq (car type) 'integer) (consp (cdr type)) (consp (cddr type))
              (null (cdddr type))
              (typep (second type) '(integer 0 4611686018427387903))
              (typep (third type) '(integer -4611686018427387904 65535)))
         (cond ((typep (third type) '(integer -4611686018427387904 1)) 1)
               ((typep (third type) '(integer 2 255)) 8) (t 16)))))

(defun %character-type-p (type)
  ;; EQ tests, not MEMBER: the sequence library loads before this one.
  (or (eq type 'character) (eq type 'base-char)
      (eq type 'standard-char) (eq type 'extended-char)))

;;; The compiler expands literal DEFTYPEs. A computed element type needs
;;; the running image's expanders. Standalone units can omit the MOP.
(defun %expand-element-type (type)
  (if (and type (not (eq type t)) (fboundp 'egcl-mop::expand-type))
      (funcall 'egcl-mop::expand-type type)
      type))

(defun %upgraded-array-element-type (type &optional environment)
  (declare (ignore environment))
  (setf type (%expand-element-type type))
  ;; NIL is its own upgraded type: no object is of type NIL.
  (cond ((null type) nil)
        ((or (eq type 'double-float) (eq type 'long-float)) 'double-float)
        ((or (eq type 'base-char) (eq type 'standard-char)) 'base-char)
        ((%character-type-p type) 'character)
        (t (case (%storage-width type)
             (1 'bit) (8 '(unsigned-byte 8))
             (16 '(unsigned-byte 16)) (-16 '(signed-byte 16))
             (otherwise t)))))

;;; The storage of every element type below upgrades to T, but SBCL
;;; keeps a specialized store for it and so signals TYPE-ERROR on a
;;; wrong element. Arrays of rank other than one check stores against
;;; the declared type, widened to such a store so that no element SBCL
;;; accepts is rejected. Vectors check only their initial elements and
;;; start from zero, as SBCL's do (eg2-zt7e.72). Other element types are
;;; not checked.
(defun %md-checked-type (type)
  (flet ((width (bits)
           (cond ((not (typep bits '(integer 1 64))) nil)
                 ((typep bits '(integer 1 8)) 8) ((typep bits '(integer 9 16)) 16)
                 ((typep bits '(integer 17 32)) 32) (t 64))))
    (cond ((or (eq type 'fixnum) (eq type 'single-float)) type)
          ((and (consp type) (consp (cdr type)) (null (cddr type))
                (member (car type) '(signed-byte unsigned-byte)))
           (let ((bits (width (second type))))
             (and bits (not (and (eq (car type) 'unsigned-byte) (eql bits 8)))
                  (list (car type) bits))))
          (t nil))))

(defun %md-check-element (type value)
  ;; Constant types: TYPEP of a computed type parses it on every store.
  ;; SBCL's fixnums are wider than EGCL's.
  (unless (cond ((eq type 'fixnum) (or (typep value 'fixnum) (typep value '(signed-byte 64))))
                ((eq type 'single-float) (typep value 'single-float))
                ((eq (car type) 'signed-byte)
                 (case (second type)
                   (8 (typep value '(signed-byte 8))) (16 (typep value '(signed-byte 16)))
                   (32 (typep value '(signed-byte 32))) (t (typep value '(signed-byte 64)))))
                (t (case (second type)
                     (16 (typep value '(unsigned-byte 16))) (32 (typep value '(unsigned-byte 32)))
                     (t (typep value '(unsigned-byte 64))))))
    (error 'type-error :datum value :expected-type type))
  value)

(defun %typed-storage (size type initial supplied)
  ;; Select the same specialized backing stores and default fills as the
  ;; constant-type lowering. Every other element type upgrades to T, as
  ;; MAKE-ARRAY allows. Leave wrapping and contents to the caller.
  (setf type (%expand-element-type type))
  (let ((width (%storage-width type)))
    (cond ((null type)
           (%require (typep size '(integer 0 4294967293)))
           (when (and supplied (not (zerop size)))
             (error 'type-error :datum initial :expected-type nil))
           (%make "" nil 0 size nil))
          ((or (eq type 'double-float) (eq type 'long-float))
           (make-array size :element-type 'double-float :initial-element (if supplied initial 0d0)))
          ((eql width 1)
           (make-array size :element-type 'bit :initial-element (if supplied initial 0)))
          ((eql width 8)
           (make-array size :element-type '(unsigned-byte 8) :initial-element (if supplied initial 0)))
          ((eql width -16)
           (let ((checked (and supplied (%md-checked-type type))))
             (when checked (%md-check-element checked initial))
             (make-array size :element-type '(signed-byte 16) :initial-element (if supplied initial 0))))
          ((eql width 16)
           (make-array size :element-type '(unsigned-byte 16) :initial-element (if supplied initial 0)))
          ((or (eq type 'base-char) (eq type 'standard-char))
           (when (and supplied (not (typep initial 'base-char)))
             (error 'type-error :datum initial :expected-type 'base-char))
           (egcl-prim:make-base-string size (if supplied (char-code initial) 0)))
          ((%character-type-p type)
           (make-string size :initial-element (if supplied initial (code-char 0))))
          (t (let ((checked (%md-checked-type type)))
               (cond ((not checked) (make-array size :initial-element initial))
                     (supplied (make-array size :initial-element (%md-check-element checked initial)))
                     (t (make-array size :initial-element (if (eq type 'single-float) 0f0 0)))))))))

(defun %typed-initialize (storage contents type)
  ;; Check every element before the first store, as SBCL leaves no
  ;; partly initialized array behind either.
  (let ((checked (and (or (simple-vector-p storage) (eql (%storage-width type) -16))
                      (%md-checked-type type))))
    (when checked
      (if (listp contents)
          (let ((tail contents))
            (loop while (consp tail) do
              (%md-check-element checked (car tail))
              (setf tail (cdr tail))))
          (dotimes (i (length contents)) (%md-check-element checked (aref contents i)))))
    (%initialize storage contents)))

(defun %check-string-type (type)
  (%require (or (null type) (%character-type-p type))))

(defun %adjustable-array-p (v)
  (%check-array v)
  (cond ((%array-p v) (%md-adjustable v))
        ((%vector-p v)
         (let ((flag (%vector-adjustable v)))
           (if (consp flag) (car flag) (eq flag t))))
        (t (array-total-size v) nil)))

(defun %array-has-fill-pointer-p (v)
  (%check-array v)
  (cond ((%array-p v) nil)
        ((%vector-p v) (if (%vector-fill v) t nil))
        (t (array-total-size v) nil)))

(defun %fill-pointer (v)
  (unless (%array-has-fill-pointer-p v)
    (error 'type-error :datum v :expected-type '(and vector (satisfies array-has-fill-pointer-p))))
  (%vector-fill v))

(defun %set-fill (v fill)
  (%fill-pointer v)
  (setf (%vector-fill v) (%checked-fill (%vector-capacity v) fill)))

(defun %append-at (v index value)
  (setf (aref v index) value)
  (setf (%vector-fill v) (+ index 1))
  index)

(defun %vector-push (value v)
  (let ((index (%fill-pointer v)))
    (if (eq index (array-total-size v)) nil
        (%append-at v index value))))

(defun %vector-push-extend (value v &optional (extension 1 supplied))
  (%require (typep extension '(integer 1 4294967293)))
  (let* ((index (%fill-pointer v))
         (storage (%vector-storage v)))
    (if (eq index (array-total-size v))
        (progn
          (%require (%adjustable-array-p v))
          (when (null (%array-element-type v))
            (error 'type-error :datum value :expected-type nil))
          (let* ((delta (if supplied extension (if (eq index 0) 1 index)))
                 (size (+ index delta))
                 (next (cond ((stringp storage) (make-string size :element-type (%array-element-type storage)))
                             ((bit-vector-p storage) (make-array size :element-type 'bit))
                             ((typep storage '(vector (unsigned-byte 16)))
                              (make-array size :element-type '(unsigned-byte 16)))
                             ((typep storage '(vector (signed-byte 16)))
                              (make-array size :element-type '(signed-byte 16)))
                             ((typep storage '(vector (unsigned-byte 8)))
                              (make-array size :element-type '(unsigned-byte 8)))
                             (t (make-array size)))))
            (dotimes (i index) (setf (aref next i) (aref v i)))
            ;; Check the element before publishing either change.
            (setf (aref next index) value)
            (setf (%vector-storage v) next (%vector-capacity v) size (%vector-offset v) nil
                  (%vector-adjustable v) t)
            (setf (%vector-fill v) (+ index 1))
            index))
        (%append-at v index value))))

(defun %vector-pop (v)
  (let* ((index (- (%fill-pointer v) 1))
         (value (aref v index)))
    (setf (%vector-fill v) index)
    value))

(defun %initialize (storage contents)
  ;; Fill the entire capacity before exposing a shorter active length.
  (let ((size (array-total-size storage)))
    (%require (eq size (length contents)))
    (if (listp contents)
        (dotimes (i size)
          (setf (aref storage i) (car contents) contents (cdr contents)))
        (dotimes (i size)
          (setf (aref storage i) (aref contents i))))
    storage))

;; Upgraded integer types have both a signedness and a width. Avoid a
;; dependency on EQUAL in the standalone vector library.
(defun %same-storage-type-p (a b)
  (or (eq a b)
      (and (consp a) (consp b) (eq (car a) (car b)) (eql (second a) (second b)))))

(defun %displaced (size type base offset fill adjustable initial initial-p contents contents-p)
  (%require (typep size '(integer 0 4294967293)))
  (%require (typep offset '(integer 0 4294967293)))
  (unless base
    ;; The displacement target may be a runtime expression returning NIL.
    (%require (eq offset 0))
    (let ((storage (%typed-storage size type initial initial-p)))
      (when contents-p (%typed-initialize storage contents type))
      (return-from %displaced (%wrap storage fill adjustable))))
  (%require (not (or initial-p contents-p)))
  (let* ((md (%array-p base))
         (storage (if md (%md-storage base) base))
         (actual (%array-element-type storage))
         (wanted (%upgraded-array-element-type type))
         (flag (if adjustable t nil)))
    (%require (typep (- (- (array-total-size storage) offset) size) '(integer 0 4294967293)))
    (%require (%same-storage-type-p wanted actual))
    ;; Native indexing follows vector headers, never the multidimensional
    ;; parent. Give its first view a stable header that ADJUST-ARRAY can
    ;; update. Parents without views keep their direct storage.
    (when (and md (%md-adjustable base) (not (%vector-p storage)))
      (setf storage (%wrap storage nil t) (%md-storage base) storage))
    (%make storage (when fill (if (eq fill t) size (%checked-fill size fill)))
           (if md (cons flag base) flag) size offset)))

;; Indirect calls receive their arguments at runtime. Share storage,
;; displacement, contents and fill checks with compiled MAKE-ARRAY.
(defun %make-array (dimensions &rest options &key (element-type t)
                                    (initial-element nil initial-p)
                                    (initial-contents nil contents-p)
                                    adjustable fill-pointer displaced-to
                                    (displaced-index-offset 0))
  (%require (not (and initial-p contents-p)))
  ;; A call that reaches this function at run time, such as through
  ;; FUNCALL or the reader, may still ask for rank zero or several.
  (when (and (listp dimensions) (or (null dimensions) (cdr dimensions)))
    (return-from %make-array (apply #'%make-md-array dimensions options)))
  (let ((size (if (consp dimensions)
                  (progn (%require (null (cdr dimensions))) (car dimensions))
                  dimensions)))
    (%displaced size element-type displaced-to displaced-index-offset
                fill-pointer adjustable initial-element initial-p
                initial-contents contents-p)))

(defun %vector-from-args (&rest elements)
  (%initialize (make-array (length elements)) elements))
