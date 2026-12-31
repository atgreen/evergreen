;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; A sorted map stores the comparator even when it has no entries.
;; Array maps instead keep a small list of entries in insertion order.
(defstruct (ordered (:constructor ordered (compare entries))) compare entries)
(defstruct (branch (:constructor branch (item left right height))) item left right height)

(defun height (node)
  (if node (branch-height node) 0))

(defun join-branches (item left right)
  (branch item left right (1+ (max (height left) (height right)))))

(defun rotate-left (node)
  (let ((right (branch-right node)))
    (join-branches (branch-item right)
                   (join-branches (branch-item node) (branch-left node) (branch-left right))
                   (branch-right right))))

(defun rotate-right (node)
  (let ((left (branch-left node)))
    (join-branches (branch-item left) (branch-left left)
                   (join-branches (branch-item node) (branch-right left) (branch-right node)))))

(defun balanced (item left right)
  ;; Restore the AVL invariant without modifying any existing node.
  (let ((delta (- (height left) (height right))))
    (cond ((> delta 1)
           (when (< (height (branch-left left)) (height (branch-right left)))
             (setf left (rotate-left left)))
           (rotate-right (join-branches item left right)))
          ((< delta -1)
           (when (> (height (branch-left right)) (height (branch-right right)))
             (setf right (rotate-right right)))
           (rotate-left (join-branches item left right)))
          (t (join-branches item left right)))))

(defun drop-first (node)
  (if (branch-left node)
      (balanced (branch-item node) (drop-first (branch-left node)) (branch-right node))
      (branch-right node)))

(defun remove-root (left right)
  (cond ((null left) right)
        ((null right) left)
        (t (loop for next = right then (branch-left next) while (branch-left next)
                 finally (return (balanced (branch-item next) left (drop-first right)))))))

(defun sorted-collection-p (x)
  (and (pmap-p x) (ordered-p (pmap-root x)) (ordered-compare (pmap-root x))))

