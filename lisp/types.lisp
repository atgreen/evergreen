;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SUBTYPEP over a small type algebra (CLHS 4.2.3, 12.1.6, 15.1.2).
;;;
;;; A type specifier is parsed into a union of terms; a term is a list of
;;; literals, each a primitive or (:NOT primitive). (SUBTYPEP A B) holds
;;; when every term of A AND (NOT B) is empty. Primitives:
;;;   (:NUM CLASS LOW HIGH)  CLASS is :INTEGER, :RATIO, :SINGLE or :DOUBLE;
;;;                          LOW and HIGH are NIL or (VALUE . EXCLUSIVE),
;;;                          VALUE an exact rational
;;;   (:COMPLEX MASK)        rational, single and double representations
;;;   (:CHAR MASK)           the character regions of %CHARACTER-TYPE-MASK
;;;   (:MEMBER . OBJECTS)
;;;   (:ARRAY ELEMENT DIMENSIONS SIMPLE) ELEMENT is an upgraded type or *,
;;;                          DIMENSIONS * or a list, SIMPLE T or NIL
;;;   (:CONS CAR CDR)        CAR and CDR are type specifiers
;;;   (:CLASS META)          instances of a class outside those domains
;;;   (:SATISFIES)           anything undecidable
;;; Different domains (numbers, complexes, characters, arrays, conses,
;;; other classes) are disjoint; a MEMBER set is tested object by object.

(defvar *ctype-unknown* nil)

