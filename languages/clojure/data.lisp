;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun data-partition (x)
  (keyword-name
   (cond ((pmap-p x) (if (pmap-set-p x) "set" "map"))
         ((or (sequential-p x) (native-array-p x)) "sequential")
         (t "atom"))))

(defun diff-sets (a b)
  (flet ((nonempty (xs) (when (plusp (pmap-size xs)) xs)))
    (make-vec (nonempty (difference-sets a b))
              (nonempty (difference-sets b a))
              (nonempty (intersect-sets a b)))))

(defun diff-entries (a b indexed compare)
  ;; Keep presence distinct from the value. A nil on one side can be
  ;; an added value, an unchanged value, or an absent key.
  (let ((left nil) (right nil) (shared nil))
    (labels ((add (result key value)
               (if indexed
                   (let ((v (or result (make-vec))))
                     ;; Pad only through the last contributing index.
                     (loop while (< (pvec-size v) key) do (setf v (extend-vector v nil)))
                     (extend-vector v value))
                   (map-put (or result (map-literal)) key value)))
             (visit (key has-x x has-y y)
               (cond ((not has-y) (setf left (add left key x)))
                     ((not has-x) (setf right (add right key y)))
                     ((value-equal x y) (setf shared (add shared key x)))
                     (t
                      (destructuring-bind (l r common) (collect-items (funcall compare x y))
                        (when (or l (null common)) (setf left (add left key l)))
                        (when (or r (null common)) (setf right (add right key r)))
                        (when common (setf shared (add shared key common))))))))
      (if indexed
          (loop for xs = (as-seq a) then (seq-next xs)
                for ys = (as-seq b) then (seq-next ys)
                for i from 0 while (or xs ys)
                do (visit i xs (seq-head xs) ys (seq-head ys)))
          (progn
            (each-entry a (lambda (k x)
                            (let ((other (has-entry b k)))
                              (visit k t x other (cdr other)))))
            (each-entry b (lambda (k y)
                            (unless (has-entry a k) (visit k nil nil t y))))))
      (let ((parts (make-vec left right shared)))
        (if (or indexed (not (or left right shared))) parts (as-seq parts))))))

(defun data-protocol (bind name method arity default)
  (let* ((signature (cons method arity))
         (class (native-class (concatenate 'string "clojure.data." name) nil))
         (protocol (make-protocol :name name :interface class :signatures (list signature)))
         (dispatch (method-function protocol method)))
    (dolist (type (list (builtin-class "Object") nil))
      (publish-methods protocol type (list (cons signature default))))
    (funcall bind name protocol)
    (funcall bind method dispatch)
    dispatch))

(defun data-procedures (bind)
  (let ((partition (data-protocol bind "EqualityPartition" "equality-partition" 1 #'data-partition))
        (similar nil))
    ;; Re-enter protocol dispatch for nested values too. A user-defined
    ;; partition can have its own comparison inside an ordinary vector.
    (labels ((compare (x y)
               (cond ((value-equal x y) (make-vec nil nil x))
                     ((value-equal (funcall partition x) (funcall partition y))
                      (funcall similar x y))
                     (t (make-vec x y nil))))
             (compare-similar (x y)
               (cond ((and (pmap-p x) (pmap-set-p x)) (diff-sets x y))
                     ((pmap-p x) (diff-entries x y nil #'compare))
                     ((or (sequential-p x) (native-array-p x)) (diff-entries x y t #'compare))
                     ((value-equal x y) (make-vec nil nil x))
                     (t (make-vec x y nil)))))
      (setf similar (data-protocol bind "Diff" "diff-similar" 2 #'compare-similar))
      (funcall bind "diff" #'compare))))
