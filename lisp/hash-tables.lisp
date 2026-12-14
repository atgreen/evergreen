;;; Each bucket holds NIL or an offset into a traced vector. Entries
;;; contain the cached hash, key, value and next offset. Free entries
;;; use only their next slot, so deleted keys and values are collectible.
(defstruct (%table (:constructor %new-table (test buckets entries)) (:copier nil))
  test buckets entries (count 0) free)

(defun %entry-storage (size)
  (let ((twice (+ size size))) (make-array (+ twice twice) :initial-element nil)))

(defun %make-hash-table (&key (test 'eql) (size 8))
  (%require (member test '(eq eql equal equalp)))
  (%require (typep size '(integer 0 2147483648)))
  (let ((capacity 8))
    (loop while (typep (- size capacity) '(integer 1 2147483648))
          do (setf capacity (+ capacity capacity)))
    (%new-table test (make-array capacity :initial-element nil) (%entry-storage capacity))))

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
  (let* ((buckets (%table-buckets table)) (entries (%table-entries table))
         (entry (aref buckets (%bucket buckets hash)))
         (previous nil) (found nil))
    (loop while (if found nil entry) do
      (progn
        (if (eq hash (aref entries entry))
            (setf found (%matches (%table-test table) key (aref entries (+ entry 1)))))
        (if (not found)
            (progn (setf previous entry) (setf entry (aref entries (+ entry 3)))))))
    (values entry previous)))

(defun %gethash (key table &optional default)
  (let ((entry (%find-entry table key (%hash table key))))
    (if entry (values (aref (%table-entries table) (+ entry 2)) t) (values default nil))))

(defun %grow (table)
  ;; Growth occurs only when every entry is in use. Walk old chains
  ;; in bucket order so rehashing keeps the existing traversal order.
  (let* ((old (%table-buckets table)) (entries (%table-entries table))
         (size (length old)) (new (make-array (+ size size) :initial-element nil))
         (out (%entry-storage (+ size size))))
    (dotimes (i size)
      (let ((entry (aref old i)))
        (loop while entry do
          (let* ((hash (aref entries entry)) (index (%bucket new hash)))
            (setf (aref out entry) hash
                  (aref out (+ entry 1)) (aref entries (+ entry 1))
                  (aref out (+ entry 2)) (aref entries (+ entry 2))
                  (aref out (+ entry 3)) (aref new index)
                  (aref new index) entry
                  entry (aref entries (+ entry 3)))))))
    (setf (%table-entries table) out)
    (setf (%table-buckets table) new)))

(defun %put (key table default value)
  (declare (ignore default))
  (let* ((hash (%hash table key))
         (entry (%find-entry table key hash)))
    (if entry
        (setf (aref (%table-entries table) (+ entry 2)) value)
        (let* ((count (%table-count table)) (old (%table-buckets table))
               (buckets (if (eq count (length old)) (%grow table) old))
               (index (%bucket buckets hash)) (entries (%table-entries table))
               (free (%table-free table))
               (at (if free free (let ((n (+ count count))) (+ n n)))))
          (if free (setf (%table-free table) (aref entries (+ free 3))))
          (setf (aref entries at) hash
                (aref entries (+ at 1)) key
                (aref entries (+ at 2)) value
                (aref entries (+ at 3)) (aref buckets index)
                (aref buckets index) at
                (%table-count table) (+ count 1))))
    value))

(defun %remhash (key table)
  (let ((hash (%hash table key)) (buckets (%table-buckets table))
        (entries (%table-entries table)))
    (multiple-value-bind (entry previous) (%find-entry table key hash)
      (if entry
          (let ((next (aref entries (+ entry 3))))
            (if previous
                (setf (aref entries (+ previous 3)) next)
                (setf (aref buckets (%bucket buckets hash)) next))
            (setf (aref entries entry) nil
                  (aref entries (+ entry 1)) nil
                  (aref entries (+ entry 2)) nil
                  (aref entries (+ entry 3)) (%table-free table)
                  (%table-free table) entry
                  (%table-count table) (- (%table-count table) 1))
            t)))))

(defun %table-values (table &optional keys)
  (let ((buckets (%table-buckets table)) (entries (%table-entries table))
        (offset (if keys 1 2))
        (result (make-array (%table-count table))) (index 0))
    (dotimes (i (length buckets) result)
      (let ((entry (aref buckets i)))
        (loop while entry do
          (progn
            (setf (svref result index) (aref entries (+ entry offset)))
            (setf index (+ index 1))
            (setf entry (aref entries (+ entry 3)))))))))

(defun %hash-table-count (table) (%table-count table))
(defun %hash-table-size (table) (length (%table-buckets table)))
(defun %hash-table-test (table) (%table-test table))
(defun %hash-table-p (obj) (%table-p obj))
(defun %clrhash (table)
  (let ((buckets (%table-buckets table)))
    (dotimes (i (length buckets)) (setf (aref buckets i) nil))
    (let ((entries (%table-entries table)))
      (dotimes (i (length entries)) (setf (aref entries i) nil)))
    (setf (%table-free table) nil (%table-count table) 0)
    table))
