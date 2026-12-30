;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Fallbacks for calls left intact by the shared compiler macros.
(defun %scan (kind item seq predicate key test negate start end backwards)
  (let* ((length (length seq))
         (limit (if end (%size end) length))
         (remaining (%size (- limit (%size start))))
         (index (if backwards (- limit 1) start))
         (cells (listp seq))
         (result (if (eq kind :count) 0)))
    (%size (- length limit))
    ;; Reverse just the selected list spine, never the user's conses.
    (if cells
        (progn
          (dotimes (i start) (setf seq (cdr seq)))
          (if backwards
              (let ((rev nil))
                (dotimes (i remaining)
                  (setf rev (cons (car seq) rev))
                  (setf seq (cdr seq)))
                (setf seq rev)))))
    (loop while (not (eq remaining 0)) do
      (let* ((value (if cells (car seq) (aref seq index)))
             (projected (if key (funcall key value) value))
             (hit (if predicate (funcall item projected)
                      (funcall test item projected))))
        (setf remaining (- remaining 1))
        (if (if negate (not hit) hit)
            (if (eq kind :count)
                (setf result (+ result 1))
                (progn
                  (setf result (if (eq kind :find) value index))
                  (setf remaining 0))))
        (if cells (setf seq (cdr seq)))
        (setf index (if backwards (- index 1) (+ index 1)))))
    result))

