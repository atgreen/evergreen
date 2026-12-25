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
  adjustable)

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

(defun %octet-window (v end)
  ;; END was checked against the sequence length. Each parent contributes
  ;; its full capacity, even when its own fill pointer is smaller.
  (let ((offset 0))
    (loop while (%vector-p v) do
      (when (> (+ offset end) (%vector-capacity v))
        (return-from %octet-window nil))
      (setf offset (+ offset (or (%vector-offset v) 0))
            v (%vector-storage v)))
    (when (and (typep v '(simple-array (unsigned-byte 8) (*)))
               (<= (+ offset end) (length v)))
      (values v offset))))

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
      (typep v '(vector (signed-byte 16)))
      (not (null (egcl-prim:packed-vector-kind v)))))

;; Keep the codes in sync with runtime/src/code/packed.rs.
(defun %packed-element-type (code)
  (case code
    (1 '(signed-byte 8)) (2 '(unsigned-byte 32)) (3 '(signed-byte 32))
    (4 '(unsigned-byte 64)) (5 '(signed-byte 64)) (6 'single-float) (7 'fixnum) (8 '(unsigned-byte 62))
    (9 '(unsigned-byte 7)) (10 '(unsigned-byte 15))
    (11 '(unsigned-byte 31)) (12 '(unsigned-byte 63))))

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
          ((simple-vector-p v) t)
          (t (%packed-element-type (egcl-prim:packed-vector-kind v))))))

;; Keep each intersection of a signed and unsigned store. For example
;; (INTEGER 0 127) must upgrade to a subtype of both UB8 and SB8.
(defun %unsigned-width (n)
  (cond ((typep n 'bit) 1)
        ((typep n '(unsigned-byte 7)) 7) ((typep n '(unsigned-byte 8)) 8)
        ((typep n '(unsigned-byte 15)) 15) ((typep n '(unsigned-byte 16)) 16)
        ((typep n '(unsigned-byte 31)) 31) ((typep n '(unsigned-byte 32)) 32)
        ((typep n '(unsigned-byte 62)) 62) ((typep n '(unsigned-byte 63)) 63)
        ((typep n '(unsigned-byte 64)) 64)))

(defun %storage-width (type)
  ;; Width of the narrowest integer store, negative for signed storage.
  ;; Use constant TYPEP ranges because the number library loads first.
  (cond ((eq type 'bit) 1)
        ((eq type 'fixnum) -63)
        ((or (eq type 'single-float) (eq type 'short-float)) :single)
        ((not (and (consp type) (consp (cdr type)))) nil)
        ((and (null (cddr type)) (eq (car type) 'signed-byte))
         (let ((n (second type)))
           (cond ((typep n '(integer 1 8)) -8) ((typep n '(integer 9 16)) -16)
                 ((typep n '(integer 17 32)) -32) ((typep n '(integer 33 63)) -63)
                 ((eql n 64) -64))))
        ((and (null (cddr type)) (eq (car type) 'unsigned-byte)
              (typep (second type) '(integer 1 64)))
         (%unsigned-width (- (ash 1 (second type)) 1)))
        ((and (null (cddr type)) (eq (car type) 'mod)
              (typep (second type) '(integer 1 18446744073709551616)))
         (%unsigned-width (- (second type) 1)))
        ((and (eq (car type) 'eql) (null (cddr type)) (typep (second type) 'integer))
         (%storage-width (list 'integer (second type) (second type))))
        ((and (eq (car type) 'integer) (consp (cddr type)) (null (cdddr type)))
         (let ((lo (second type)) (hi (third type)))
           (when (and (consp lo) (null (cdr lo)) (typep (car lo) 'integer))
             (setf lo (+ (car lo) 1)))
           (when (and (consp hi) (null (cdr hi)) (typep (car hi) 'integer))
             (setf hi (- (car hi) 1)))
           (cond ((typep lo '(unsigned-byte 64))
                  (%unsigned-width hi))
                 ((and (typep lo '(signed-byte 8)) (typep hi '(signed-byte 8))) -8)
                 ((and (typep lo '(signed-byte 16)) (typep hi '(signed-byte 16))) -16)
                 ((and (typep lo '(signed-byte 32)) (typep hi '(signed-byte 32))) -32)
                 ((and (typep lo 'fixnum) (typep hi 'fixnum)) -63)
                 ((and (typep lo '(signed-byte 64)) (typep hi '(signed-byte 64))) -64))))))

(defun %packed-code (width)
  (case width (-8 1) (32 2) (-32 3) (64 4) (-64 5) (:single 6) (-63 7) (62 8)
        (7 9) (15 10) (31 11) (63 12)))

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
        (t (let ((width (%storage-width type)))
             (case width
               (1 'bit) (8 '(unsigned-byte 8))
               (16 '(unsigned-byte 16)) (-16 '(signed-byte 16))
               (otherwise (or (%packed-element-type (%packed-code width)) t)))))))

(defun %check-packed-initial (code value)
  (unless (case code
            (1 (typep value '(signed-byte 8))) (2 (typep value '(unsigned-byte 32)))
            (3 (typep value '(signed-byte 32))) (4 (typep value '(unsigned-byte 64)))
            (5 (typep value '(signed-byte 64))) (6 (typep value 'single-float))
            (7 (typep value 'fixnum)) (8 (typep value '(unsigned-byte 62)))
            (9 (typep value '(unsigned-byte 7))) (10 (typep value '(unsigned-byte 15)))
            (11 (typep value '(unsigned-byte 31))) (12 (typep value '(unsigned-byte 63))))
    (error 'type-error :datum value :expected-type (%packed-element-type code))))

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
          ((%packed-code width)
           (%require (typep size '(integer 0 4294967293)))
           (let* ((code (%packed-code width))
                  (value (if supplied initial (if (eq width :single) 0f0 0))))
             (%check-packed-initial code value)
             (egcl-prim:make-packed-vector size code value)))
          ((eql width 1)
           (make-array size :element-type 'bit :initial-element (if supplied initial 0)))
          ((eql width 8)
           (make-array size :element-type '(unsigned-byte 8) :initial-element (if supplied initial 0)))
          ((eql width -16)
           (make-array size :element-type '(signed-byte 16) :initial-element (if supplied initial 0)))
          ((eql width 16)
           (make-array size :element-type '(unsigned-byte 16) :initial-element (if supplied initial 0)))
          ((or (eq type 'base-char) (eq type 'standard-char))
           (when (and supplied (not (typep initial 'base-char)))
             (error 'type-error :datum initial :expected-type 'base-char))
           (egcl-prim:make-base-string size (if supplied (char-code initial) 0)))
          ((%character-type-p type)
           (make-string size :initial-element (if supplied initial (code-char 0))))
          (t (make-array size :initial-element initial)))))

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
                 (next (%typed-storage size (%array-element-type storage) nil nil)))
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
      (when contents-p (%initialize storage contents))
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
