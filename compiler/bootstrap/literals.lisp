;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

;;; Stage zero only. Keep raw bit conversion behind the same four
;;; operations required from the target numeric runtime. In particular
;;; no arithmetic conversion may quiet a NaN or discard a zero sign.
#+sbcl
(progn
  (defun binary32-bits (number)
    (ldb (byte 32 0) (sb-kernel:single-float-bits number)))

  (defun binary64-bits (number)
    ;; Transport low then high as two fixnums, including negative NaNs.
    (let ((bits (sb-kernel:double-float-bits number)))
      (values (ldb (byte 32 0) bits) (ldb (byte 32 32) bits))))

  (defun signed-word (bits)
    (if (logbitp 31 bits) (- bits (ash 1 32)) bits))

  (defun binary32-value (bits)
    (sb-kernel:make-single-float (signed-word bits)))

  (defun binary64-value (low high)
    (sb-kernel:make-double-float (signed-word high) low)))

#+(or egcl egcl-host)
(progn
  (defun binary32-bits (number) (egcl-prim:single-bits number))
  (defun binary32-value (bits) (egcl-prim:bits-single bits))
  (defun binary64-bits (number)
    (values (egcl-prim:double-low number) (egcl-prim:double-high number)))
  (defun binary64-value (low high) (egcl-prim:words-double low high)))

(defun symbol-home (w symbol)
  (when (symbol-package symbol)
    (or (gethash symbol (world-symbols w))
        (gethash (symbol-package symbol) (world-names w))
        (error "Symbol ~S is outside this bootstrap world" symbol))))

;;; Literal arrays of rank other than one carry one of these element
;;; types, by position, and their elements in row-major order. In egcl
;;; they live in the vector library, which compiler code reaches through
;;; its helpers.
;; Codes 1..12 are also the native numeric vector kinds.
(defparameter *numeric-element-types*
  '(nil (signed-byte 8) (unsigned-byte 32) (signed-byte 32)
    (unsigned-byte 64) (signed-byte 64) single-float fixnum (unsigned-byte 62)
    (unsigned-byte 7) (unsigned-byte 15) (unsigned-byte 31) (unsigned-byte 63)))

