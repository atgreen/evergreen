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

#+egcl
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

(defun literal-graph (w object &optional metadata)
  "Encode a target literal as a vector of nodes, rooted at index zero.
Edges are indices. Assign an index before traversing any children."
  #+egcl (declare (ignore metadata))
  (let ((ids (make-hash-table :test #'eq))
        (nodes (make-array 16 :adjustable t :fill-pointer 0)))
    (labels ((visit (x)
               (or (gethash x ids)
                   (let ((id (vector-push-extend nil nodes)))
                     (setf (gethash x ids) id
                           (aref nodes id) (describe-node x))
                     id)))
             (describe-node (x)
               (typecase x
                 (symbol (list :symbol (symbol-home w x) (symbol-name x)))
                 (cons (list :cons (visit (car x)) (visit (cdr x))))
                 (integer (list :integer x))
                 (ratio (list :ratio (numerator x) (denominator x)))
                 (character (list :character (char-code x)))
                 (single-float (list :binary32 (binary32-bits x)))
                 (double-float
                  (multiple-value-bind (low high) (binary64-bits x)
                    (list :binary64 low high)))
                 (complex (list :complex (visit (realpart x)) (visit (imagpart x))))
                 (simple-string (list :string (map 'vector #'char-code x)))
                 (simple-bit-vector (list :bits (copy-seq x)))
                 ((vector (unsigned-byte 8))
                  ;; Host upgrades can erase the requested element type.
                  #+sbcl (unless metadata (error "Ambiguous host octet vector"))
                  (when (or (adjustable-array-p x) (array-has-fill-pointer-p x)
                            (array-displacement x))
                    (error "Unsupported octet vector layout"))
                  (list :octets (copy-seq x)))
                 (simple-vector (list :vector (map 'vector #'visit x)))
                 (t (let ((cell (gethash x (world-pathname-literals w))))
                      (unless cell (error "Unsupported bootstrap literal type ~S" (type-of x)))
                      (list :pathname (map 'vector #'char-code (car cell))))))))
      (visit object)
      (coerce nodes 'simple-vector))))

(defun materialize-literal (w nodes)
  "Rebuild a trusted literal graph in another world with matching packages."
  (let ((objects (make-array (length nodes))))
    (loop for node across nodes for i from 0 do
      (destructuring-bind (kind a &optional b) node
        (setf (aref objects i)
              (ecase kind
                (:symbol (if a (target-symbol w a b t) (make-symbol b)))
                (:cons (cons nil nil))
                (:vector (make-array (length a)))
                (:integer a)
                (:ratio (/ a b))
                (:character (code-char a))
                (:binary32 (binary32-value a))
                (:binary64 (binary64-value a b))
                (:pathname (read-physical-path w (map 'string #'code-char a)))
                (:string (map 'string #'code-char a))
                (:bits (copy-seq a))
                (:octets (copy-seq a))
                (:complex nil)))))
    (flet ((obj (i) (aref objects i)))
      ;; Components of a complex number are real scalars, already available.
      (loop for (kind a b) across nodes for i from 0 when (eq kind :complex)
            do (setf (aref objects i) (complex (obj a) (obj b))))
      (loop for (kind a b) across nodes for i from 0 do
        (case kind
          (:cons (setf (car (obj i)) (obj a) (cdr (obj i)) (obj b)))
          (:vector (map-into (obj i) #'obj a))))
      (obj 0))))
