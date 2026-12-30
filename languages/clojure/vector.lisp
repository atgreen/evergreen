;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Each level consumes five bits of the index. An update copies only
;; the path down to the changed leaf, including when the root grows.
(defstruct (pvec (:constructor pvec (size shift root &optional metadata)))
  size shift root metadata)

(defun slot-index (index shift)
  (logand 31 (ash index (- shift))))

(defun vec-nth (v index)
  (unless (and (integerp index) (<= 0 index) (< index (pvec-size v)))
    (error "vector index ~A out of bounds" index))
  (loop with node = (pvec-root v)
        for shift from (pvec-shift v) downto 0 by 5
        do (setf node (svref node (slot-index index shift)))
        finally (return node)))

(defun vec-assoc (v index value)
  (unless (and (integerp index) (<= 0 index (pvec-size v)))
    (error "vector index ~A out of bounds" index))
  (labels ((replace-path (node shift)
             (let ((copy (if node (copy-seq node) (make-array 32 :initial-element nil)))
                   (slot (slot-index index shift)))
               (setf (svref copy slot)
                     (if (zerop shift) value (replace-path (svref copy slot) (- shift 5))))
               copy)))
    (let* ((shift (pvec-shift v)) (root (pvec-root v)))
      (when (= index (ash 32 shift))
        (let ((parent (make-array 32 :initial-element nil)))
          (setf (svref parent 0) root root parent)
          (incf shift 5)))
      (pvec (max (pvec-size v) (1+ index)) shift (replace-path root shift) (pvec-metadata v)))))

(defun make-vec (&rest items)
  (let ((v (pvec 0 0 nil)))
    (dolist (item items v)
      (setf v (vec-assoc v (pvec-size v) item)))))