(defun numeric-literal-code (x)
  #+egcl (egcl-prim:packed-vector-kind x)
  #-egcl (and (vectorp x) (position (array-element-type x) *numeric-element-types*
                                   :test #'equal :start 1)))

(defparameter *md-literal-element-types*
  (append '(t character bit double-float (unsigned-byte 8) (unsigned-byte 16) (signed-byte 16))
          (cdr *numeric-element-types*)))

(defun md-array-literal-p (x)
  (and (arrayp x) (not (vectorp x))))

(defun md-literal-total-size (x)
  #+egcl (funcall (egcl-prim::library-helper "%MD-TOTAL-SIZE") x)
  #-egcl (array-total-size x))

(defun md-literal-element (x i)
  #+egcl (funcall (egcl-prim::library-helper "%MD-ROW-MAJOR-AREF") x i)
  #-egcl (row-major-aref x i))

(defun md-literal-node (x visit)
  ;; (:MD-ARRAY (CODE . DIMENSIONS) ELEMENTS), ELEMENTS an edge to a
  ;; simple vector in row-major order.
  (let* ((type #+egcl (funcall (egcl-prim::library-helper "%ARRAY-ELEMENT-TYPE") x)
               #-egcl (array-element-type x))
         (code (position (if (eq type 'base-char) 'character type)
                         *md-literal-element-types* :test #'equal))
         (n (md-literal-total-size x))
         (elements (make-array n)))
    (unless code (error "Unsupported literal array element type ~S" type))
    (dotimes (i n) (setf (aref elements i) (md-literal-element x i)))
    (list :md-array (cons code (copy-list (array-dimensions x))) (funcall visit elements))))

(defun literal-key-kind (w key test)
  ;; Require one family with a strict, reproducible ordering per table.
  ;; Identity-based tables can contain distinct strings of equal content.
  ;; An uninterned symbol has no such order: two can share a name.
  (cond ((typep key '(signed-byte 63)) :integer)
        ((and (member test '(equal equalp)) (typep key 'simple-string)) :string)
        ((and (symbolp key) (symbol-package key)) :symbol)
        (t (error "Unsupported literal hash key ~S in an ~S table" key test))))

(defun literal-symbol< (w a b)
  ;; By home package name, then name. Keywords alone sort by name, as
  ;; tables of keyword keys always have.
  (let ((home-a (symbol-home w a)) (home-b (symbol-home w b)))
    (if (string= home-a home-b)
        (string< (symbol-name a) (symbol-name b))
        (string< home-a home-b))))

(defun literal-graph (w object &optional metadata)
  "Encode a target literal as a vector of nodes, rooted at index zero.
Edges are indices. Assign an index before traversing any children."
  (let ((ids (make-hash-table :test #'eq))
        (nodes (make-array 16 :adjustable t :fill-pointer 0)))
    (labels ((visit (x)
               (or (gethash x ids)
                   (let ((id (vector-push-extend nil nodes)))
                     (setf (gethash x ids) id)
                     (if (consp x)
                         (spine x id)
                         (setf (aref nodes id) (describe-node x)))
                     id)))
             (pair (head tail)
               (if metadata (cons head tail) (list :cons head tail)))
             (spine (cell index)
               ;; Preserve depth-first IDs. A car can itself reach the
               ;; tail, so check for an existing ID after visiting it.
               (loop
                 (let* ((head (visit (car cell))) (tail (cdr cell)))
                   (when (or (not (consp tail)) (gethash tail ids))
                     (setf (aref nodes index) (pair head (visit tail)))
                     (return))
                   (let ((next (vector-push-extend nil nodes)))
                     (setf (gethash tail ids) next
                           (aref nodes index) (pair head next)
                           cell tail index next)))))
             (describe-node (x)
               (when (md-array-literal-p x)
                 (return-from describe-node (md-literal-node x #'visit)))
               (typecase x
                 (symbol
                  (let ((home (symbol-home w x)))
                    ;; A FASL numbers each uninterned symbol once per file,
                    ;; so its identity spans top-level forms (CLHS 3.2.4.4).
                    (if (and (null home) (eq metadata :fasl))
                        (list :symbol nil (symbol-name x) x)
                        (list :symbol home (symbol-name x)))))
                 (package (list :package (or (gethash x (world-names w))
                                             (error "Unknown target package literal"))))
                 (integer (if metadata x (list :integer x)))
                 (ratio (list :ratio (numerator x) (denominator x)))
                 (character (list :character (char-code x)))
                 (single-float (list :binary32 (binary32-bits x)))
                 (double-float
                  (multiple-value-bind (low high) (binary64-bits x)
                    (list :binary64 low high)))
                 (complex (list :complex (visit (realpart x)) (visit (imagpart x))))
                 ;; Metadata encoding reads the string synchronously.
                 ;; Detached literal graphs still snapshot character codes.
                 (simple-string (if metadata (list :text x)
                                    (list :string (map 'vector #'char-code x))))
                 ;; A literal cannot be modified, so a string with a fill
                 ;; pointer, as WITH-OUTPUT-TO-STRING makes, is its text.
                 (string (let ((text (coerce x 'simple-string)))
                           (if metadata (list :text text)
                               (list :string (map 'vector #'char-code text)))))
                 (simple-bit-vector (list :bits (copy-seq x)))
                 ((vector (unsigned-byte 8))
                  ;; Host upgrades can erase the requested element type.
                  #+sbcl (unless metadata (error "Ambiguous host octet vector"))
                  (when (or (adjustable-array-p x) (array-has-fill-pointer-p x)
                            (array-displacement x))
                    (error "Unsupported octet vector layout"))
                  ;; The FASL writer consumes the bytes synchronously.
                  (list :octets (if (eq metadata :fasl) x (copy-seq x))))
                 ((or (vector (unsigned-byte 16)) (vector (signed-byte 16)))
                  (when (or (adjustable-array-p x) (array-has-fill-pointer-p x)
                            (array-displacement x))
                    (error "Unsupported 16-bit vector layout"))
                  (list (if (typep x '(vector (signed-byte 16))) :i16s :u16s)
                        (if (eq metadata :fasl) x (copy-seq x))))
                 ((satisfies numeric-literal-code)
                  (when (or (adjustable-array-p x) (array-has-fill-pointer-p x) (array-displacement x))
                    (error "Unsupported packed vector layout"))
                  (list :numeric (if (eq metadata :fasl) x (copy-seq x)) (numeric-literal-code x)))
                 (hash-table
                  #+sbcl (unless metadata (error "Host hash table in target source"))
                  ;; Assign graph IDs only after sorting, including IDs of
                  ;; values shared with the rest of the literal graph.
                  (let* ((n (hash-table-count x)) (keys (make-array n))
                         (edges (make-array (* 2 n))) (i 0)
                         (test (position (hash-table-test x) '(eq eql equal equalp)))
                         (kind nil)
                         (packed (and (eq metadata :fasl) (plusp n))))
                    (unless test (error "Unsupported literal hash test"))
                    (maphash (lambda (key value)
                               (let ((next (literal-key-kind w key (hash-table-test x))))
                                 (when (and kind (not (eq kind next)))
                                   (error "Mixed literal hash key types"))
                                 (setf kind next))
                               (unless (and (typep key '(unsigned-byte 16))
                                            (typep value '(unsigned-byte 16)))
                                 (setf packed nil))
                               (setf (aref keys i) key)
                               (incf i)) x)
                    (setf keys (case kind
                                 (:symbol (sort keys (lambda (a b) (literal-symbol< w a b))))
                                 (:string (sort keys #'string<))
                                 (t (sort keys #'<))))
                    (dotimes (j n)
                      (let* ((key (aref keys j)) (value (gethash key x)))
                        (setf (aref edges (* 2 j)) (if packed key (visit key))
                              (aref edges (1+ (* 2 j))) (if packed value (visit value)))))
                    (list (if packed :table16 :table) test edges)))
                 (simple-vector
                  ;; Walk fixed records in wire order without a MAP callback
                  ;; for each edge. VISIT already registered the parent.
                  (let* ((n (length x)) (edges (make-array n)))
                    (dotimes (i n) (setf (aref edges i) (visit (aref x i))))
                    (list :vector edges)))
                 (t (let ((cell (pathname-literal w x)))
                      (unless cell (error "Unsupported bootstrap literal type ~S" (type-of x)))
                      (list :pathname (map 'vector #'char-code (car cell))))))))
      (visit object)
      (coerce nodes 'simple-vector))))

(defun validate-expansion (world form)
  (unless (plain-expansion-p world form) (literal-graph world form))
  nil)

(defun plain-expansion-p (world form)
  ;; Expansion needs the literal checks, but no wire IDs or snapshot.
  ;; Scanning a long flat literal needs constant stack space. Limit
  ;; nesting separately so a CAR cycle cannot consume the stack. Both
  ;; limits switch the whole walk to identity tracking, including any
  ;; shared branches or cycles back into the unchecked prefix.
  (let ((remaining 32768) (seen nil))
    (labels ((walk (x depth)
               (loop
                 (cond ((consp x)
                        (cond (seen
                               (when (gethash x seen) (return t))
                               (setf (gethash x seen) t))
                              ((or (zerop remaining) (zerop depth))
                               (setq seen (make-hash-table :test #'eq))
                               (setf (gethash x seen) t))
                              (t (decf remaining)))
                        (unless (walk (car x) (1- depth)) (return nil))
                        (setf x (cdr x)))
                       ((symbolp x)
                        ;; Validation needs membership, not the wire spelling.
                        ;; Check the package first. Shared host syntax can
                        ;; also be admitted one symbol at a time.
                        (let ((pkg (symbol-package x)))
                          (when (and pkg (not (gethash pkg (world-names world))))
                            (symbol-home world x)))
                        (return t))
                       (t (return (or (integerp x) (characterp x)
                                      (typep x 'simple-string))))))))
      (walk form 128))))

(defun materialize-keyword (w name)
  ;; A previous action may have uninterned the registered symbol. A
  ;; detached keyword or an imported symbol needs fresh resolution.
  (let ((known (gethash name (world-keywords w))))
    (if (and known (eq (symbol-package known) (world-keyword-package w)))
        known
        (target-symbol w "KEYWORD" name t))))

(defun materialize-symbol (w node consume)
  (let ((kind (car node)) (a (second node)) (b (third node)))
    (ecase kind
      (:keyword
       ;; The file dictionary spans actions. Keep the name
       ;; for re-resolution after any KEYWORD package edit.
       #+egcl
       (if (and consume b (world-resident w)
                (egcl-prim::library-helper "%ORIGINAL-KEYWORDS-P"
                                           (world-keyword-package w)))
           (or (cdr b) (setf (cdr b) (materialize-keyword w a)))
           (materialize-keyword w a))
       #-egcl (materialize-keyword w a))
      (:symbol
       (cond
         ((null a)
          ;; An uninterned dictionary entry is one symbol for the whole
          ;; file. A copying materialization still makes a fresh one.
          (cond ((symbolp b) (if consume b (make-symbol (symbol-name b))))
                (consume (setf (third node) (make-symbol b)))
                (t (make-symbol b))))
         #+egcl
         ((symbolp b)
          ;; A resident action resolved this dictionary entry.
          ;; Reuse only while the symbol is still present by
          ;; virtue of its home in the very same package
          ;; TARGET-SYMBOL would search. An inherited symbol,
          ;; import or detached name requires full lookup.
          (let ((home (symbol-package b)))
            (if (and home (eq home (gethash a (world-packages w))))
                b
                (target-symbol w a (symbol-name b) :literal))))
         (t
          (let ((symbol (target-symbol w a b :literal)))
            #+egcl
            (when (and consume (world-resident w))
              ;; The symbol itself preserves the spelling,
              ;; including when the resolved symbol is NIL.
              (setf (third node) symbol))
            symbol)))))))

(defun materialize-pattern (w objects plan)
  ;; FASL-PATTERN classified every record while building the mask.
  ;; Only symbol references need package effects. Preserve their order.
  (dolist (i (aref plan 0))
    ;; A reference to an uninterned dictionary entry is that symbol.
    (unless (symbolp (aref objects i))
      (setf (aref objects i) (materialize-symbol w (aref objects i) t))))
  (dolist (i (aref plan 1))
    (setf (aref objects i) (second (aref objects i))))
  ;; Allocate every shell before resolving edges, including back edges.
  ;; The per-action vector is private, but its index records are shared.
  (dolist (entry (aref plan 2))
    (setf (aref objects (car entry)) (make-array (length (cdr entry)))))
  (dolist (i (aref plan 3))
    (let ((indices (aref objects i)))
      (setf (aref objects i) (cons (car indices) (cdr indices)))))
  (dolist (i (aref plan 3))
    (let ((pair (aref objects i)))
      (setf (car pair) (aref objects (car pair))
            (cdr pair) (aref objects (cdr pair)))))
  (dolist (entry (aref plan 2))
    (let ((v (aref objects (car entry))) (indices (cdr entry)))
      (dotimes (j (length v))
        (setf (aref v j) (aref objects (aref indices j))))))
  (aref objects 0))

(defun materialize-literal (w nodes &optional consume plan)
  "Rebuild a trusted graph. CONSUME transfers the EMG1 node vector
and, unless PLAN supplies the edges, its index shells."
  (when plan (return-from materialize-literal (materialize-pattern w nodes plan)))
  (let ((objects (if consume nodes (copy-seq nodes)))
        (complexes nil) (tables nil) (arrays nil))
    ;; Decoded strings, bit vectors and simple vectors need no descriptor.
    ;; Only the last kind carries unresolved edges. Octets keep their tag
    ;; for packed Core validation. The encoder still uses tagged records.
    ;; Integers are already final. Each pair or vector is its own shell
    ;; with indices in its fields until the final pass. Shared symbol
    ;; descriptions must remain resolvable after package edits.
    (dotimes (i (length objects))
      (let ((node (aref objects i)))
        (cond
          ((integerp node))
          ((symbolp node)
           (unless consume (setf (aref objects i) (make-symbol (symbol-name node)))))
          ((not (consp node))
           (unless consume (setf (aref objects i) (copy-seq node))))
          ((integerp (car node))
           (unless consume
             (setf (aref objects i) (cons (car node) (cdr node)))))
          ((or (eq (car node) :keyword) (eq (car node) :symbol))
           (setf (aref objects i) (materialize-symbol w node consume)))
          (t
           (destructuring-bind (kind a &optional b) node
             (setf (aref objects i)
                   (ecase kind
                     (:package (lookup-package w a))
                     (:cons (cons a b))
                     (:vector (if consume a (copy-seq a)))
                     (:integer a)
                     (:ratio (/ a b))
                     (:character (code-char a))
                     (:binary32 (binary32-value a))
                     (:binary64 (binary64-value a b))
                     (:pathname (read-physical-path w (map 'string #'code-char a)))
                     (:string (map 'string #'code-char a))
                     (:text (if consume a (copy-seq a)))
                     (:bits (if consume a (copy-seq a)))
                     ((:octets :u16s :i16s :numeric) (if consume a (copy-seq a)))
                     (:table (push (cons i b) tables)
                             (make-hash-table :test (nth a '(eq eql equal equalp))
                                              :size (ash (length b) -1)))
                     (:md-array
                      ;; Fill once every simple vector holds objects.
                      (push (cons i b) arrays)
                      (funcall 'make-array (cdr a)
                               :element-type (nth (car a) *md-literal-element-types*)))
                     (:complex (push i complexes) node))))))))
    ;; Resolve numeric components before filling any container.
    (dolist (i complexes)
      (let ((node (aref objects i)))
        (setf (aref objects i) (complex (aref objects (second node))
                                       (aref objects (third node))))))
    (dolist (entry tables)
      (let ((table (aref objects (car entry))) (edges (cdr entry)))
        (let ((kind (when (plusp (length edges))
                      (literal-key-kind w (aref objects (aref edges 0)) (hash-table-test table)))))
          (cond
            #+egcl
            ((eq kind :integer)
             (funcall (egcl-prim::library-helper "%FILL-LITERAL-TABLE") table objects edges))
            (t
             (let ((previous nil))
               (loop for j from 0 below (length edges) by 2 do
                 (let ((key (aref objects (aref edges j))))
                   ;; A symbol's home may differ in the loading image, so
                   ;; symbol keys need only be distinct.
                   (unless (and (eq kind (literal-key-kind w key (hash-table-test table)))
                                (or (not previous) (eq kind :symbol)
                                    (if (eq kind :integer) (< previous key) (string< previous key)))
                                (not (nth-value 1 (gethash key table))))
                     (error "Invalid literal hash key order"))
                   (setf previous key (gethash key table) (aref objects (aref edges (1+ j))))))))))))
    ;; Only conses and simple general vectors contain unresolved indices.
    ;; Visit each shell once by ID, even for cycles and shared tails.
    (dotimes (i (length objects))
      (let ((obj (aref objects i)))
        (cond ((integerp obj))
              ((consp obj)
               (setf (car obj) (aref objects (car obj))
                     (cdr obj) (aref objects (cdr obj))))
              ((simple-vector-p obj)
               (dotimes (j (length obj))
                 (setf (aref obj j) (aref objects (aref obj j))))))))
    (dolist (entry arrays)
      (let ((array (aref objects (car entry))) (elements (aref objects (cdr entry))))
        (unless (and (simple-vector-p elements)
                     (eql (length elements) (md-literal-total-size array)))
          (error "Invalid literal array contents"))
        (dotimes (k (length elements))
          #+egcl (funcall (egcl-prim::library-helper "%MD-SET-ROW-MAJOR-AREF")
                          array k (aref elements k))
          #-egcl (setf (row-major-aref array k) (aref elements k)))))
    (aref objects 0)))

;;; Objects COMPILE-FILE rebuilds with MAKE-LOAD-FORM (CLHS 3.2.4.4): user
;;; standard objects other than classes, and registered user structures.
;;; Literal checks accept them; the compiler turns them into load forms.
(defun load-form-object-p (x)
  #+egcl
  (and (not (consp x)) (not (symbolp x)) (not (functionp x))
       (or (and (typep x 'standard-object) (not (typep x 'class)))
           (named-class-p x)
           (let ((parts (find-symbol "STRUCTURE-PARTS" "EGCL-MOP")))
             (and parts (fboundp parts) (funcall parts x) t))))
  #-egcl (declare (ignore x)))

;;; A class with a proper name, which COMPILE-FILE rebuilds as
;;; (FIND-CLASS 'NAME), its standard load form (CLHS MAKE-LOAD-FORM).
(defun named-class-p (x)
  #-egcl (declare (ignore x))
  #+egcl
  (and (typep x 'class)
       (let ((name (class-name x)))
         (and name (symbolp name) (eq (find-class name nil) x)))))

;;; Whether X holds such an object, in conses, simple vectors or hash
;;; tables. Long lists are walked along their CDRs, not recursively.
(defun load-form-tree-p (x)
  #-egcl (declare (ignore x))
  #+egcl
  (let ((seen (make-hash-table :test 'eq)) (pending (list x)))
    (loop while pending do
      (let ((y (pop pending)))
        (loop
          (cond ((load-form-object-p y) (return-from load-form-tree-p t))
                ((and (consp y) (not (gethash y seen)))
                 (setf (gethash y seen) t)
                 (push (car y) pending)
                 (setf y (cdr y)))
                ((and (simple-vector-p y) (not (gethash y seen)))
                 (setf (gethash y seen) t)
                 (loop for e across y do (push e pending))
                 (return))
                ((and (hash-table-p y) (not (gethash y seen)))
                 (setf (gethash y seen) t)
                 (maphash (lambda (k v) (push k pending) (push v pending)) y)
                 (return))
                (t (return))))))
    nil))
