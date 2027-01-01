;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Branches consume five low bits at a time. A bucket holds all entries
;; with one complete hash. Sets use the same tree with key = value.
(defstruct (bucket (:constructor bucket (hash entries))) hash entries)
(defstruct (pmap (:constructor pmap (size root set-p &optional metadata record)))
  size root set-p metadata record)

(defun each-tree-entry (map fn)
  (when (ordered-p (pmap-root map)) (return-from each-tree-entry (visit-ordered (pmap-root map) fn)))
  (labels ((walk (node)
             (cond ((bucket-p node)
                    (dolist (entry (bucket-entries node)) (funcall fn (car entry) (cdr entry))))
                   (node (loop for child across node when child do (walk child))))))
    (walk (pmap-root map))))

(defun each-entry (map fn)
  (if (pmap-record map)
      (record-entries map fn)
      (each-tree-entry map fn)))

(defun value-hash (x)
  (flet ((mix (h n) (logand #x3fffffff (+ (* 31 h) n))))
    (cond ((or (small-int-p x) (big-int-p x) (decimal-p x)) (value-hash (exact-value x)))
          ((boxed-boolean-p x) (value-hash (boxed-boolean-value x)))
          ((uuid-p x) (uuid-hash x))
          ((instant-p x) (instant-hash x))
          ((reader-conditional-p x) (mix (value-hash (reader-conditional-form x))
                                         (value-hash (reader-conditional-splicing x))))
          ((tagged-literal-p x) (mix (value-hash (tagged-literal-tag x))
                                     (value-hash (tagged-literal-form x))))
          ((sequential-p x)
           (let ((h 1))
             (loop for s = (as-seq x) then (seq-next s) while s
                   do (setf h (mix h (value-hash (seq-head s)))))
             h))
          ((pmap-p x)
           ;; Equality ignores iteration order. Combine entries by addition.
           (let ((h (if (pmap-set-p x) 7 11)))
             (each-entry x (lambda (k v)
                             (setf h (logand #x3fffffff
                                             (+ h (mix (value-hash k) (value-hash v)))))))
             h))
          ((stringp x)
           (let ((h 0))
             (loop for c across x do (setf h (mix h (char-code c))))
             h))
          ;; Equal single and double precision keys must take the same path.
          ((floatp x)
           (let ((v (if (and (not (float-special x)) (zerop x)) 0d0 (as-double x))))
             (logand #x3fffffff (sxhash v))))
          ;; Var cells have mutable roots and metadata but stable qualified names.
          ((consp x) (value-hash (second x)))
          ((symbolp x) (value-hash (symbol-name x)))
          (t (logand #x3fffffff (sxhash x))))))

(defun entry-at (map key hash)
  (when (ordered-p (pmap-root map)) (return-from entry-at (ordered-entry (pmap-root map) key)))
  (loop with node = (pmap-root map) for shift from 0 by 5 do
    (cond ((null node) (return nil))
          ((bucket-p node)
           (return (and (= hash (bucket-hash node))
                        (assoc key (bucket-entries node) :test #'value-equal))))
          (t (setf node (svref node (slot-index hash shift)))))))

(defun value-equal (x y)
  (cond ((eq x y) t)
        ((or (boxed-boolean-p x) (boxed-boolean-p y)) (eq (unbox-boolean x) (unbox-boolean y)))
        ((uuid-p x) (and (uuid-p y) (= (uuid-bits x) (uuid-bits y))))
        ((instant-p x) (and (instant-p y) (= (instant-milliseconds x) (instant-milliseconds y))))
        ((reader-conditional-p x)
         (and (reader-conditional-p y)
              (eq (reader-conditional-splicing x) (reader-conditional-splicing y))
              (value-equal (reader-conditional-form x) (reader-conditional-form y))))
        ((tagged-literal-p x)
         (and (tagged-literal-p y)
              (value-equal (tagged-literal-tag x) (tagged-literal-tag y))
              (value-equal (tagged-literal-form x) (tagged-literal-form y))))
        ((or (consp x) (consp y)) nil)
        ((or (big-int-p x) (big-int-p y) (small-int-p x) (small-int-p y))
         (and (not (decimal-p x)) (not (decimal-p y)) (equal (exact-value x) (exact-value y))))
        ((and (decimal-p x) (decimal-p y)) (= (exact-value x) (exact-value y)))
        ((and (floatp x) (floatp y))
         (and (not (eq (float-special x) :nan)) (not (eq (float-special y) :nan)) (= x y)))
        ((name-p x) (and (name-p y) (eq (original-name x) (original-name y))))
        ((sequential-p x) (ordered-equal x y))
        ((pmap-p x)
         (and (pmap-p y) (eq (pmap-record x) (pmap-record y))
              (eq (pmap-set-p x) (pmap-set-p y)) (= (pmap-size x) (pmap-size y))
              (progn
                (each-entry x (lambda (k v)
                                (let ((entry (entry-at y k (value-hash k))))
                                  (unless (and entry (value-equal v (cdr entry)))
                                    (return-from value-equal nil)))))
                t)))
        (t (equal x y))))

(defun map-put (map key value &optional reject-duplicate)
  (when (ordered-p (pmap-root map)) (return-from map-put (ordered-change map key value nil)))
  (let ((hash (value-hash key)) (added t))
    (labels ((insert-node (node shift)
               (cond
                 ((null node) (bucket hash (list (cons key value))))
                 ((and (bucket-p node) (= (bucket-hash node) hash))
                  (let* ((entries (bucket-entries node))
                         (old (assoc key entries :test #'value-equal)))
                    (when old
                      (when reject-duplicate (error "duplicate literal key"))
                      (setf added nil))
                    (bucket hash (cons (cons (if old (car old) key) value)
                                       (if old (remove old entries) entries)))))
                 (t
                  (let ((copy (if (simple-vector-p node) (copy-seq node)
                                  (make-array 32 :initial-element nil)))
                        (index (slot-index hash shift)))
                    (when (bucket-p node)
                      (setf (svref copy (slot-index (bucket-hash node) shift)) node))
                    (setf (svref copy index) (insert-node (svref copy index) (+ 5 shift)))
                    copy)))))
      (let ((root (insert-node (pmap-root map) 0)))
        (pmap (+ (pmap-size map) (if added 1 0)) root
              (pmap-set-p map) (pmap-metadata map) (pmap-record map))))))

(defun build-map (items reject-duplicate)
  (unless (evenp (length items)) (error "missing map value"))
  (let ((map (pmap 0 nil nil)))
    (loop for (key value) on items by #'cddr
          do (setf map (map-put map key value reject-duplicate)))
    map))

(defun build-set (items reject-duplicate)
  (let ((set (pmap 0 nil t)))
    (dolist (item items set) (setf set (map-put set item item reject-duplicate)))))

(defun map-literal (&rest items) (build-map items t))
(defun set-literal (&rest items) (build-set items t))

(defun lookup (collection key &optional default)
  (when (editable-p collection) (setf collection (transient-value collection)))
  (cond ((pmap-p collection)
         (let ((entry (entry-at collection key (value-hash key))))
           (if entry (cdr entry) default)))
        ((reader-conditional-p collection)
         (cond ((eq key (keyword-name "form")) (reader-conditional-form collection))
               ((eq key (keyword-name "splicing?")) (reader-conditional-splicing collection))
               (t default)))
        ((tagged-literal-p collection)
         (cond ((eq key (keyword-name "form")) (tagged-literal-form collection))
               ((eq key (keyword-name "tag")) (tagged-literal-tag collection))
               (t default)))
        ((indexed-source-p collection)
         (let ((i (if (pvec-p collection) (vector-index key)
                      (and (numeric-value-p key) (narrow-integer key 32)))))
           (if (and i (<= 0 i) (< i (indexed-size collection)))
               (indexed-read collection i) default)))
        (t default)))

(defun contains-key (collection key)
  (when (editable-p collection) (setf collection (transient-value collection)))
  (cond ((null collection) :false)
        ((pmap-p collection) (if (entry-at collection key (value-hash key)) :true :false))
        ;; Vectors accept arbitrary keys. Arrays and strings require a
        ;; numeric index, while get returns its default for other keys.
        ((indexed-source-p collection)
         (let ((i (if (pvec-p collection) (vector-index key) (narrow-integer key 32))))
           (if (and i (<= 0 i) (< i (indexed-size collection))) :true :false)))
        (t (error "contains? expects a map, set, indexed collection or nil"))))

(defun find-entry (collection key)
  (when (editable-p collection) (setf collection (transient-value collection)))
  (cond ((null collection) nil)
        ((and (pmap-p collection) (not (pmap-set-p collection)))
         (let ((entry (entry-at collection key (value-hash key))))
           (when entry (entry-vector (car entry) (cdr entry)))))
        ((pvec-p collection)
         (let ((index (vector-index key)))
           (when (and index (<= 0 index (1- (pvec-size collection))))
             (entry-vector key (vec-nth collection index)))))
        (t (error "find expects a map, vector or nil"))))

(defun get-in (collection keys &optional default)
  (let ((absent (gensym)))
    (loop for s = (as-seq keys) then (seq-next s) while s do
      (setf collection (lookup collection (seq-head s) absent))
      (when (eq collection absent) (return-from get-in default)))
    collection))

(defun put (collection key value)
  (cond ((pvec-p collection) (vec-assoc collection (vector-index key) value))
        ((null collection) (map-put (pmap 0 nil nil) key value))
        ((and (pmap-p collection) (not (pmap-set-p collection))) (map-put collection key value))
        (t (error "assoc expects a map or vector"))))

(defun assoc-items (collection key value &rest pairs)
  (setf collection (put collection key value))
  (loop for rest on pairs by #'cddr do
    (unless (cdr rest) (error "assoc expects an even number of key/value arguments"))
    (setf collection (put collection (car rest) (second rest))))
  collection)

(defun update-key (collection key fn &rest args)
  (put collection key (apply (call-target fn) (lookup collection key) args)))

(defun update-keys (collection fn)
  (with-meta
   (reduce-kv (lambda (out k v) (map-put out (funcall (call-target fn) k) v))
              (map-literal) collection)
   (metadata collection)))

(defun update-vals (collection fn)
  ;; Editable vectors keep their indices. A slice, record or sorted map
  ;; supplies entries for a new plain map instead.
  (let ((base (if (or (and (vector-tree-p collection) (not (map-entry-p collection)))
                      (and (pmap-p collection) (not (pmap-set-p collection))
                           (not (pmap-record collection)) (not (sorted-collection-p collection))))
                  collection (map-literal))))
    (with-meta
     (reduce-kv (lambda (out k v) (put out k (funcall (call-target fn) v)))
                base collection)
     (metadata collection))))

(defun change-in (collection keys change)
  ;; An empty path binds the first key to nil, as in Clojure's [k & ks].
  ;; Save each parent so we can rebuild the path from the leaf up.
  (let ((parents nil) (s (as-seq keys)))
    (loop for key = (seq-head s) for more = (seq-next s) do
      (unless more
        (setf collection (funcall change collection key))
        (return))
      (push (cons collection key) parents)
      (setf collection (lookup collection key) s more))
    (dolist (parent parents collection)
      (setf collection (put (car parent) (cdr parent) collection)))))

(defun assoc-in (collection keys value)
  (change-in collection keys (lambda (parent key) (put parent key value))))

(defun update-in (collection keys fn &rest args)
  (change-in collection keys (lambda (parent key) (apply #'update-key parent key fn args))))

(defun conj-one (collection x)
  (cond ((null collection) (prepend x :empty))
        ((persistent-list-p collection) (prepend x collection))
        ((seq-p collection) (seq-cons x collection))
        ((pvec-p collection) (vec-assoc collection (pvec-size collection) x))
        ((and (pmap-p collection) (pmap-set-p collection))
         (if (entry-at collection x (value-hash x)) collection (map-put collection x x)))
        ((and (pmap-p collection) (pvec-p x))
         (unless (= 2 (pvec-size x)) (error "map conj expects a pair"))
         (map-put collection (vec-nth x 0) (vec-nth x 1)))
        ((pmap-p collection)
         ;; A single vector may be a pair. A sequence must contain actual
         ;; map entries, including the entries produced by traversing a map.
         (loop for s = (as-seq x) then (seq-next s) while s
               for item = (seq-head s) do
                 (unless (map-entry-p item) (error "expected a map entry"))
                 (setf collection (map-put collection (vec-nth item 0) (vec-nth item 1))))
         collection)
        (t (error "invalid conj operands"))))

(defun zip-map (keys values)
  (let ((out (map-literal)))
    (loop for ks = (as-seq keys) then (seq-next ks)
          for vs = (as-seq values) then (seq-next vs)
          while (and ks vs) do
            (setf out (map-put out (seq-head ks) (seq-head vs))))
    out))

(defun merge-maps (maps &optional (fn nil combine-p))
  (when (some (lambda (m) (not (member m '(nil :false)))) maps)
    (let ((out (first maps)) (missing (gensym)))
      (dolist (m (rest maps) out)
        (when (member out '(nil :false)) (setf out (map-literal)))
        (if combine-p
            ;; Resolve the combiner only on a collision. A previous nil
            ;; counts as a mapping, including one returned by the combiner.
            (loop for s = (as-seq m) then (seq-next s) while s
                  for entry = (seq-head s)
                  for k = (entry-item entry 0) for v = (entry-item entry 1)
                  for old = (lookup out k missing) do
                    (setf out (put out k (if (eq old missing) v
                                             (funcall (call-target fn) old v)))))
            (setf out (conj-one out m)))))))

(defun without-key (map key &optional set-p)
  ;; Copy only the search path. A missing key keeps its original root.
  (unless map (return-from without-key nil))
  (unless (and (pmap-p map) (eq set-p (pmap-set-p map)))
    (error (if set-p "disj expects a set" "dissoc expects a map")))
  (when (ordered-p (pmap-root map)) (return-from without-key (ordered-change map key nil t)))
  (let ((hash (value-hash key)) (record (pmap-record map)))
    (labels ((drop-key (node shift)
               (cond ((null node) nil)
                     ((bucket-p node)
                      (let* ((entries (bucket-entries node))
                             (old (and (= hash (bucket-hash node))
                                       (assoc key entries :test #'value-equal))))
                        (cond ((null old) node)
                              ((cdr entries) (bucket hash (remove old entries)))
                              (t nil))))
                     (t
                      (let* ((i (slot-index hash shift)) (child (svref node i))
                             (next (drop-key child (+ 5 shift))))
                        (if (eq next child) node
                            (let ((copy (copy-seq node)))
                              (setf (svref copy i) next)
                              (when (some #'identity copy) copy))))))))
      (let ((root (drop-key (pmap-root map) 0)))
        (if (eq root (pmap-root map)) map
            (pmap (1- (pmap-size map)) root set-p (pmap-metadata map)
                  (unless (and record (member key (native-class-keys record))) record)))))))
