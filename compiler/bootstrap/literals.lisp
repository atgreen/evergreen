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
               (typecase x
                 (symbol (list :symbol (symbol-home w x) (symbol-name x)))
                 (integer (if metadata x (list :integer x)))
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
                 (hash-table
                  #+sbcl (unless metadata (error "Host hash table in target source"))
                  ;; Assign graph IDs only after sorting, including IDs of
                  ;; values shared with the rest of the literal graph.
                  (let* ((n (hash-table-count x)) (keys (make-array n))
                         (edges (make-array (* 2 n))) (i 0)
                         (test (position (hash-table-test x) '(eq eql equal equalp))))
                    (unless test (error "Unsupported literal hash test"))
                    (maphash (lambda (key value)
                               (declare (ignore value))
                               (unless (typep key '(signed-byte 63))
                                 (error "Unsupported literal hash key"))
                               (setf (aref keys i) key)
                               (incf i)) x)
                    (setf keys (sort keys #'<))
                    (dotimes (j n)
                      (let ((key (aref keys j)))
                        (setf (aref edges (* 2 j)) (visit key)
                              (aref edges (1+ (* 2 j))) (visit (gethash key x)))))
                    (list :table test edges)))
                 (simple-vector (list :vector (map 'vector #'visit x)))
                 (t (let ((cell (gethash x (world-pathname-literals w))))
                      (unless cell (error "Unsupported bootstrap literal type ~S" (type-of x)))
                      (list :pathname (map 'vector #'char-code (car cell))))))))
      (visit object)
      (coerce nodes 'simple-vector))))

(defun materialize-literal (w nodes &optional consume)
  "Rebuild a trusted graph. CONSUME permits reusing private EMG1 pairs
and edge vectors. Allocate every shell before replacing indices."
  (let ((objects (make-array (length nodes))))
    (dotimes (i (length nodes))
      (let ((node (aref nodes i)))
        (setf (aref objects i)
              (cond ((integerp node) node)
                    ((integerp (car node)) (if consume node (cons nil nil)))
                    (t
                     (destructuring-bind (kind a &optional b) node
                       (ecase kind
                         (:symbol (if a (target-symbol w a b t) (make-symbol b)))
                         (:cons (cons nil nil))
                         (:vector (if consume a (make-array (length a))))
                         (:integer a)
                         (:ratio (/ a b))
                         (:character (code-char a))
                         (:binary32 (binary32-value a))
                         (:binary64 (binary64-value a b))
                         (:pathname (read-physical-path w (map 'string #'code-char a)))
                         (:string (map 'string #'code-char a))
                         (:bits (copy-seq a))
                         (:octets (copy-seq a))
                         (:table (make-hash-table :test (nth a '(eq eql equal equalp))
                                                  :size (ash (length b) -1)))
                         (:complex nil))))))))
    (flet ((obj (i) (aref objects i)))
      ;; Resolve scalar components before linking any cycles.
      (loop for node across nodes for i from 0
            when (and (consp node) (eq (car node) :complex)) do
              (setf (aref objects i) (complex (obj (second node)) (obj (third node)))))
      ;; Fill tables before a compact pair can acquire a keyword CAR.
      (loop for node across nodes for i from 0
            when (and (consp node) (eq (car node) :table)) do
        (let ((table (obj i)) (edges (third node)) (previous nil))
          (loop for j from 0 below (length edges) by 2 do
            (let ((key (obj (aref edges j))))
              (unless (and (typep key '(signed-byte 63)) (or (not previous) (< previous key)))
                (error "Invalid literal hash key order"))
              (setf previous key (gethash key table) (obj (aref edges (1+ j))))))))
      (dotimes (i (length nodes))
        (let ((node (aref nodes i)))
          (when (consp node)
            (cond ((integerp (car node))
                   (let ((head (car node)) (tail (cdr node)))
                     (setf (car (obj i)) (obj head) (cdr (obj i)) (obj tail))))
                  ((eq (car node) :cons)
                   (setf (car (obj i)) (obj (second node)) (cdr (obj i)) (obj (third node))))
                  ((eq (car node) :vector)
                   (let ((edges (second node)) (dest (obj i)))
                     (dotimes (j (length edges))
                       (setf (aref dest j) (obj (aref edges j))))))))))
      (obj 0))))
