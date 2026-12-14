;;; Bootstrap tables use separate chains of traced entries. Keeping the
;;; cached hash in the entry makes growth independent of key traversal.
(defstruct (%table (:constructor %new-table (test buckets)) (:copier nil))
  test buckets (count 0))
(defstruct (%entry (:constructor %new-entry (hash key value next)) (:copier nil))
  hash key value next)

(defun %make-hash-table (&key (test 'eql) (size 8))
  (%require (member test '(eq eql equal equalp)))
  (%require (typep size '(integer 0 2147483648)))
  (let ((capacity 8))
    (loop while (typep (- size capacity) '(integer 1 2147483648))
          do (setf capacity (+ capacity capacity)))
    (%new-table test (make-array capacity :initial-element nil))))

(defun %eql (a b)
  (if (%same-number-or-object a b) t nil))

(defun %equal (a b)
  (let ((same t))
    (loop while (if same (if (eq a b) nil (if (consp a) (consp b)))) do
      (progn
        (setf same (%equal (car a) (car b)))
        (setf a (cdr a))
        (setf b (cdr b))))
    (if same
        (if (%eql a b) t
            (if (stringp a)
                (if (stringp b)
                    (if (eq (length a) (length b))
                        (let ((i 0))
                          (loop while (if same (not (eq i (length a)))) do
                            (progn
                              (setf same (eq (char a i) (char b i)))
                              (setf i (+ i 1))))
                          same))))))))

(defun %mix (a b)
  (let* ((x (+ a a)) (y (+ x x)) (z (+ y y)))
    (logand (+ (+ z a) b) 4294967295)))

(defun %equal-hash (key depth)
  (if (consp key)
      (if (eq depth 0) 17
          (%mix (%equal-hash (car key) (- depth 1))
                (%equal-hash (cdr key) (- depth 1))))
      (if (stringp key)
          ;; Same 32-bit recurrence as %MIX, without a call per character.
          (let* ((n (length key)) (hash n))
            (dotimes (i n hash)
              (let* ((x (+ hash hash)) (y (+ x x)) (z (+ y y)))
                (setf hash (logand (+ (+ z hash) (char-code (char key i))) 4294967295)))))
          (%key-hash key))))

;; Strings and vectors of characters can be EQUALP. Sample both the
;; same way, bounding traversal even for nested or circular vectors.
(defun %equalp-hash (key depth)
  (cond ((zerop depth) 17)
        ((characterp key) (char-code (char-upcase key)))
        ((consp key) (%mix (%equalp-hash (car key) (1- depth))
                           (%equalp-hash (cdr key) (1- depth))))
        ((vectorp key)
         (let ((hash (length key)))
           (dotimes (i (min 4 (length key)) hash)
             (setf hash (%mix hash (%equalp-hash (aref key (- (length key) i 1))
                                                 (1- depth)))))))
        (t (%key-hash key))))

(defun %hash (table key)
  (case (%table-test table)
    (equal (%equal-hash key 6))
    (equalp (%equalp-hash key 6))
    (otherwise (%key-hash key))))

(defun %matches (test a b)
  (if (eq test 'eq) (eq a b)
      (if (eq test 'eql) (%eql a b)
          (if (eq test 'equal) (%equal a b) (equalp a b)))))

(defun %bucket (buckets hash)
  (logand hash (- (length buckets) 1)))

(defun %find-entry (table key hash)
  (let* ((buckets (%table-buckets table))
         (entry (aref buckets (%bucket buckets hash))))
    (let ((previous nil) (found nil))
      (loop while (if found nil entry) do
        (progn
          (if (eq hash (%entry-hash entry))
              (setf found (%matches (%table-test table) key (%entry-key entry))))
          (if (not found)
              (progn (setf previous entry) (setf entry (%entry-next entry))))))
      (values entry previous))))

(defun %gethash (key table &optional default)
  (let ((entry (%find-entry table key (%hash table key))))
    (if entry (values (%entry-value entry) t) (values default nil))))

(defun %grow (table)
  (let* ((old (%table-buckets table))
         (size (length old))
         (new (make-array (+ size size) :initial-element nil)))
    (dotimes (i size)
      (let ((entry (aref old i)))
        (loop while entry do
          (let ((index (%bucket new (%entry-hash entry)))
                (rest (%entry-next entry)))
            (setf (%entry-next entry) (aref new index))
            (setf (aref new index) entry)
            (setf entry rest)))))
    (setf (%table-buckets table) new)))

(defun %put (key table default value)
  (declare (ignore default))
  (let* ((hash (%hash table key))
         (entry (%find-entry table key hash)))
    (if entry
        (setf (%entry-value entry) value)
        (let* ((count (%table-count table))
               (old (%table-buckets table))
               (buckets (if (eq count (length old)) (%grow table) old))
               (index (%bucket buckets hash)))
          (setf (aref buckets index) (%new-entry hash key value (aref buckets index)))
          (setf (%table-count table) (+ count 1))))
    value))

(defun %remhash (key table)
  (let ((hash (%hash table key)) (buckets (%table-buckets table)))
    (multiple-value-bind (entry previous) (%find-entry table key hash)
      (if entry
          (progn
            (if previous
                (setf (%entry-next previous) (%entry-next entry))
                (setf (aref buckets (%bucket buckets hash)) (%entry-next entry)))
            (setf (%table-count table) (- (%table-count table) 1))
            t)))))

(defun %table-values (table &optional keys)
  ;; Snapshot the keys or values without leaking bucket links to the caller.
  ;; A single exact-size vector also keeps hash-only units free of
  ;; cons allocation, which currently requires forced polling.
  (let ((buckets (%table-buckets table))
        (result (make-array (%table-count table))) (index 0))
    (dotimes (i (length buckets) result)
      (let ((entry (aref buckets i)))
        (loop while entry do
          (progn
            (setf (svref result index) (if keys (%entry-key entry) (%entry-value entry)))
            (setf index (+ index 1))
            (setf entry (%entry-next entry))))))))

(defun %hash-table-count (table) (%table-count table))
(defun %hash-table-size (table) (length (%table-buckets table)))
(defun %hash-table-test (table) (%table-test table))
(defun %hash-table-p (obj) (%table-p obj))
(defun %clrhash (table)
  (let ((buckets (%table-buckets table)))
    (dotimes (i (length buckets)) (setf (aref buckets i) nil))
    (setf (%table-count table) 0)
    table))