(defun ordered-entry (root key)
  (let ((cmp (ordered-compare root)) (entries (ordered-entries root)))
    (if cmp
        (loop for node = entries then (if (minusp direction) (branch-left node) (branch-right node))
              while node for item = (branch-item node) for direction = (funcall cmp key (car item))
              when (zerop direction) return item)
        (assoc key entries :test #'value-equal))))

(defun visit-ordered (root fn)
  (labels ((visit (entry) (funcall fn (car entry) (cdr entry)))
           (walk (node)
             (when node
               (walk (branch-left node))
               (visit (branch-item node))
               (walk (branch-right node)))))
    (if (ordered-compare root)
        (walk (ordered-entries root))
        (mapc #'visit (ordered-entries root)))))

(defun ordered-change (map key value deleting &optional constructing)
  (let* ((root (pmap-root map)) (cmp (ordered-compare root))
         (entries (ordered-entries root)) (size (pmap-size map)))
    (labels ((update-node (node)
               (unless node
                 (when deleting (return-from ordered-change map))
                 (incf size)
                 (return-from update-node (branch (cons key value) nil nil 1)))
               (let* ((item (branch-item node)) (left (branch-left node)) (right (branch-right node))
                      (direction (funcall cmp key (car item))))
                 (cond ((minusp direction) (balanced item (update-node left) right))
                       ((plusp direction) (balanced item left (update-node right)))
                       (deleting (decf size) (remove-root left right))
                       ((pmap-set-p map) (return-from ordered-change map))
                       (t (join-branches (cons (car item) value) left right)))))
             (update-array ()
               (let ((old (ordered-entry root key)))
                 (cond (deleting
                        (unless old (return-from ordered-change map))
                        (decf size)
                        (remove old entries))
                       (old (substitute (cons (car old) value) old entries))
                       ((and (not constructing) (>= size 8))
                        ;; An explicit array-map may start larger. A new
                        ;; key beyond the small-map limit switches to hashing.
                        (let ((out (pmap 0 nil nil (pmap-metadata map))))
                          (dolist (item entries)
                            (setf out (map-put out (car item) (cdr item))))
                          (return-from ordered-change (map-put out key value))))
                       (t (incf size) (append entries (list (cons key value))))))))
      (let ((new (if cmp (update-node entries) (update-array))))
        (pmap size (ordered cmp new) (pmap-set-p map) (pmap-metadata map))))))

(defun utf16-size (s)
  (loop for c across s sum (if (> (char-code c) #xffff) 2 1)))

(defun compare-strings (a b)
  ;; Java compares UTF-16 units. Only the first different character can
  ;; affect the sign, except when one string is a prefix of the other.
  (flet ((first-unit (n)
           (if (<= n #xffff) n (+ #xd800 (ash (- n #x10000) -10)))))
    (loop for x across a for y across b unless (char= x y) do
      (let* ((u (char-code x)) (v (char-code y))
             (delta (- (first-unit u) (first-unit v))))
        (return-from compare-strings (if (zerop delta) (- u v) delta))))
    (- (utf16-size a) (utf16-size b))))

(defun compare-values-in-order (a b)
  (cond ((eq a b) 0)
        ((null a) -1)
        ((null b) 1)
        ((and (numeric-value-p a) (numeric-value-p b))
         (cond ((numeric-compare #'< a b) -1) ((numeric-compare #'> a b) 1) (t 0)))
        ((and (stringp a) (stringp b)) (compare-strings a b))
        ((and (uuid-p a) (uuid-p b)) (compare-uuids a b))
        ((and (characterp a) (characterp b)) (- (char-code a) (char-code b)))
        ((and (member a '(:true :false)) (member b '(:true :false))) (if (eq a :false) -1 1))
        ((or (and (keyword-value-p a) (keyword-value-p b)) (and (name-p a) (name-p b)))
         (let ((ns (compare-values-in-order (name-namespace a) (name-namespace b))))
           (if (zerop ns) (compare-strings (unqualified-name a) (unqualified-name b)) ns)))
        ((and (pvec-p a) (pvec-p b))
         (if (= (pvec-size a) (pvec-size b))
             (loop for i below (pvec-size a)
                   for v = (compare-values-in-order (vec-nth a i) (vec-nth b i))
                   unless (zerop v) return v finally (return 0))
             (signum (- (pvec-size a) (pvec-size b)))))
        (t (error "values are not comparable"))))

(defun comparator (predicate)
  (let ((fn (call-target predicate)))
    (lambda (a b)
      (let ((v (funcall fn a b)))
        (cond ((numeric-value-p v) (truncate (exact-value v)))
              ((eq v :true) -1)
              ((eq v :false) (if (eq (funcall fn b a) :true) 1 0))
              (t (error "comparator must return a number or boolean")))))))

(defun ordered-map (compare items)
  (unless (evenp (length items)) (error "missing map value"))
  (let ((map (pmap 0 (ordered compare nil) nil)))
    (loop for (key value) on items by #'cddr do (setf map (ordered-change map key value nil t)))
    map))

(defun ordered-set (compare items)
  (let ((set (pmap 0 (ordered compare nil) t)))
    (dolist (x items set) (setf set (map-put set x x)))))

(defun reversible-p (coll)
  (or (pvec-p coll) (sorted-collection-p coll)))

(defun reverse-sequence (coll)
  (unless (reversible-p coll) (error "collection is not reversible"))
  (seq-reduce #'traversal-step nil coll))

(defun ordered-procedures (bind)
  (funcall bind "compare" #'compare-values-in-order)
  (funcall bind "rseq" #'reverse-sequence)
  (funcall bind "reversible?" (lambda (x) (if (reversible-p x) :true :false)))
  (funcall bind "sorted?" (lambda (x) (if (sorted-collection-p x) :true :false)))
  (funcall bind "array-map" (lambda (&rest items) (ordered-map nil items)))
  (funcall bind "sorted-map" (lambda (&rest items) (ordered-map #'compare-values-in-order items)))
  (funcall bind "sorted-set" (lambda (&rest items) (ordered-set #'compare-values-in-order items)))
  (funcall bind "sorted-map-by" (lambda (fn &rest items) (ordered-map (comparator fn) items)))
  (funcall bind "sorted-set-by" (lambda (fn &rest items) (ordered-set (comparator fn) items)))
  (funcall bind "sort" (lambda (x &optional (xs nil supplied))
                         (if supplied (sort-by-key #'identity x xs) (sort-by-key #'identity x)))))