;;; The default EQL test without a key over a simple string or simple
;;; vector. EQ settles EQL for immediates, which every character is.
(defun %scan-eql (kind item seq start end backwards)
  (let* ((length (length seq))
         (limit (if end (%size end) length))
         (remaining (%size (- limit (%size start))))
         (string (simple-string-p seq))
         (same (or string (typep item 'fixnum) (characterp item) (symbolp item)))
         (index (if backwards (- limit 1) start))
         (stride (if backwards -1 1))
         (result (if (eq kind :count) 0)))
    (%size (- length limit))
    (loop while (not (eq remaining 0)) do
      (let ((value (if string (schar seq index) (svref seq index))))
        (when (if same (eq item value) (eql item value))
          (if (eq kind :count)
              (setf result (+ result 1))
              (return-from %scan-eql (if (eq kind :find) value index))))
        (setf remaining (- remaining 1) index (+ index stride))))
    result))

(defun %simple-scan-p (seq key supplied negate)
  (and (not supplied) (not negate) (not key) (or (simple-string-p seq) (simple-vector-p seq))))

(defun %count (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (when (%simple-scan-p seq key supplied negate)
    (return-from %count (%scan-eql :count item seq start end from-end)))
  (%scan :count item seq nil key (if negate test-not test) negate start end from-end))

(defun %count-if (fn seq &key key (start 0) end from-end)
  (%scan :count fn seq t key nil nil start end from-end))

(defun %find (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (when (%simple-scan-p seq key supplied negate)
    (return-from %find (%scan-eql :find item seq start end from-end)))
  (%scan :find item seq nil key (if negate test-not test) negate start end from-end))

(defun %find-if (fn seq &key key (start 0) end from-end)
  (%scan :find fn seq t key nil nil start end from-end))

(defun %position (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (when (%simple-scan-p seq key supplied negate)
    (return-from %position (%scan-eql :position item seq start end from-end)))
  (%scan :position item seq nil key (if negate test-not test) negate start end from-end))

(defun %position-if (fn seq &key key (start 0) end from-end)
  (%scan :position fn seq t key nil nil start end from-end))

;;; Expand a DEFTYPE name. An image without the MOP library has none.
(defun %derived-type (spec)
  (if (fboundp 'egcl-mop::expand-type) (funcall 'egcl-mop::expand-type spec) spec))

;;; Decode the same storage policies as SEQUENCE-TYPE. A dimension
;;; constrains capacity on an identity conversion, active length on copy.
(defun %result-type (spec)
  ;; A union can specify alternative lengths, but allocation requires
  ;; one unambiguous storage kind before calling the mapping function.
  (when (and (consp spec) (eq (car spec) 'or))
    (let ((storage nil) (lengths nil))
      (dolist (choice (cdr spec))
        (multiple-value-bind (kind dimension) (%result-type choice)
          (%require (or (null storage) (eq storage kind)))
          (setf storage kind)
          (push (cond ((null dimension) t)
                      ((integerp dimension) (list 'eql dimension))
                      (t dimension))
                lengths)))
      (%require storage)
      (return-from %result-type (values storage (cons 'or lengths)))))
  (unless (or (symbolp spec) (consp spec)) (setf spec (class-name spec)))
  (case spec
    (null (return-from %result-type (values :list 0)))
    (cons (return-from %result-type (values :list '(integer 1 *)))))
  (let ((name (if (consp spec) (car spec) spec))
        (options (if (consp spec) (cdr spec)))
        (element '*))
    (when (and (eq name 'simple-array) (consp options) (consp (cdr options))
               (null (cddr options)) (consp (second options)) (null (cdr (second options)))
               (not (eq (first options) '*))
               (first options))
      (let ((type (upgraded-array-element-type (first options))))
        (cond ((eq type t) (setf name 'simple-vector options (second options)))
              ((or (consp type) (member type '(single-float double-float fixnum)))
               (return-from %result-type
                 (values (cons :simple-numeric type)
                         (unless (eq (car (second options)) '*) (%size (car (second options))))))))))
    (when (and (member name '(array simple-array)) (consp options)
               (null (car options)) (consp (cdr options)) (null (cddr options))
               (or (eql (second options) 1)
                   (and (consp (second options)) (null (cdr (second options))))))
      (setf name 'vector options (cons nil (if (eql (second options) 1) nil (second options)))))
    (if (eq name 'vector)
        (if options
            (progn (setf element (car options)) (setf options (cdr options)))))
    (unless (eq element '*)
      (setf element (upgraded-array-element-type element)))
    (let ((kind (cond ((eq spec 'list) :list)
                      ((eq name 'simple-vector) :simple)
                      ((eq name 'simple-bit-vector) :simple-bits)
                      ((eq name 'bit-vector) :bits)
                      ((member name '(string simple-string)) :string)
                      ((member name '(base-string simple-base-string)) :base-string)
                      ((eq name 'vector)
                       (cond ((null element) :nil-vector)
                             ((eq element '*) :vector)
                             ((eq element t) :general)
                             ((eq element 'character) :string)
                             ((eq element 'base-char) :base-string)
                             ((eq element 'bit) :bits)
                             ((eq element 'double-float) :doubles)
                             ((equal element '(unsigned-byte 8)) :octets)
                             ((equal element '(unsigned-byte 16)) :u16s)
                             ((equal element '(signed-byte 16)) :i16s)
                             (t (cons :numeric element))))))
          (dimension (if options (car options) '*)))
      (unless kind
        (let ((expanded (%derived-type spec)))
          (unless (eq expanded spec) (return-from %result-type (%result-type expanded)))))
      (%require kind)
      (%require (null (cdr options)))
      (values kind (if (eq dimension '*) nil (%size dimension))))))

(defun %vector-kind (seq)
  (cond ((stringp seq) (if (eq (array-element-type seq) 'base-char) :base-string :string))
        ((bit-vector-p seq) :bits)
        ((typep seq '(vector double-float)) :doubles)
        ((typep seq '(vector (unsigned-byte 8))) :octets)
        ((typep seq '(vector (unsigned-byte 16))) :u16s)
        ((typep seq '(vector (signed-byte 16))) :i16s)
        ((simple-vector-p seq) :general)
        (t (let ((type (array-element-type seq)))
             (if (or (null type) (eq type t)) :general (cons :numeric type))))))

(defun %matches (seq kind)
  (cond ((listp seq) (eq kind :list))
        ((eq kind :nil-vector) (and (vectorp seq) (null (array-element-type seq))))
        ((eq kind :simple) (simple-vector-p seq))
        ((eq kind :simple-bits) (simple-bit-vector-p seq))
        ((eq kind :simple-u16s) (typep seq '(simple-array (unsigned-byte 16) (*))))
        ((eq kind :simple-i16s) (typep seq '(simple-array (signed-byte 16) (*))))
        ((consp kind)
         (and (equal (cdr kind) (array-element-type seq))
              (or (eq (car kind) :numeric)
                  (and (not (adjustable-array-p seq)) (not (array-has-fill-pointer-p seq))
                       (not (array-displacement seq))))))
        ((eq kind :vector) t)
        (t (eq kind (%vector-kind seq)))))

(defun %check-result-length (dimension n)
  (cond ((consp dimension)
         (unless (typep n dimension)
           (error 'type-error :datum n :expected-type dimension)))
        (dimension (%require (eq dimension n)))))

(defun %allocate (kind dimension n)
  (%check-result-length dimension n)
  (cond ((consp kind) (make-array n :element-type (cdr kind)))
        ((eq kind :nil-vector) (make-array n :element-type nil))
        ((eq kind :string) (make-string n))
        ((eq kind :base-string) (make-string n :element-type 'base-char))
        ((eq kind :doubles) (make-array n :element-type 'double-float))
        ((eq kind :octets) (make-array n :element-type '(unsigned-byte 8)))
        ((member kind '(:u16s :simple-u16s)) (make-array n :element-type '(unsigned-byte 16)))
        ((member kind '(:i16s :simple-i16s)) (make-array n :element-type '(signed-byte 16)))
        ((or (eq kind :bits) (eq kind :simple-bits)) (make-array n :element-type 'bit))
        (t (make-array n))))

(defun %finish (kind out n)
  (if (eq kind :list)
      (let ((result nil))
        (dotimes (i n result)
          (setf result (cons (aref out (- (- n 1) i)) result))))
      out))

(defun %join-string-slice (out pos seq start size)
  ;; The destination is fresh. Copy flat character spans in blocks,
  ;; retaining element checks for lists and other vector layouts.
  (when (if (<= size 4096)
            (egcl-prim:copy-characters out pos seq start size)
            (%replace-long-vector out pos seq start size))
    (return-from %join-string-slice (+ pos size)))
  (let ((cells (listp seq)))
    (when cells (setf seq (%nthcdr start seq)))
    (dotimes (i size pos)
      (setf (aref out pos) (if cells (car seq) (aref seq (+ start i))))
      (when cells (setf seq (cdr seq)))
      (incf pos))))

(defun %join (kind dimension sources)
  (let ((rest sources) (n 0) (pos 0))
    (loop while rest do
      (progn (setf n (+ n (length (car rest)))) (setf rest (cdr rest))))
    (let ((out (%allocate kind dimension n)))
      (when (member kind '(:string :base-string))
        (loop while sources do
          (let ((seq (car sources)))
            (setf pos (%join-string-slice out pos seq 0 (length seq)))
            (setf sources (cdr sources))))
        (return-from %join out))
      (loop while sources do
        (let* ((seq (car sources)) (cells (listp seq)))
          (dotimes (i (length seq))
            (setf (aref out pos) (if cells (car seq) (aref seq i)))
            (if cells (setf seq (cdr seq)))
            (setf pos (+ pos 1)))
          (setf sources (cdr sources))))
      (%finish kind out n))))

;;; %JOIN only advances its local cursor. Reuse a short proper list
;;; without spreading it into a packet and rebuilding it as &REST.
;;; Defer long, dotted and circular lists to the usual APPLY checks.
(defun %apply-join (spec kind sources)
  (let ((tail sources) (one nil) (strings (eq kind :string)))
    (dotimes (i 32)
      (when (null tail)
        (when (and strings one)
          (let ((copy (egcl-prim:try-string-slice :slice one 0 nil)))
            (when copy (return-from %apply-join copy))))
        (return-from %apply-join (%join kind nil sources)))
      (unless (consp tail) (return))
      (when strings
        (let ((piece (car tail)))
          (cond ((not (simple-string-p piece)) (setf strings nil))
                ((zerop (length piece)))
                (one (setf strings nil))
                (t (setf one piece)))))
      (setf tail (cdr tail))))
  (apply #'concatenate spec sources))

(defun %concatenate (spec &rest sources)
  (multiple-value-bind (kind dimension) (%result-type spec)
    (%join kind dimension sources)))

(defun %coerce (seq spec)
  ;; Preserve identity before converting. A class designator can also
  ;; name a conversion target, such as the built-in class VECTOR.
  (when (eq spec t) (return-from %coerce seq))
  (unless (or (symbolp spec) (consp spec))
    (when (typep seq spec) (return-from %coerce seq))
    (setf spec (class-name spec)))
  (case spec
    (function
     (return-from %coerce
       (cond ((functionp seq) seq)
             ((and (consp seq) (eq (car seq) 'lambda))
              (values (funcall 'compile nil seq)))
             ;; FDEFINITION also exposes non-callable operator bindings.
             ((symbolp seq)
              (or (%read-function seq nil) (error 'undefined-function :name seq)))
             ((and (consp seq) (eq (car seq) 'setf)) (fdefinition seq))
             (t (error 'type-error :datum seq :expected-type 'function)))))
    ((character base-char standard-char extended-char)
     (let ((ch (character seq)))
       (unless (typep ch spec) (error 'type-error :datum ch :expected-type spec))
       (return-from %coerce ch)))
    (complex (when (numberp seq)
               (return-from %coerce (if (complexp seq) seq (complex seq))))))
  (when (and (consp spec) (eq (car spec) 'complex) (numberp seq))
    (let ((part (if (cdr spec) (second spec) '*)))
      (when (or (eq part '*) (typep (realpart seq) part))
        (return-from %coerce (%coerce seq 'complex)))
      (return-from %coerce
        (complex (%coerce (realpart seq) part)
                 (%coerce (if (complexp seq) (imagpart seq) 0) part)))))
  ;; Numeric targets convert reals. Sequence types copy below.
  (when (realp seq)
    (case spec
      (float (return-from %coerce (if (floatp seq) seq (float seq 1.0))))
      ((single-float short-float) (return-from %coerce (float seq 1.0)))
      ((double-float long-float) (return-from %coerce (float seq 1d0)))
      ((real number t) (return-from %coerce seq))
      (rational (when (rationalp seq) (return-from %coerce seq)))))
  ;; Common sequence targets already have a storage and dimension check.
  (unless (member (if (consp spec) (car spec) spec)
                  '(list vector simple-vector string simple-string
                    base-string simple-base-string bit-vector simple-bit-vector))
    (when (typep seq spec) (return-from %coerce seq))
    (let ((expanded (%derived-type spec)))
      (unless (eq expanded spec) (return-from %coerce (%coerce seq expanded))))
    ;; (DOUBLE-FLOAT 0D0 *) or (OR SINGLE-FLOAT): convert to the one float
    ;; format that SPEC allows. The result must also be in its range.
    (when (and (realp seq) (consp spec))
      (let ((number (cond ((subtypep spec 'single-float) (float seq 1.0))
                          ((subtypep spec 'double-float) (float seq 1d0))
                          ((subtypep spec 'float) (if (floatp seq) seq (float seq 1.0))))))
        (when number
          (unless (typep number spec) (error 'type-error :datum number :expected-type spec))
          (return-from %coerce number)))))
  (multiple-value-bind (kind dimension) (%result-type spec)
    (if (if (and (or (%matches seq kind)
                     (and (eq kind :string) (stringp seq)
                          (member (if (consp spec) (car spec) spec) '(string simple-string))))
                 (or (not (member (if (consp spec) (car spec) spec) '(simple-string simple-base-string)))
                     (simple-string-p seq)))
            (cond ((not dimension) t)
                  ((consp dimension) (typep seq spec))
                  ((listp seq) (null seq))
                  (t (eq dimension (array-total-size seq)))))
        seq (%join kind dimension (list seq)))))

(defun %map-sequences (spec fn sources mode &optional dest)
  (multiple-value-bind (kind dimension) (if spec (%result-type spec) (values nil nil))
    ;; Evergreen lib/boot.lisp uses capacity for MAP-INTO destinations.
    ;; Source cursors always stop at the active length, even on aliasing.
    (let* ((into (eq mode :into))
           (cells (and into (listp dest)))
           (tail dest)
           (n (cond ((not into) (length (car sources)))
                    (cells (length dest))
                    (t (array-total-size dest))))
           (width (length sources))
           (one (eql width 1))
           (source (car sources))
           (cells-in (and one (listp source)))
           (cursors (unless one (make-array width))))
      (if one
          (when into (setf n (min n (length source))))
          (dotimes (i width)
            (let* ((seq (car sources)) (size (length seq)))
              (if (typep (- n size) '(integer 1 4294967293)) (setf n size))
              (setf (aref cursors i) seq sources (cdr sources)))))
      (let ((out (if into dest (if kind (%allocate kind dimension n)))))
        (dotimes (i n)
          (let ((value
                  (if one
                      ;; Advance before the callback, including in-place MAP-INTO.
                      (funcall fn (if cells-in
                                      (prog1 (car source) (setf source (cdr source)))
                                      (aref source i)))
                      ;; Build arguments backwards so APPLY sees source order.
                      (let ((args nil))
                        (dotimes (j width)
                          (let* ((p (- (- width 1) j)) (seq (aref cursors p)))
                            (setf args (cons (if (listp seq) (car seq) (aref seq i)) args))
                            (if (listp seq) (setf (aref cursors p) (cdr seq)))))
                        (apply fn args)))))
            (cond ((and (eq mode :every) (not value)) (return-from %map-sequences nil))
                  ((and (eq mode :some) value) (return-from %map-sequences value))
                  (cells (setf (car tail) value tail (cdr tail)))
                  ((or into kind) (setf (aref out i) value)))))
        (cond (into
               (when (and (not cells) (array-has-fill-pointer-p dest))
                 (setf (fill-pointer dest) n))
               dest)
              ((eq mode :every) t)
              (t (%finish kind out n)))))))

;;; Keep callback operations with the other mapping functions. LOOP takes
;;; a stable key snapshot so callbacks may delete the current entry.
(defun %maphash (function table)
  (loop for key being the hash-keys of table using (hash-value value)
        do (funcall function key value))
  nil)

(defun %map-into (dest fn &rest sources)
  (unless (or (listp dest) (vectorp dest))
    (error 'type-error :datum dest :expected-type 'sequence))
  (%map-sequences nil fn sources :into dest))

(defun %map (spec fn first &rest more)
  (%map-sequences spec fn (cons first more) nil))

;;; One sequence, the usual case, without the source list or cursors.
(defun %some-one (fn seq every)
  (if (listp seq)
      (let ((tail seq))
        (loop while (consp tail) do
          (let ((value (funcall fn (car tail))))
            (if every
                (unless value (return-from %some-one nil))
                (when value (return-from %some-one value))))
          (setf tail (cdr tail)))
        (when tail (error 'type-error :datum tail :expected-type 'list)))
      (dotimes (i (length seq))
        (let ((value (funcall fn (aref seq i))))
          (if every
              (unless value (return-from %some-one nil))
              (when value (return-from %some-one value))))))
  every)

(defun %every (fn first &rest more)
  (unless (or (functionp fn) (symbolp fn))
    (error 'type-error :datum fn :expected-type '(or function symbol)))
  (if more
      (%map-sequences nil fn (cons first more) :every)
      (%some-one fn first t)))

(defun %some (fn first &rest more)
  (unless (or (functionp fn) (symbolp fn))
    (error 'type-error :datum fn :expected-type '(or function symbol)))
  (if more
      (%map-sequences nil fn (cons first more) :some)
      (%some-one fn first nil)))

(defun %member (item list &key key (test #'eql supplied) (test-not nil negate))
  (%require (not (and supplied negate)))
  (loop while list do
    (let* ((element (car list))
           (value (if key (funcall key element) element)))
      (when (if negate (not (funcall test-not item value)) (funcall test item value))
        (return-from %member list))
      (setf list (cdr list))))
  nil)

;; Evergreen lib/boot.lisp ADJOIN applies KEY to the item as well.
(defun %adjoin (item list &key key (test #'eql supplied) (test-not nil negate))
  (%require (not (and supplied negate)))
  (let ((value (if key (funcall key item) item)))
    (if (if negate (%member value list :key key :test-not test-not)
            (%member value list :key key :test test))
        list (cons item list))))

(defun %map-lists (collect fn first more)
  (%require (listp first))
  ;; With one input the only storage needed is the result itself.
  (unless more
    (unless (and collect first)
      (dolist (item first) (funcall fn item))
      (return-from %map-lists nil))
    (let* ((head (list (funcall fn (car first)))) (tail head))
      (dolist (item (cdr first))
        (setf tail (%write-cdr tail (list (funcall fn item)))))
      (return-from %map-lists head)))
  (let* ((width (length more)) (rest (make-array width))
         (head (cons nil nil)) (tail head))
    (dotimes (i width)
      (%require (listp (car more)))
      (setf (aref rest i) (car more))
      (setf more (cdr more)))
    (loop while first do
      (let ((args nil))
        (dotimes (i width)
          (let* ((j (- (- width 1) i)) (xs (aref rest j)))
            (unless xs (return-from %map-lists (cdr head)))
            (setf args (cons (car xs) args))
            (setf (aref rest j) (cdr xs))))
        (let ((value (if args (apply fn (car first) args) (funcall fn (car first)))))
          (when collect (setf tail (%write-cdr tail (list value)))))
        (setf first (cdr first))))
    (cdr head)))

(defun %compact (seq data skip n)
  (if (listp seq)
      (let ((out nil))
        (dotimes (i (length data) out)
          (let ((x (aref data (- (- (length data) 1) i))))
            (unless (eq x skip) (setf out (cons x out))))))
      (let* ((kind (%vector-kind seq))
             (out (%allocate kind nil n)) (j 0))
        (dotimes (i (length data) out)
          (let ((x (aref data i)))
            (unless (eq x skip)
              (setf (aref out j) x)
              (setf j (+ j 1))))))))

;;; Snapshot the active elements. A fresh marker cannot collide with NIL
;;; or any element supplied by the caller.
(defun %filter (seq start end backwards count drop &optional (replacement nil replacep))
  (let* ((n (length seq)) (limit (if end (%size end) n))
         (width (%size (- limit (%size start))))
         (index (if backwards (- limit 1) start))
         (skip (cons nil nil)) (data (%join :general nil (list seq))))
    (%size (- n limit))
    (when count
      (%require (typep count 'fixnum))
      (unless (typep count '(unsigned-byte 62)) (setf count 0)))
    (dotimes (i width)
      (when (eq count 0) (return-from %filter (%compact seq data skip n)))
      (when (funcall drop (aref data index))
        (setf (aref data index) (if replacep replacement skip))
        (unless replacep (setf n (- n 1)))
        (if count (setf count (- count 1))))
      (setf index (if backwards (- index 1) (+ index 1))))
    (%compact seq data skip n)))

(defun %remove (item seq &key key (test #'eql supplied) (test-not nil negate)
                          (start 0) end from-end count)
  (%require (not (and supplied negate)))
  (%filter seq start end from-end count
           (lambda (x)
             (let ((value (if key (funcall key x) x)))
               (if negate (not (funcall test-not item value)) (funcall test item value))))))

;;; Adapted from Evergreen lib/boot.lisp. Whole-list removal needs no
;;; snapshot. Append only to fresh cells so predicates see the original.
(defun %remove-if (pred seq &key key (start 0) end count from-end)
  (if (and (listp seq) (eq start 0) (not end) (not count) (not from-end))
      (let* ((head (list nil)) (tail head))
        (dolist (x seq (cdr head))
          (unless (funcall pred (if key (funcall key x) x))
            (setf tail (%write-cdr tail (list x))))))
      (%filter seq start end from-end count
               (lambda (x) (funcall pred (if key (funcall key x) x))))))

(defun %remove-if-not (pred seq &key key (start 0) end count from-end)
  (%remove-if (lambda (x) (not (funcall pred x))) seq
              :key key :start start :end end :count count :from-end from-end))

;;; Evergreen indexes the second list for default EQL. An arbitrary
;;; test must receive the left key first, even when it is asymmetric.
(defun %set-filter (a b key test supplied test-not negate keep)
  (%require (not (and supplied negate)))
  (let* ((seen (if (and a b (not supplied) (not negate))
                   (make-hash-table :test 'eql :size (length b))))
         (head (list nil)) (tail head))
    (when seen
      (dolist (y b)
        (setf (gethash (if key (funcall key y) y) seen) t)))
    (dolist (x a (cdr head))
      (let ((value (if key (funcall key x) x)))
        (let ((present (cond (seen (gethash value seen))
                             (negate (%member value b :key key :test-not test-not))
                             (t (%member value b :key key :test test)))))
          (when (if keep present (not present))
            (setf tail (%write-cdr tail (list x)))))))))

(defun %set-difference (a b &key key (test #'eql supplied) (test-not nil negate))
  (%set-filter a b key test supplied test-not negate nil))

(defun %intersection (a b &key key (test #'eql supplied) (test-not nil negate))
  (%set-filter a b key test supplied test-not negate t))

(defun %set-exclusive-or (a b &key key (test #'eql supplied) (test-not nil negate))
  ;; Evergreen's second pass reverses the scan but keeps the predicate's
  ;; arguments in original left-to-right order.
  (let ((left (%set-filter a b key test supplied test-not negate nil)))
    (%nconc left
            (cond (negate (%set-difference b a :key key :test-not
                                           (lambda (y x) (funcall test-not x y))))
                  (supplied (%set-difference b a :key key :test
                                             (lambda (y x) (funcall test x y))))
                  (t (%set-difference b a :key key))))))

(defun %delete-duplicates (seq &rest options)
  (apply #'%remove-duplicates seq options))

(defun %make-sequence (type size &key (initial-element nil supplied))
  (multiple-value-bind (kind dimension) (%result-type type)
    (%size size)
    (if (eq kind :list)
        (progn
          (%check-result-length dimension size)
          (%make-list size :initial-element initial-element))
        (let ((element (%general-element type)))
          (if element
              ;; MAKE-ARRAY zeroes and checks a vector of fixnums or floats.
              (progn
                (%check-result-length dimension size)
                (if supplied
                    (make-array size :element-type element :initial-element initial-element)
                    (make-array size :element-type element)))
              (let ((out (%allocate kind dimension size)))
                (when supplied
                  (dotimes (i size) (setf (aref out i) initial-element)))
                out))))))

(defun %general-element (type)
  ;; The declared element type of a (VECTOR E) or (SIMPLE-ARRAY E (N))
  ;; whose storage upgrades to T, or NIL.
  (let ((element (and (consp type) (member (car type) '(vector simple-array))
                      (consp (cdr type)) (second type))))
    (and element (not (eq element '*)) (not (eq element t))
         (eq (upgraded-array-element-type element) t)
         element)))

(defun %endp (xs)
  (unless (listp xs) (error 'type-error :datum xs :expected-type 'list))
  (null xs))

;;; Evergreen lib/boot.lisp LIST-LENGTH uses Floyd's cycle test.
(defun %list-length (list)
  (do ((n 0 (+ n 2)) (fast list (cddr fast)) (slow list (cdr slow)))
      (nil)
    (unless (consp fast)
      (%require (null fast))
      (return n))
    (unless (consp (cdr fast))
      (%require (null (cdr fast)))
      (return (+ n 1)))
    (when (and (eq fast slow) (not (eq n 0))) (return nil))))

(defun %remove-duplicates (seq &key key (test 'eql supplied) (test-not nil negate)
                                   (start 0) end from-end)
  (%require (not (and supplied negate)))
  ;; Visit the survivor first. Arbitrary predicates have no compatible hash.
  (let ((table (unless negate
                 ;; A function object names the same test as its symbol.
                 (let ((hash (find test '(eq eql equal equalp)
                                   :test (lambda (x name) (or (eq x name) (eq x (fdefinition name)))))))
                   (when hash (make-hash-table :test hash)))))
        (seen nil))
    (%filter seq start end (not from-end) nil
             (lambda (x)
               (let ((value (if key (funcall key x) x)))
                 (if table
                     (if (gethash value table) t
                         (progn (setf (gethash value table) t) nil))
                     (if (if negate (%member value seen :test-not test-not)
                             (%member value seen :test test))
                         t (progn (setf seen (cons value seen)) nil))))))))

;;; Use Evergreen's iterative tail-copy algorithm. Preserve a dotted
;;; terminator for COPY-LIST and share only APPEND's final argument.
(defun %copy-list (xs)
  (%ldiff xs nil))

;;; Evergreen lib/boot.lisp preserves an unmatched dotted terminator.
(defun %ldiff (xs object)
  (unless (listp xs) (error 'type-error :datum xs :expected-type 'list))
  (let* ((head (cons nil nil)) (tail head))
    (loop while (and (consp xs) (not (eql xs object))) do
      (progn
        (setf tail (%write-cdr tail (list (car xs))))
        (setf xs (cdr xs))))
    (unless (eql xs object) (%write-cdr tail xs))
    (cdr head)))

;;; Evergreen's lead pointer stops at the terminator even for large N.
(defun %last (xs &optional (n 1))
  (unless (listp xs)
    (error 'type-error :datum xs :expected-type 'list))
  (unless (typep n '(integer 0 4611686018427387903))
    (when (typep n '(integer 0 *)) (return-from %last xs))
    (error 'type-error :datum n :expected-type '(integer 0)))
  (let ((lead xs))
    (loop while (and (consp lead) (not (eq n 0))) do
      (setf lead (cdr lead))
      (setf n (- n 1)))
    (loop while (consp lead) do
      (setf lead (cdr lead))
      (setf xs (cdr xs)))
    xs))

(defun %append (&rest parts)
  (let* ((head (cons nil nil)) (tail head))
    (loop while (cdr parts) do
      (progn
        (loop for x in (car parts) do
          (setf tail (%write-cdr tail (list x))))
        (setf parts (cdr parts))))
    (%write-cdr tail (car parts))
    (cdr head)))

(defun %string< (left right &key (start1 0) end1 (start2 0) end2)
  (let* ((a (string left)) (b (string right))
         (stop1 (or end1 (length a))) (stop2 (or end2 (length b))))
    (%size (- (length a) (%size stop1)))
    (%size (- (length b) (%size stop2)))
    (%size (- stop1 (%size start1)))
    (%size (- stop2 (%size start2)))
    (loop while (not (eq start1 stop1)) do
      (progn
        (when (eq start2 stop2) (return-from %string< nil))
        (let ((x (char-code (char a start1))) (y (char-code (char b start2))))
          (unless (eq x y)
            (return-from %string< (if (typep (- y x) '(integer 1 1114111)) start1))))
        (setf start1 (+ start1 1))
        (setf start2 (+ start2 1))))
    (unless (eq start2 stop2) start1)))

(defun %limit (i n)
  (if (typep (- i n) '(integer 1 4294967293)) n i))

(defun %stable-sort (seq predicate &key key)
  ;; Both the left-biased merge and the forward radix scatter are stable.
  (%sort seq predicate :key key))

(defun %radix-pass (src dst n counts shift mask)
  (dotimes (i 256) (setf (svref counts i) 0))
  (dotimes (i n)
    (let ((digit (logand (ash (svref src i) shift) 255)))
      (setf (svref counts digit) (+ (svref counts digit) 1))))
  ;; Order the buckets once per pass. Flipping the high bit of the
  ;; sign-extended last byte puts negatives first. Complementing the
  ;; order of every byte gives descending order without reversing ties.
  (let ((start 0))
    (dotimes (i 256)
      (let* ((digit (logxor i mask)) (size (svref counts digit)))
        (setf (svref counts digit) start)
        (setf start (+ start size)))))
  (dotimes (i n)
    (let* ((x (svref src i)) (digit (logand (ash x shift) 255))
           (at (svref counts digit)))
      (setf (svref dst at) x)
      (setf (svref counts digit) (+ at 1)))))

(defun %radix-sort (seq n descending)
  ;; Validate the entire input before writing to SEQ. A non-fixnum
  ;; leaves the original sequence intact for the comparison sort.
  (let ((first (svref seq 0)) (varying 0))
    (dotimes (i n)
      (let ((x (svref seq i)))
        (unless (typep x 'fixnum) (return-from %radix-sort nil))
        (setf varying (logior varying (logxor first x)))))
    ;; Only bytes that vary can affect the ordering. Scatter from
    ;; least to most significant, alternating SEQ with one work vector.
    (unless (eq varying 0)
      (let ((src seq) (dst (make-array n)) (counts (make-array 256))
            (order (if descending 255 0)) (shift 0))
        (dotimes (pass 8)
          (unless (eq (logand (ash varying shift) 255) 0)
            (%radix-pass src dst n counts shift
                         (if (eq pass 7) (logxor order 128) order))
            (let ((tmp src)) (setf src dst) (setf dst tmp)))
          (setf shift (- shift 8)))
        (unless (eq src seq)
          (dotimes (i n) (setf (svref seq i) (svref src i))))))
    seq))

(defun %sort (seq predicate &key key)
  (let ((n (length seq)))
    ;; Amortize the 256 bucket starts over a sufficiently long vector.
    (when (and (null key) (simple-vector-p seq) (>= n 1024)
               (or (eq predicate #'<) (eq predicate #'>))
               (%radix-sort seq n (eq predicate #'>)))
      (return-from %sort seq))
    (%merge-sort seq n predicate key)))

;;; Merge adjacent runs into alternating scratch vectors. Read active
;;; elements once and leave any slots beyond the fill pointer untouched.
;;; SRC and DST are always fresh simple vectors, so SVREF needs no
;;; generic array dispatch.
(defun %merge-sort (seq n predicate key)
  (let ((width 1) (src (%join :general nil (list seq))) (dst (make-array n)))
    (loop while (not (eq (%limit width n) n)) do
      (let ((i 0))
        (loop while (not (eq i n)) do
          (let* ((left i) (mid (%limit (+ i width) n)) (right mid)
                 (end (%limit (+ mid width) n)))
            (loop while (not (eq i end)) do
              (progn
                (if (or (eq left mid)
                        (and (not (eq right end))
                             (let ((a (svref src right)) (b (svref src left)))
                               (funcall predicate (if key (funcall key a) a)
                                                  (if key (funcall key b) b)))))
                    (progn (setf (svref dst i) (svref src right)) (setf right (+ right 1)))
                    (progn (setf (svref dst i) (svref src left)) (setf left (+ left 1))))
                (setf i (+ i 1))))))
        (let ((tmp src)) (setf src dst) (setf dst tmp))
        (setf width (+ width width))))
    (if (listp seq) (%finish :list src n)
        (dotimes (i n seq) (setf (aref seq i) (svref src i))))))

;; Adapted from Evergreen lib/boot.lisp. Stop at the end even for a
;; large index. Calls through function objects use the same list walk.
(defun %nthcdr (n cells)
  (unless (typep n '(integer 0 4611686018427387903))
    (error 'type-error :datum n :expected-type '(integer 0)))
  (loop while (and cells (not (eq n 0))) do
    (progn (setf cells (cdr cells)) (setf n (- n 1))))
  cells)

(defun %nth (n cells) (car (%nthcdr n cells)))
(defun %rest (cells) (cdr cells))
(defun %first (cells) (first cells))
(defun %second (cells) (second cells))
(defun %third (cells) (third cells))
(defun %fourth (cells) (fourth cells))
(defun %fifth (cells) (fifth cells))
(defun %sixth (cells) (sixth cells))
(defun %seventh (cells) (seventh cells))
(defun %eighth (cells) (eighth cells))
(defun %ninth (cells) (ninth cells))
(defun %tenth (cells) (tenth cells))

;;; As in Evergreen's SEARCH fallback, advance a list cursor once per
;;; candidate. Keep vectors in place and scan both inputs without slicing.
(defun %prefix-match (pattern p text i count key test negate)
  (let ((p-list (listp pattern)) (t-list (listp text)))
    (dotimes (k count)
      (let* ((a (if p-list (car pattern) (aref pattern (+ p k))))
             (b (if t-list (car text) (aref text (+ i k))))
             (hit (funcall test (if key (funcall key a) a)
                                (if key (funcall key b) b))))
        (when (if negate hit (not hit)) (return-from %prefix-match nil))
        (when p-list (setf pattern (cdr pattern)))
        (when t-list (setf text (cdr text)))))
    t))

(defun %search-simple-strings (pattern start text low high width backwards)
  ;; LOW and HIGH are inclusive candidate starts. Only default EQL
  ;; permits skipping candidates or changing the comparison order.
  (let ((first (schar pattern start))
        (index (if backwards high low))
        (step (if backwards -1 1)))
    (dotimes (i (1+ (- high low)))
      (when (and (eq first (schar text index))
                 (loop for k from 1 below width
                       always (eq (schar pattern (+ start k))
                                  (schar text (+ index k)))))
        (return-from %search-simple-strings index))
      (incf index step))))

(defun %search (pattern text &key key (test #'eql supplied) (test-not nil negate)
                              (start1 0) end1 (start2 0) end2 from-end)
  (%require (not (and supplied negate)))
  (let* ((n (length pattern)) (m (length text))
         (end-p (if end1 (%size end1) n)) (end-t (if end2 (%size end2) m))
         (width (%size (- end-p (%size start1))))
         (available (%size (- end-t (%size start2))))
         (cells (listp text)) (found nil))
    (%size (- n end-p))
    (%size (- m end-t))
    (when (eq width 0) (return-from %search (if from-end end-t start2)))
    (when (typep (- width available) '(integer 1 4294967293))
      (return-from %search nil))
    (when (and (not supplied) (not negate) (not key)
               (simple-string-p pattern) (simple-string-p text))
      (return-from %search
        (%search-simple-strings pattern start1 text start2 (- end-t width) width from-end)))
    (when (listp pattern) (setf pattern (nthcdr start1 pattern)))
    (when cells (setf text (nthcdr start2 text)))
    (dotimes (offset (+ 1 (- available width)))
      (let ((index (+ start2 offset)))
        (when (%prefix-match pattern start1 text index width key
                             (if negate test-not test) negate)
          (if from-end (setf found index) (return-from %search index)))
        (when cells (setf text (cdr text)))))
    found))

;;; Evergreen lib/boot.lisp composed list accessors.
(defun %caar (x) (car (car x)))
(defun %cadr (x) (car (cdr x)))
(defun %cdar (x) (cdr (car x)))
(defun %cddr (x) (cdr (cdr x)))
(defun %caaar (x) (car (caar x)))
(defun %caadr (x) (car (cadr x)))
(defun %cadar (x) (car (cdar x)))
(defun %caddr (x) (car (cddr x)))
(defun %cdaar (x) (cdr (caar x)))
(defun %cdadr (x) (cdr (cadr x)))
(defun %cddar (x) (cdr (cdar x)))
(defun %cdddr (x) (cdr (cddr x)))
(defun %caaaar (x) (car (caaar x)))
(defun %caaadr (x) (car (caadr x)))
(defun %caadar (x) (car (cadar x)))
(defun %caaddr (x) (car (caddr x)))
(defun %cadaar (x) (car (cdaar x)))
(defun %cadadr (x) (car (cdadr x)))
(defun %caddar (x) (car (cddar x)))
(defun %cadddr (x) (car (cdddr x)))
(defun %cdaaar (x) (cdr (caaar x)))
(defun %cdaadr (x) (cdr (caadr x)))
(defun %cdadar (x) (cdr (cadar x)))
(defun %cdaddr (x) (cdr (caddr x)))
(defun %cddaar (x) (cdr (cdaar x)))
(defun %cddadr (x) (cdr (cdadr x)))
(defun %cdddar (x) (cdr (cddar x)))
(defun %cddddr (x) (cdr (cdddr x)))

(defun %nreconc (seq result)
  (loop while seq do
    (let ((next (cdr seq)))
      (setf (cdr seq) result result seq seq next)))
  result)

(defun %nreverse (seq)
  (if (listp seq)
      (%nreconc seq nil)
      ;; Evergreen lib/boot.lisp swaps vector elements inside the active prefix.
      (let ((i 0) (j (- (length seq) 1)))
        (loop while (typep (- j i) '(integer 1 4611686018427387903)) do
          (let ((tmp (aref seq i)))
            (setf (aref seq i) (aref seq j) (aref seq j) tmp))
          (incf i)
          (decf j))
        seq)))

(defun %assoc (item alist &key key (test #'eql supplied) (test-not nil negate))
  (%require (not (and supplied negate)))
  (dolist (pair alist)
    (when pair
      (let ((value (if key (funcall key (car pair)) (car pair))))
        (when (if negate (not (funcall test-not item value)) (funcall test item value))
          (return-from %assoc pair)))))
  nil)

(defun %mapcar (fn first &rest more)
  (%map-lists t fn first more))

(defun %mapc (fn first &rest more)
  (%map-lists nil fn first more)
  first)

(defun %elt-cell (seq index)
  ;; Only traverse a list as far as INDEX. Vectors use the active length.
  (if (listp seq)
      (let ((cell (%nthcdr index seq)))
        (when (consp cell) (return-from %elt-cell cell)))
      (when (and (typep index '(integer 0 4294967293)) (< index (length seq)))
        (return-from %elt-cell nil)))
  (error 'type-error :datum index :expected-type (list 'integer 0 (list (length seq)))))

(defun %elt (seq index)
  (let ((cell (%elt-cell seq index)))
    (if cell (car cell) (aref seq index))))

(defun %set-elt (seq index value)
  (let ((cell (%elt-cell seq index)))
    (if cell (setf (car cell) value) (setf (aref seq index) value))))

(defun %reverse (seq)
  (if (listp seq)
      (let ((result nil))
        (dolist (x seq) (push x result))
        result)
      (let* ((n (length seq))
             (kind (%vector-kind seq))
             (out (%allocate kind nil n)))
        (dotimes (i n out) (setf (aref out i) (aref seq (- (- n 1) i)))))))

(defun %span (seq start end)
  (let* ((n (length seq)) (stop (or end n)))
    ;; In-range indices make both differences representable. Keep the
    ;; original checks on a miss so errors report the same operand.
    (when (and (typep n '(integer 0 4294967293))
               (typep start '(integer 0 4294967293))
               (typep stop '(integer 0 4294967293))
               (<= start stop) (<= stop n))
      (return-from %span (- stop start)))
    (when end (%size end))
    (%size (- n stop))
    (%size (- stop (%size start)))))

(defun %replace-long-vector (dest to source from n)
  ;; Each primitive call handles overlap within its own block. Walk
  ;; backwards when a write could overwrite the next block's input.
  (let ((backwards (and (eq dest source) (> to from)))
        (left n))
    (loop while (plusp left) do
      (let* ((count (min 4096 left))
             (offset (if backwards (- left count) (- n left))))
        (unless (or (egcl-prim:copy-characters dest (+ to offset) source (+ from offset) count)
                    (egcl-prim:copy-octets dest (+ to offset) source (+ from offset) count))
          ;; Flat vectors cannot change size. A failed first probe leaves
          ;; both sequences untouched for the general path.
          (return-from %replace-long-vector nil))
        (decf left count)))
    dest))

(defun %replace (dest source &key (start1 0) end1 (start2 0) end2)
  (let ((n (%limit (%span dest start1 end1) (%span source start2 end2))))
    (when (and (>= n 8)
               (if (<= n 4096)
                   (or (egcl-prim:copy-characters dest start1 source start2 n)
                       (egcl-prim:copy-octets dest start1 source start2 n))
                   (%replace-long-vector dest start1 source start2 n)))
      (return-from %replace dest))
    (let* ((src (if (listp source) (%nthcdr start2 source)))
           (dst (if (listp dest) (%nthcdr start1 dest)))
           ;; Preserve overlap, including shared list tails.
           (snapshot (if (or (eq dest source) (and src dst)) (make-array n))))
      (when snapshot
        (dotimes (i n)
          (setf (aref snapshot i) (if src (car src) (aref source (+ start2 i))))
          (when src (setf src (cdr src)))))
      (dotimes (i n)
        (let ((x (cond (snapshot (aref snapshot i)) (src (car src))
                       (t (aref source (+ start2 i))))))
          (if dst (setf (car dst) x dst (cdr dst)) (setf (aref dest (+ start1 i)) x))
          (when src (setf src (cdr src)))))
      dest)))

(defun %subseq (seq start &optional end)
  (let ((copy (egcl-prim:try-string-slice :slice seq start end)))
    (when copy (return-from %subseq copy)))
  ;; The destination is fresh and the source range is already checked.
  ;; No overlap snapshot, keyword parsing or second length scan is needed.
  (let ((n (%span seq start end)))
    (when (listp seq)
      (let ((src (%nthcdr start seq)) (result nil))
        (dotimes (i n)
          (push (car src) result)
          (setf src (cdr src)))
        (return-from %subseq (%nreconc result nil))))
    (let* ((kind (%vector-kind seq)) (out (%allocate kind nil n)))
      (unless (cond ((> n 4096) (%replace-long-vector out 0 seq start n))
                    ((member kind '(:string :base-string)) (egcl-prim:copy-characters out 0 seq start n))
                    ((eq kind :octets) (egcl-prim:copy-octets out 0 seq start n)))
        (dotimes (i n)
          (setf (aref out i) (aref seq (+ start i)))))
      out)))

(defun %copy-seq (seq)
  (%subseq seq 0))

(defun %splice-tail (first more)
  ;; Like Evergreen LIST*, allocate only the prefix. The final argument
  ;; may be an arbitrary object and is always shared with the caller.
  (if more
      (let ((prefix (list first)))
        (loop while (cdr more) do
          (progn (push (car more) prefix) (setf more (cdr more))))
        (%nreconc prefix (car more)))
      first))

(defun %list* (first &rest more)
  (%splice-tail first more))

;;; Only first-class APPLY needs a body. Direct calls spread into packets.
(defun %apply (fn first &rest more)
  (apply fn (%splice-tail first more)))

;;; As in Evergreen, only walk non-final arguments. The last one may
;;; be an atom, a shared tail or even a circular list.
(defun %nconc (&rest parts) (%nconc-parts parts))

(defun %nconc-parts (parts)
  (let ((head nil) (tail nil))
    (loop while (cdr parts) do
      (let ((part (car parts)))
        (when part
          (let ((last (%last part)))
            (if tail (%write-cdr tail part) (setf head part))
            (setf tail last)))
        (setf parts (cdr parts))))
    (if tail (progn (%write-cdr tail (car parts)) head) (car parts))))

;;; Adapted from Evergreen lib/boot.lisp. Reuse the target bounds and
;;; snapshot machinery for specialized vectors and list traversal.
(defun %substitute (new old seq &key key (test #'eql supplied) (test-not nil negate)
                                    (start 0) end count from-end)
  (%require (not (and supplied negate)))
  (%filter seq start end from-end count
           (lambda (x)
             (let ((value (if key (funcall key x) x)))
               (if negate (not (funcall test-not old value)) (funcall test old value))))
           new))

;;; Adapt Evergreen's whole-list path. Keep the original spine intact
;;; while predicates run, and share the bounded scan with SUBSTITUTE.
(defun %substitute-if (new pred seq &key key (start 0) end count from-end)
  (if (and (listp seq) (eq start 0) (not end) (not count) (not from-end))
      (let ((result nil))
        (dolist (x seq (nreverse result))
          (push (if (funcall pred (if key (funcall key x) x)) new x) result)))
      (%filter seq start end from-end count
               (lambda (x) (funcall pred (if key (funcall key x) x)))
               new)))

(defun %substitute-if-not (new pred seq &rest keys)
  (apply #'%substitute-if new (lambda (x) (not (funcall pred x))) seq keys))

(defun %acons (key datum alist) (cons (cons key datum) alist))

(defun %pairlis (keys data &optional alist)
  (dolist (key keys)
    (%require (consp data))
    (setf alist (%acons key (car data) alist) data (cdr data)))
  (%require (null data))
  alist)

(defun %copy-tree (tree)
  (let* ((head (list nil)) (tail head))
    (loop while (consp tree) do
      (setf tail (%write-cdr tail (list (%copy-tree (car tree)))) tree (cdr tree)))
    (%write-cdr tail tree)
    (cdr head)))

(defun %make-list (n &key initial-element)
  (let ((out nil))
    (dotimes (i (%size n) out) (push initial-element out))))

(defun %butlast (xs &optional (n 1))
  (%require (and (listp xs) (typep n '(integer 0 *))))
  (when (typep n 'bignum) (return-from %butlast nil))
  (let ((lead xs) (result nil))
    (loop while (not (eq n 0)) do
      (progn (unless (consp lead) (return-from %butlast nil))
             (setf lead (cdr lead) n (- n 1))))
    (loop while (consp lead) do
      (progn (push (car xs) result) (setf xs (cdr xs) lead (cdr lead))))
    (nreverse result)))

(defun %member-if (predicate xs &key key)
  (loop while xs do
    (let ((x (car xs)))
      (when (funcall predicate (if key (funcall key x) x)) (return-from %member-if xs))
      (setf xs (cdr xs))))
  nil)

;;; Evergreen lib/boot.lisp
(defun %constantly (value)
  (lambda (&rest args) (declare (ignore args)) value))

(defun %reduce (fn seq &key key from-end (start 0) end (initial-value nil supplied))
  (let* ((n (%span seq start end)) (cells (listp seq))
         (cursor (if cells (nthcdr start seq)))
         (index (if from-end (+ start n) start))
         (result initial-value))
    (when (and cells from-end)
      (let ((back nil))
        (dotimes (i n) (push (car cursor) back) (setf cursor (cdr cursor)))
        (setf cursor back)))
    (dotimes (i n)
      (when from-end (decf index))
      (let* ((item (if cells (car cursor) (aref seq index)))
             (value (if key (funcall key item) item)))
        (setf result (cond ((not supplied) value)
                           (from-end (funcall fn value result))
                           (t (funcall fn result value)))
              supplied t))
      (when cells (setf cursor (cdr cursor)))
      (unless from-end (incf index)))
    (if supplied result (funcall fn))))

(defun %char= (first &rest chars)
  (%require (characterp first))
  (dolist (ch chars t)
    (%require (characterp ch))
    (unless (eq first ch) (return-from %char= nil))))

(defun %string= (left right &key (start1 0) end1 (start2 0) end2)
  (let* ((a (string left)) (b (string right)) (n (%span a start1 end1)))
    (unless (eq n (%span b start2 end2)) (return-from %string= nil))
    ;; Both spans are validated, including on an early mismatch.
    ;; The primitive bounds non-polling work to 4096 characters.
    ;; Resume at the first unchecked character for views or mixed widths.
    (loop
      (let* ((count (if (< n 4096) n 4096))
             (result (egcl-prim:equal-characters a start1 b start2 count)))
        (unless result (return))
        (unless (eq result 1) (return-from %string= nil))
        (when (eq n count) (return-from %string= t))
        (incf start1 count)
        (incf start2 count)
        (decf n count)))
    (dotimes (i n t)
      (unless (eq (char a (+ start1 i)) (char b (+ start2 i)))
        (return-from %string= nil)))))

;;; Keep the case and sequence rules in sync with %EQUALP-HASH.
(defun %equalp (a b)
  (cond ((eql a b) t)
        ;; Numbers by =, so 1 and 1.0 are EQUALP (CLHS EQUALP).
        ((numberp a) (and (numberp b) (= a b)))
        ((characterp a) (and (characterp b) (eq (char-upcase a) (char-upcase b))))
        ((consp a) (and (consp b) (%equalp (car a) (car b)) (%equalp (cdr a) (cdr b))))
        ((hash-table-p a)
         (and (hash-table-p b)
              (eq (hash-table-test a) (hash-table-test b))
              (= (hash-table-count a) (hash-table-count b))
              (loop for key being the hash-keys of a using (hash-value value)
                    always (multiple-value-bind (other present) (gethash key b)
                             (and present (%equalp value other))))))
        ((%array-p a)
         (and (%array-p b) (%md-same-shape a b) (%equalp (%md-storage a) (%md-storage b))))
        ((and (vectorp a) (vectorp b) (eq (length a) (length b)))
         (let ((i (length a)))
           ;; Compare flat octets in bounded blocks. On a representation
           ;; miss resume the recursive walk at the first unchecked element.
           (when (>= i 32)
             (loop
               (let* ((n (min i 4096))
                      (result (egcl-prim:equal-octets a b (- i n) n)))
                 (unless result (return))
                 (unless (eq result 1) (return-from %equalp nil))
                 (decf i n)
                 (when (eq i 0) (return-from %equalp t)))))
           (loop while (not (eq i 0)) do
             (setf i (- i 1))
             (unless (%equalp (aref a i) (aref b i)) (return-from %equalp nil)))
           t))
        ((or (vectorp a) (symbolp a) (stringp a)) nil)
        ;; EQUALP compares pathnames as EQUAL does.
        ((equal a b) t)
        ;; Structures of one type with EQUALP slots. The MOP library reads
        ;; them; a unit without it has no structures to compare.
        (t (let ((parts (and (fboundp 'find-symbol)
                             (funcall 'find-symbol "STRUCTURE-PARTS" "EGCL-MOP"))))
             (when (and parts (fboundp parts))
               (let ((pa (funcall parts a)))
                 (and pa
                      (let ((pb (funcall parts b)))
                        (and pb (eq (car pa) (car pb)) (%equalp (cdr pa) (cdr pb)))))))))))

;; Adapted from Evergreen's boot.lisp. Share the bounds so trimming
;; both ends needs only one subsequence, even for a symbol designator.
(defun %trim-string (bag designator left right)
  (let* ((text (string designator)) (start 0) (end (length text)))
    (when left
      (loop while (and (< start end) (find (char text start) bag))
            do (incf start)))
    (when right
      (loop while (and (< start end) (find (char text (1- end)) bag))
            do (decf end)))
    (subseq text start end)))

(defun %string-trim (bag text) (%trim-string bag text t t))
(defun %string-left-trim (bag text) (%trim-string bag text t nil))
(defun %string-right-trim (bag text) (%trim-string bag text nil t))
