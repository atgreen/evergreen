(in-package #:egcl.xc)

(defun symbol-home (w symbol)
  (when (symbol-package symbol)
    (or (gethash symbol (world-symbols w))
        (gethash (symbol-package symbol) (world-names w))
        (error "Symbol ~S is outside this bootstrap world" symbol))))

(defun literal-graph (w object)
  "Encode a target literal as a vector of nodes, rooted at index zero.
Edges are indices. Assign an index before traversing any children."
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
                 (single-float (list :binary32 (ldb (byte 32 0) (sb-kernel:single-float-bits x))))
                 (double-float (list :binary64 (ldb (byte 64 0) (sb-kernel:double-float-bits x))))
                 (complex (list :complex (visit (realpart x)) (visit (imagpart x))))
                 (simple-string (list :string (map 'vector #'char-code x)))
                 (simple-bit-vector (list :bits (copy-seq x)))
                 (simple-vector (list :vector (map 'vector #'visit x)))
                 (t (error "Unsupported bootstrap literal type ~S" (type-of x))))))
      (visit object)
      (coerce nodes 'simple-vector))))

(defun signed-word (bits)
  (if (logbitp 31 bits) (- bits (ash 1 32)) bits))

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
                (:binary32 (sb-kernel:make-single-float (signed-word a)))
                (:binary64 (sb-kernel:make-double-float
                            (signed-word (ash a -32)) (ldb (byte 32 0) a)))
                (:string (map 'string #'code-char a))
                (:bits (copy-seq a))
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
