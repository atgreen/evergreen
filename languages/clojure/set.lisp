;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun has-entry (collection key)
  (and collection (entry-at collection key (value-hash key))))

(defun disj-items (set &rest items)
  (dolist (x items set) (setf set (without-key set x t))))

(defun select-set (pred set)
  (let ((result set))
    (when set
      (each-entry set (lambda (x value)
                        (declare (ignore value))
                        (when (member (funcall (call-target pred) x) '(nil :false))
                          (setf result (without-key result x t))))))
    result))

(defun union-sets (&optional (set (set-literal)) &rest sets)
  ;; Start from the largest input. With two inputs the first wins
  ;; ties, and with more inputs the last maximum wins.
  (cond ((null sets) set)
        ((null (cdr sets))
         (let ((other (car sets)))
           (if (< (collection-size set) (collection-size other))
               (seq-reduce #'conj-one other set)
               (seq-reduce #'conj-one set other))))
        (t
         (let ((base set))
           (dolist (xs sets)
             (when (>= (collection-size xs) (collection-size base)) (setf base xs)))
           (let ((out base))
             (dolist (xs (cons set sets) out)
               (unless (eq xs base) (setf out (seq-into out xs)))))))))

(defun intersect-sets (set &rest sets)
  (dolist (xs sets set)
    (setf set (select-set (lambda (x) (has-entry xs x)) set))))

(defun difference-sets (set &rest sets)
  (dolist (xs sets set)
    (setf set (select-set (lambda (x) (not (has-entry xs x))) set))))

(defun subset-value (left right)
  (if (and (<= (collection-size left) (collection-size right))
           (seq-every (lambda (x) (has-entry right x)) left))
      :true :false))

(defun map-items (collection part)
  (let ((items nil))
    (each-entry collection (lambda (k v) (push (funcall part k v) items)))
    (reduce #'traversal-step items :initial-value nil)))

(defun entry-parts (xs index)
  ;; Check seqability now, but validate each entry only when requested.
  (let ((s (as-seq xs)))
    (when s (lazy-map (lambda (x) (entry-item x index)) s))))

(defun map-keys (m)
  (if (and (pmap-p m) (not (pmap-set-p m)))
      (map-items m (lambda (k v) (declare (ignore v)) k))
      (entry-parts m 0)))

(defun map-vals (m)
  (if (and (pmap-p m) (not (pmap-set-p m)))
      (map-items m (lambda (k v) (declare (ignore k)) v))
      (entry-parts m 1)))

(defun select-keys (m keys)
  (let ((result (with-meta (map-literal) (metadata m))))
    (loop for s = (as-seq keys) then (seq-next s) while s
          for entry = (has-entry m (seq-head s))
          when entry do (setf result (map-put result (car entry) (cdr entry))))
    result))

(defun rename-keys (m renames)
  ;; Read values from the original map, so two keys can swap names.
  (let ((result m))
    (when renames
      (each-entry renames (lambda (old new)
                            (declare (ignore new))
                            (setf result (without-key result old))))
      (each-entry renames (lambda (old new)
                            (let ((entry (has-entry m old)))
                              (when entry (setf result (put result new (cdr entry))))))))
    result))

(defun invert-map (m)
  (let ((result (map-literal)))
    (when m (each-entry m (lambda (k v) (setf result (map-put result v k)))))
    result))

(defun relation-index (rows keys)
  (let ((index (map-literal)) (empty (set-literal)))
    (loop for s = (as-seq rows) then (seq-next s) while s
          for row = (seq-head s) for key = (select-keys row keys)
          do (setf index (map-put index key (conj-one (lookup index key empty) row))))
    index))

(defun join-rows (left right &optional (renames nil supplied))
  (let ((result (set-literal)) (l (as-seq left)) (r (as-seq right)))
    (when (and l r)
      (let* ((keys (if supplied (map-keys renames)
                       (lazy-filter (lambda (k) (has-entry (seq-head r) k))
                                    (map-keys (seq-head l)))))
             (index (relation-index right (if supplied (map-vals renames) keys))))
        (loop for s = l then (seq-next s) while s for row = (seq-head s)
              for key = (select-keys row keys)
              for matches = (lookup index (if supplied (rename-keys key renames) key)) do
          (loop for pair = (as-seq matches) then (seq-next pair) while pair do
            (setf result (conj-one result (seq-into row (seq-head pair))))))))
    result))

(defun set-procedures (bind)
  (funcall bind "union" #'union-sets)
  (funcall bind "intersection" #'intersect-sets)
  (funcall bind "difference" #'difference-sets)
  (funcall bind "select" #'select-set)
  (funcall bind "subset?" #'subset-value)
  (funcall bind "superset?" (lambda (a b) (subset-value b a)))
  (funcall bind "map-invert" #'invert-map)
  (funcall bind "rename-keys" #'rename-keys)
  (funcall bind "index" #'relation-index)
  (funcall bind "join" #'join-rows)
  (funcall bind "project" (lambda (rows keys)
                            (seq-into (set-literal) (lazy-map (lambda (r) (select-keys r keys)) rows))))
  (funcall bind "rename" (lambda (rows names)
                           (seq-into (set-literal) (lazy-map (lambda (r) (rename-keys r names)) rows)))))
