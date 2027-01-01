;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; All aliases share this cell. Only the cell changes, so no update
;; can modify a tree that is still reachable through the original.
(defstruct (editable (:constructor editable (value))) value)

(defun make-transient (x)
  (unless (or (and (vector-tree-p x) (not (map-entry-p x)))
              (and (pmap-p x) (not (pmap-record x)) (not (sorted-collection-p x))))
    (error "transient expects an editable vector, map or set"))
  (editable (with-meta x nil)))

(defun transient-value (x)
  (unless (editable-p x) (error "expected a transient collection"))
  (or (editable-value x) (error "Transient used after persistent! call")))

(defun freeze-transient (x)
  (prog1 (transient-value x) (setf (editable-value x) nil)))

(defun transient-conj (&optional (x (make-transient (make-vec))) (item nil supplied))
  (when supplied
    (setf (editable-value x) (into-step (transient-value x) item)))
  x)

(defun transient-assoc (x key value &rest pairs)
  (setf (editable-value x) (put (transient-value x) key value))
  ;; In the variadic tail assoc! supplies nil for an unmatched final key.
  (loop for (k v) on pairs by #'cddr do
    (setf (editable-value x) (put (transient-value x) k v)))
  x)

(defun transient-remove (x keys set-p)
  (dolist (key keys x)
    (setf (editable-value x) (without-key (transient-value x) key set-p))))

(defun transient-pop (x)
  (let ((v (transient-value x)))
    (unless (pvec-p v) (error "pop! expects a transient vector"))
    (setf (editable-value x) (vec-pop v)))
  x)

(defun transient-procedures (bind)
  (funcall bind "transient" #'make-transient)
  (funcall bind "persistent!" #'freeze-transient)
  (funcall bind "conj!" #'transient-conj)
  (funcall bind "assoc!" #'transient-assoc)
  (funcall bind "pop!" #'transient-pop)
  (funcall bind "dissoc!" (lambda (x k &rest ks) (transient-remove x (cons k ks) nil)))
  (funcall bind "disj!" (lambda (x &rest ks) (transient-remove x ks t))))
