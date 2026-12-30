;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Nil and the empty list are distinct values. Prepending allocates one
;; new node. Each older version remains reachable as a shared tail.
(defstruct (list-node (:constructor list-node (first rest size))) first rest size)

(defun persistent-list-p (x)
  (or (eq x :empty) (list-node-p x)))

(defun list-size (xs)
  (if (eq xs :empty) 0 (list-node-size xs)))

(defun prepend (x xs)
  (list-node x xs (1+ (list-size xs))))

(defun persistent-list (items)
  (let ((xs :empty))
    (dolist (item (reverse items) xs) (setf xs (prepend item xs)))))

(defun sequential-p (x)
  (or (persistent-list-p x) (pvec-p x)))

(defun ordered-size (x)
  (if (pvec-p x) (pvec-size x) (list-size x)))

(defun ordered-cursor (x)
  ;; Each cursor consumes one element per call. Stop at ordered-size,
  ;; since nil can itself be an element.
  (if (pvec-p x)
      (let ((index 0))
        (lambda () (prog1 (vec-nth x index) (incf index))))
      (lambda () (prog1 (list-node-first x) (setf x (list-node-rest x))))))

(defun ordered-equal (x y)
  (and (sequential-p y) (= (ordered-size x) (ordered-size y))
       (let ((a (ordered-cursor x)) (b (ordered-cursor y)))
         (loop repeat (ordered-size x) always (value-equal (funcall a) (funcall b))))))

(defun quoted-data (node)
  (let ((x (form-value node)))
    (cond ((consp x) (persistent-list (mapcar #'quoted-data x)))
          ((vector-form-p x) (apply #'make-vec (mapcar #'quoted-data (vector-form-items x))))
          ((map-form-p x)
           (apply (if (map-form-set-p x) #'set-literal #'map-literal)
                  (mapcar #'quoted-data (map-form-items x))))
          (t x))))