(defun %ctype-union (&rest unions) (apply #'append unions))

(defun %ctype-prim (prim) (list (list prim)))

(defun %ctype-num (classes low high)
  (let ((out nil))
    (dolist (class classes (nreverse out))
      (push (list (list :num class low high)) out))))

;;; A bound of a numeric type specifier: * or a real, or (real) exclusive.
(defun %ctype-bound (bound)
  (cond ((or (eq bound '*) (null bound)) nil)
        ((realp bound) (cons (rational bound) nil))
        ((and (consp bound) (realp (car bound)) (null (cdr bound)))
         (cons (rational (car bound)) t))
        (t (setf *ctype-unknown* t) nil)))

(defun %ctype-float-classes (head)
  (case head
    ((single-float short-float) '(:single))
    ((double-float long-float) '(:double))
    (t '(:single :double))))

;;; The element type an array of TYPE stores, as UPGRADED-ARRAY-ELEMENT-TYPE.
(defun %ctype-upgrade (type)
  (setf type (%expand-type type))
  (when (and (consp type) (eq (car type) 'eql) (integerp (second type)))
    (setf type (list 'integer (second type) (second type))))
  (cond ((eq type '*) '*)
        ((null type) nil)
        ((member type '(single-float short-float)) 'single-float)
        ((member type '(double-float long-float)) 'double-float)
        ((member type '(base-char standard-char)) 'base-char)
        ((member type '(character extended-char)) 'character)
        ((%ctype-int-subtypep type 'bit) 'bit)
        ((%ctype-int-subtypep type '(unsigned-byte 7)) '(unsigned-byte 7))
        ((%ctype-int-subtypep type '(unsigned-byte 8)) '(unsigned-byte 8))
        ((%ctype-int-subtypep type '(unsigned-byte 15)) '(unsigned-byte 15))
        ((%ctype-int-subtypep type '(unsigned-byte 16)) '(unsigned-byte 16))
        ((%ctype-int-subtypep type '(signed-byte 8)) '(signed-byte 8))
        ((%ctype-int-subtypep type '(signed-byte 16)) '(signed-byte 16))
        ((%ctype-int-subtypep type '(unsigned-byte 31)) '(unsigned-byte 31))
        ((%ctype-int-subtypep type '(unsigned-byte 32)) '(unsigned-byte 32))
        ((%ctype-int-subtypep type '(signed-byte 32)) '(signed-byte 32))
        ((eq type 'fixnum) 'fixnum)
        ((%ctype-int-subtypep type '(unsigned-byte 62)) '(unsigned-byte 62))
        ((%ctype-int-subtypep type '(unsigned-byte 63)) '(unsigned-byte 63))
        ((%ctype-int-subtypep type '(unsigned-byte 64)) '(unsigned-byte 64))
        ((%ctype-int-subtypep type '(signed-byte 63)) 'fixnum)
        ((%ctype-int-subtypep type '(signed-byte 64)) '(signed-byte 64))
        (t t)))

(defun %ctype-int-subtypep (left right)
  ;; Integer-only questions for upgrading, without recursion into arrays.
  (multiple-value-bind (hit known) (%interval-subtypep left right)
    (and known hit)))

(defun %ctype-array (element dims simple)
  (%ctype-prim (list :array (%ctype-upgrade element)
                     (cond ((eq dims '*) '*)
                           ((integerp dims) (make-list dims :initial-element '*))
                           (t dims))
                     simple)))

(defun %ctype-string (element simple)
  (%ctype-array element '(*) simple))

(defun %complex-mask (part)
  (case (if (eq part '*) 'real (upgraded-complex-part-type part))
    ((nil) 0) (rational 1) (single-float 2) (double-float 4) (float 6) (real 7)))

;;; Parse SPEC into a union of terms.
(defun %ctype (spec)
  ;; A standard class object names its type: (FIND-CLASS 'INTEGER) is INTEGER.
  (when (and (%meta-p spec) (symbolp (%meta-name spec))
             (eq (symbol-package (%meta-name spec)) (find-package "COMMON-LISP")))
    (setf spec (%meta-name spec)))
  (setf spec (%expand-type spec))
  (let ((head (if (consp spec) (car spec) spec))
        (args (if (consp spec) (cdr spec) nil)))
    (case head
      ((t) (list nil))
      ((nil) nil)
      (and (let ((result (list nil)))
             (dolist (part args result)
               (setf result (%ctype-and result (%ctype part))))))
      (or (let ((result nil))
            (dolist (part args result)
              (setf result (%ctype-union result (%ctype part))))))
      (not (%ctype-not (%ctype (car args))))
      (member (if args (%ctype-prim (cons :member (copy-list args))) nil))
      (eql (%ctype-prim (list :member (car args))))
      (null (%ctype-prim (list :member nil)))
      (boolean (%ctype-prim (list :member nil t)))
      (satisfies (setf *ctype-unknown* t) (%ctype-prim (list :satisfies)))
      ((integer) (%ctype-num '(:integer) (%ctype-bound (car args)) (%ctype-bound (cadr args))))
      (fixnum (%ctype-num '(:integer) (cons most-negative-fixnum nil) (cons most-positive-fixnum nil)))
      (bignum (%ctype-and (%ctype 'integer) (%ctype-not (%ctype 'fixnum))))
      ((bit mod unsigned-byte signed-byte)
       (multiple-value-bind (low high none) (%integer-interval spec)
         (if none
             (progn (setf *ctype-unknown* t) (%ctype-prim (list :satisfies)))
             (%ctype-num '(:integer) (and low (cons low nil)) (and high (cons high nil))))))
      (ratio (%ctype-num '(:ratio) nil nil))
      (rational (%ctype-num '(:integer :ratio) (%ctype-bound (car args)) (%ctype-bound (cadr args))))
      ((float single-float double-float short-float long-float)
       (%ctype-num (%ctype-float-classes head) (%ctype-bound (car args)) (%ctype-bound (cadr args))))
      (real (%ctype-num '(:integer :ratio :single :double)
                        (%ctype-bound (car args)) (%ctype-bound (cadr args))))
      (complex (%ctype-prim (list :complex (%complex-mask (if args (car args) '*)))))
      (number (%ctype-union (%ctype-num '(:integer :ratio :single :double) nil nil)
                            (%ctype-prim (list :complex 7))))
      ((character base-char standard-char extended-char)
       (%ctype-prim (list :char (%character-type-mask head))))
      (cons (%ctype-prim (list :cons (if (or (null args) (eq (car args) '*)) t (car args))
                                    (if (or (null (cdr args)) (eq (cadr args) '*)) t (cadr args)))))
      (list (%ctype-union (%ctype-prim (list :cons t t)) (%ctype-prim (list :member nil))))
      (atom (%ctype-not (%ctype-prim (list :cons t t))))
      (symbol (%ctype-union (%ctype-prim (list :class (find-class 'symbol)))
                            (%ctype-prim (list :member nil))))
      (keyword (%ctype-prim (list :class (find-class 'symbol) :keyword)))
      (sequence (%ctype-union (%ctype 'list) (%ctype-array '* '(*) nil)))
      ((array simple-array)
       (%ctype-array (if args (car args) '*) (if (cdr args) (cadr args) '*) (eq head 'simple-array)))
      (vector (%ctype-array (if args (car args) '*) (list (if (cdr args) (cadr args) '*)) nil))
      (simple-vector (%ctype-array t (list (if args (car args) '*)) t))
      ;; Every EGCL function is compiled (#801).
      (compiled-function (%ctype 'function))
      ((base-string simple-base-string)
       (%ctype-array 'base-char (list (if args (car args) '*)) (eq head 'simple-base-string)))
      ((string simple-string)
       (let ((shape (list (if args (car args) '*)))
             (simple (eq head 'simple-string)))
         (%ctype-union (%ctype-array 'character shape simple)
                       (%ctype-array 'base-char shape simple)
                       (%ctype-array nil shape simple))))
      (bit-vector (%ctype-array 'bit (list (if args (car args) '*)) nil))
      (simple-bit-vector (%ctype-array 'bit (list (if args (car args) '*)) t))
      (otherwise
       (let ((class (and (symbolp spec) (find-class spec nil))))
         (cond ((%meta-p spec) (%ctype-prim (list :class spec)))
               (class (%ctype-prim (list :class class)))
               (t (setf *ctype-unknown* t) (%ctype-prim (list :satisfies)))))))))

;;; A term whose positive literals lie in two domains is empty: drop it
;;; while building, which keeps products of unions small.
(defun %term-conflict-p (term)
  (let ((domain nil))
    (dolist (literal term nil)
      (unless (or (eq (car literal) :not) (member (car literal) '(:member :satisfies)))
        (let ((d (%prim-domain literal)))
          (cond ((null domain) (setf domain d))
                ((not (eq d domain)) (return t))))))))

;;; Past this many terms SUBTYPEP answers NIL NIL instead of expanding.
(defconstant +ctype-term-limit+ 512)

(defun %ctype-and (a b)
  (let ((out nil) (count 0))
    (dolist (x a (nreverse out))
      (dolist (y b)
        (let ((term (append x y)))
          (unless (%term-conflict-p term)
            (when (> (incf count) +ctype-term-limit+)
              (setf *ctype-unknown* t)
              (return-from %ctype-and (%ctype-prim (list :satisfies))))
            (push term out)))))))

(defun %ctype-negate (literal)
  (if (and (consp literal) (eq (car literal) :not)) (second literal) (list :not literal)))

;;; NOT of a union: the product of the negated literals of every term.
(defun %ctype-not (union)
  (let ((result (list nil)))
    (dolist (term union result)
      (let ((options nil))
        (dolist (literal term) (push (list (%ctype-negate literal)) options))
        (setf result (%ctype-and result (nreverse options)))))))

;;; Interval arithmetic for one number class. An interval is (LOW HIGH).
(defun %bound< (a b)
  ;; Is lower bound A strictly below lower bound B? NIL is minus infinity.
  (cond ((null a) (not (null b)))
        ((null b) nil)
        ((< (car a) (car b)) t)
        ((> (car a) (car b)) nil)
        (t (and (not (cdr a)) (cdr b)))))

(defun %interval-empty-p (class low high)
  (when (eq class :integer)
    (setf low (and low (cons (if (cdr low) (1+ (floor (car low))) (ceiling (car low))) nil))
          high (and high (cons (if (cdr high) (1- (ceiling (car high))) (floor (car high))) nil))))
  (and low high
       (or (< (car high) (car low))
           (and (= (car high) (car low))
                (or (cdr low) (cdr high)
                    ;; A ratio interval of one point holds no ratio if the
                    ;; point is an integer.
                    (and (eq class :ratio) (integerp (car low))))))))

(defun %max-low (a b) (if (%bound< a b) b a))

(defun %min-high (a b)
  (cond ((null a) b) ((null b) a)
        ((< (car a) (car b)) a) ((> (car a) (car b)) b)
        ((cdr a) a) (t b)))

(defun %higher-bound-p (a b)
  ;; NIL is positive infinity. An inclusive endpoint extends farther.
  (and b (or (null a) (> (car a) (car b))
             (and (= (car a) (car b)) (cdr b) (not (cdr a))))))

;;; Integer bounds as inclusive integers, so (0) and 1 compare equal.
(defun %integer-low (low)
  (and low (cons (if (cdr low) (1+ (floor (car low))) (ceiling (car low))) nil)))

(defun %integer-high (high)
  (and high (cons (if (cdr high) (1- (ceiling (car high))) (floor (car high))) nil)))

;;; Is [LOW, HIGH] of CLASS covered by the union of COVERS, each (LOW HIGH)?
(defun %interval-covered-p (class low high covers)
  (when (eq class :integer)
    (setf low (%integer-low low) high (%integer-high high)
          covers (mapcar (lambda (c) (list (%integer-low (first c)) (%integer-high (second c)))) covers)))
  (loop
    (when (eq class :integer) (setf low (%integer-low low)))
    (when (%interval-empty-p class low high) (return t))
    ;; Find a cover that contains the current lower end.
    (let ((best nil))
      (dolist (c covers)
        (when (and (or (not (%bound< low (first c)))
                       ;; An excluded integer endpoint is no gap among ratios.
                       (and (eq class :ratio) low (first c)
                            (= (car low) (car (first c))) (integerp (car low))))
                   (not (%interval-empty-p class low (%min-high high (second c))))
                   (or (null best) (%higher-bound-p (second c) (second best))))
          ;; C reaches LOW: its lower bound is at or below LOW.
          (setf best c)))
      (unless best (return nil))
      (let ((top (second best)))
        (when (null top) (return t))
        ;; Continue just above TOP.
        (setf low (cons (car top) (not (cdr top))))))))

(defun %prim-domain (prim)
  (case (car prim)
    (:num :number) (:complex :complex) (:char :char) (:array :array) (:cons :cons)
    (:class :class) (:member :member) (t :unknown)))

(defun %prim-typep (object prim)
  (case (car prim)
    (:num (and (realp object)
               (eq (second prim)
                   (cond ((integerp object) :integer) ((rationalp object) :ratio)
                         ((typep object 'single-float) :single) (t :double)))
               (let ((x (rational object)) (low (third prim)) (high (fourth prim)))
                 (and (or (null low) (if (cdr low) (> x (car low)) (>= x (car low))))
                      (or (null high) (if (cdr high) (< x (car high)) (<= x (car high))))))))
    (:complex (and (complexp object)
                   (logbitp (cond ((rationalp (realpart object)) 0)
                                  ((typep (realpart object) 'single-float) 1)
                                  (t 2))
                            (second prim))))
    (:char (and (characterp object)
                (let ((mask (second prim)))
                  (cond ((standard-char-p object) (logbitp 0 mask))
                        ((< (char-code object) 256) (logbitp 1 mask))
                        (t (logbitp 2 mask))))))
    (:member (member object (cdr prim)))
    (:array (and (arrayp object)
                 (or (eq (second prim) '*)
                     (equal (second prim) (%ctype-upgrade (array-element-type object))))
                 (or (eq (third prim) '*)
                     (and (= (length (third prim)) (array-rank object))
                          (let ((ok t) (i 0))
                            (dolist (d (third prim) ok)
                              (unless (or (eq d '*) (eql d (array-dimension object i))) (setf ok nil))
                              (setf i (1+ i))))))
                 (or (not (fourth prim)) (typep object 'simple-array))))
    (:cons (and (consp object) (typep (car object) (second prim)) (typep (cdr object) (third prim))))
    (:class (if (eq (third prim) :keyword) (keywordp object) (typep object (second prim))))
    (t nil)))

;;; Array descriptor A is within B.
(defun %array-within-p (a b)
  (and (or (eq (second b) '*) (equal (second a) (second b)))
       (or (eq (third b) '*)
           (and (not (eq (third a) '*))
                (= (length (third a)) (length (third b)))
                (let ((ok t))
                  (loop for x in (third a) for y in (third b)
                        do (unless (or (eq y '*) (eql x y)) (setf ok nil)))
                  ok)))
       (or (not (fourth b)) (fourth a))))

;;; Two array descriptors can share an element.
(defun %arrays-meet-p (a b)
  (and (or (eq (second a) '*) (eq (second b) '*) (equal (second a) (second b)))
       (or (eq (third a) '*) (eq (third b) '*)
           (and (= (length (third a)) (length (third b)))
                (let ((ok t))
                  (loop for x in (third a) for y in (third b)
                        do (unless (or (eq x '*) (eq y '*) (eql x y)) (setf ok nil)))
                  ok)))))

(defun %array-intersection (a b)
  (when (%arrays-meet-p a b)
    (list :array (if (eq (second a) '*) (second b) (second a))
          (cond ((eq (third a) '*) (third b))
                ((eq (third b) '*) (third a))
                (t (mapcar (lambda (x y) (if (eq x '*) y x)) (third a) (third b))))
          (or (fourth a) (fourth b)))))

(defun %number-covers (class negatives)
  ;; A numeric MEMBER contributes singleton intervals, including both
  ;; signs of floating zero only when both EQL objects are excluded.
  (let ((covers nil) (positive-zero nil) (negative-zero nil))
    (dolist (n negatives)
      (cond ((and (eq (car n) :num) (eq (second n) class))
             (push (list (third n) (fourth n)) covers))
            ((eq (car n) :member)
             (dolist (value (cdr n))
               (when (%prim-typep value (list :num class nil nil))
                 (if (and (floatp value) (zerop value))
                     (if (minusp (float-sign value)) (setf negative-zero t) (setf positive-zero t))
                     (let ((point (cons (rational value) nil)))
                       (push (list point point) covers))))))))
    (when (and positive-zero negative-zero) (push '((0) (0)) covers))
    covers))

(defun %cons-covered-p (left right exclusions)
  ;; Subtract C x D from A x B by splitting the remaining product
  ;; into (A minus C) x B and (A intersect C) x (B minus D).
  (let ((budget +ctype-term-limit+))
    (labels ((covered (a b rest)
               (when (minusp (decf budget)) (return-from %cons-covered-p (values nil nil)))
               (multiple-value-bind (empty-a known-a) (%subtypep a nil)
                 (when (and known-a empty-a) (return-from covered (values t t)))
                 (multiple-value-bind (empty-b known-b) (%subtypep b nil)
                   (when (and known-b empty-b) (return-from covered (values t t)))
                   (unless rest (return-from covered (values nil (and known-a known-b))))))
               (let ((c (second (car rest))) (d (third (car rest))))
                 (multiple-value-bind (first known)
                     (covered (list 'and a (list 'not c)) b (cdr rest))
                   (when (and known (not first)) (return-from covered (values nil t)))
                   (multiple-value-bind (second certain)
                       (covered (list 'and a c) (list 'and b (list 'not d)) (cdr rest))
                     (cond ((and certain (not second)) (values nil t))
                           ((and known certain) (values t t))
                           (t (values nil nil))))))))
      (covered left right exclusions))))

;;; Is the conjunction TERM empty? Returns two values like SUBTYPEP.
(defun %term-empty-p (term)
  (let ((positives nil) (negatives nil))
    (dolist (literal term)
      (if (eq (car literal) :not) (push (second literal) negatives) (push literal positives)))
    (when (find :satisfies positives :key #'car) (return-from %term-empty-p (values nil nil)))
    ;; A finite set: test each object against every literal.
    (let ((members (find :member positives :key #'car)))
      (when members
        (dolist (object (cdr members) (return-from %term-empty-p (values t t)))
          (when (and (dolist (p positives t) (unless (%prim-typep object p) (return nil)))
                     (dolist (n negatives t)
                       (when (eq (car n) :satisfies) (return-from %term-empty-p (values nil nil)))
                       (when (%prim-typep object n) (return nil))))
            (return-from %term-empty-p (values nil t))))))
    (when (null positives)
      ;; Everything but the negatives: empty only if one negative is T.
      (return-from %term-empty-p (values nil (not (find :satisfies negatives :key #'car)))))
    (let ((domain (%prim-domain (car positives))))
      (dolist (p (cdr positives))
        (unless (eq (%prim-domain p) domain) (return-from %term-empty-p (values t t))))
      (let ((relevant nil))
        (dolist (n negatives)
          (cond ((eq (car n) :satisfies) (return-from %term-empty-p (values nil nil)))
                ((eq (%prim-domain n) domain) (push n relevant))))
        (ecase domain
          (:number
           (let ((class (second (car positives))) (low nil) (high nil))
             (dolist (p positives)
               (unless (eq (second p) class) (return-from %term-empty-p (values t t)))
               (setf low (%max-low low (third p)) high (%min-high high (fourth p))))
             (values (%interval-covered-p class low high (%number-covers class negatives)) t)))
          ((:complex :char)
           (let ((mask 7))
             (dolist (p positives) (setf mask (logand mask (second p))))
             (dolist (n relevant) (setf mask (logand mask (lognot (second n)))))
             (values (zerop mask) t)))
          (:array
           (let ((first (car positives)))
             (dolist (p (cdr positives))
               (setf first (%array-intersection first p))
               (unless first (return-from %term-empty-p (values t t))))
             (values (and (dolist (n relevant nil)
                            (when (%array-within-p first n) (return t)))
                          t)
                     t)))
          (:cons
           (let ((p (car positives)))
             (dolist (q (cdr positives))
               (setf p (list :cons (list 'and (second p) (second q)) (list 'and (third p) (third q)))))
             (%cons-covered-p (second p) (third p) relevant)))
          (:class
           ;; Any positive class can prove containment, even when two
           ;; unrelated classes may have a common subclass.
           (dolist (p positives)
             (dolist (n relevant)
               (when (and (or (null (third n)) (eq (third p) (third n)))
                          (%subclass-p (second p) (second n)))
                 (return-from %term-empty-p (values t t)))))
           (dolist (p positives (values nil nil))
             (when (every (lambda (q) (%subclass-p (second p) (second q))) positives)
               (return-from %term-empty-p (values nil t))))))))))


(defun %specified-complex-p (type)
  (and (consp type) (eq (car type) 'complex) (cdr type) (not (eq (cadr type) '*))))

;;; (SUBTYPEP LEFT RIGHT) through the algebra: two values, or NIL NIL NIL
;;; when a specifier is outside it.
(defun %ctype-subtypep (left right)
  ;; CLHS SUBTYPEP compares the original part types for inclusion,
  ;; or their upgraded representations for equivalence. Inclusion of
  ;; the upgraded types alone does not suffice for bounded float types.
  (when (and (%specified-complex-p left) (%specified-complex-p right))
    (if (= (%complex-mask (second left)) (%complex-mask (second right)))
        (return-from %ctype-subtypep (values t t))
        (return-from %ctype-subtypep (%subtypep (second left) (second right)))))
  (let ((*ctype-unknown* nil))
    (let ((terms (%ctype-and (%ctype left) (%ctype-not (%ctype right))))
          (certain t))
      (dolist (term terms (values t t))
        (multiple-value-bind (empty known) (%term-empty-p term)
          (unless known (setf certain nil))
          (unless empty (return-from %ctype-subtypep (values nil certain))))))))
