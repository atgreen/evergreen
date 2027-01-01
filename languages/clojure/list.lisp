;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Nil and the empty list are distinct values. Prepending allocates one
;; new node. Each older version remains reachable as a shared tail.
(defstruct (list-node (:constructor list-node (first rest size &optional metadata)))
  first rest size metadata)

(defun persistent-list-p (x)
  (or (eq x :empty) (list-node-p x)))

(defun list-size (xs)
  (if (eq xs :empty) 0 (list-node-size xs)))

(defun prepend (x xs)
  (let ((n (list-size xs)))
    (list-node x (if (zerop n) :empty xs) (1+ n) (and (list-node-p xs) (list-node-metadata xs)))))

(defun persistent-list (items)
  (let ((xs :empty))
    (dolist (item (reverse items) xs) (setf xs (prepend item xs)))))

(defun quoted-data (node)
  (let ((value (quoted-value node)))
    (if (and (form-metadata node) (or (name-p value) (pvec-p value) (pmap-p value) (seq-p value)))
        (with-meta value (form-metadata node))
        value)))

(defun quoted-value (node)
  (let ((x (form-value node)))
    (cond ((var-literal-p x) (var-literal-cell x))
          ((consp x) (persistent-list (mapcar #'quoted-data x)))
          ((vector-form-p x) (apply #'make-vec (mapcar #'quoted-data (vector-form-items x))))
          ((map-form-p x)
           (apply (if (map-form-set-p x) #'set-literal #'map-literal)
                  (mapcar #'quoted-data (map-form-items x))))
          (t x))))
