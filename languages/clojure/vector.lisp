;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Each level consumes five bits of the index. An update copies only
;; the path down to the changed leaf, including when the root grows.
(defstruct (pvec (:constructor pvec (size shift root &optional metadata entry-p)))
  size shift root metadata entry-p)

;; A nonempty subvec stores a window in place of the tree root. Flatten
;; nested windows so an indexed read always crosses at most one window.
(defstruct (vector-window (:constructor vector-window (source start))) source start)

(defun vector-tree-p (x)
  (and (pvec-p x) (not (vector-window-p (pvec-root x)))))

(defun subvector (v start &optional (end nil supplied))
  (unless (pvec-p v) (error "subvec expects a vector"))
  (flet ((index (x) (checked-integer (require-number x) -2147483648 2147483647)))
    (let ((lo (index start)) (hi (if supplied (index end) (pvec-size v)))
          (root (pvec-root v)))
      (unless (<= 0 lo hi (pvec-size v)) (error "subvec bounds out of range"))
      (cond ((= lo hi) (pvec 0 0 nil))
            ((vector-window-p root)
             (pvec (- hi lo) nil (vector-window (vector-window-source root)
                                                (+ (vector-window-start root) lo))))
            (t (pvec (- hi lo) nil (vector-window v lo)))))))

(defun slot-index (index shift)
  (logand 31 (ash index (- shift))))

(defun vector-index (key)
  ;; Vector keys accept integer and BigInt values but exclude Byte and
  ;; Short. nth instead casts its index before reading the collection.
  (when (or (integerp key) (big-int-p key)
            (and (small-int-p key) (eq (small-int-kind key) :int)))
    (narrow-integer key 32)))

(defun vec-nth (v index)
  (unless (and (integerp index) (<= 0 index) (< index (pvec-size v)))
    (error "vector index ~A out of bounds" index))
  (let ((root (pvec-root v)))
    (when (vector-window-p root)
      (incf index (vector-window-start root))
      (setf v (vector-window-source root))))
  (loop with node = (pvec-root v)
        for shift from (pvec-shift v) downto 0 by 5
        do (setf node (svref node (slot-index index shift)))
        finally (return node)))

(defun vec-assoc (v index value)
  (unless (and (integerp index) (<= 0 index (pvec-size v)))
    (error "vector index ~A out of bounds" index))
  (let ((root (pvec-root v)))
    (when (vector-window-p root)
      (let* ((start (vector-window-start root))
             (source (vec-assoc (vector-window-source root) (+ start index) value)))
        (return-from vec-assoc
          (pvec (max (pvec-size v) (1+ index)) nil (vector-window source start)
                (pvec-metadata v))))))
  (labels ((replace-path (node shift)
             (let ((slot (slot-index index shift))
                   (copy (cond ((null node) (make-array 32 :initial-element nil))
                               ;; vec can share an object array shorter than one leaf.
                               ((< (length node) 32)
                                (replace (make-array 32 :initial-element nil) node))
                               (t (copy-seq node)))))
               (setf (svref copy slot)
                     (if (zerop shift) value (replace-path (svref copy slot) (- shift 5))))
               copy)))
    (let* ((shift (pvec-shift v)) (root (pvec-root v)))
      (when (= index (ash 32 shift))
        (let ((parent (make-array 32 :initial-element nil)))
          (setf (svref parent 0) root root parent)
          (incf shift 5)))
      (pvec (max (pvec-size v) (1+ index)) shift (replace-path root shift) (pvec-metadata v)))))

(defun vec-pop (v)
  (when (zerop (pvec-size v)) (error "Can't pop empty vector"))
  (when (vector-window-p (pvec-root v))
    (return-from vec-pop
      (if (= 1 (pvec-size v)) (pvec 0 0 nil)
          (pvec (1- (pvec-size v)) nil (pvec-root v) (pvec-metadata v)))))
  ;; Prune the path to the last item without retaining the removed value.
  ;; At a power of 32 the remaining tree fits in the first child.
  (let ((index (1- (pvec-size v))) (shift (pvec-shift v)) (root (pvec-root v)))
    (labels ((trim-path (node level)
               (let* ((slot (slot-index index level))
                      (child (when (plusp level)
                               (trim-path (svref node slot) (- level 5)))))
                 (when (or child (plusp slot))
                   (let ((copy (copy-seq node)))
                     (setf (svref copy slot) child)
                     copy)))))
      (if (and (plusp shift) (= index (ash 1 shift)))
          (pvec index (- shift 5) (svref root 0) (pvec-metadata v))
          (pvec index shift (trim-path root shift) (pvec-metadata v))))))

(defun extend-vector (v &rest items)
  (dolist (item items v)
    (setf v (vec-assoc v (pvec-size v) item))))

(defun make-vec (&rest items)
  (apply #'extend-vector (pvec 0 0 nil) items))

;; Entries compare and hash like vectors. Updating one produces an
;; ordinary vector through vec-assoc, without the entry marker.
(defun entry-vector (key value)
  (let ((root (make-array 32 :initial-element nil)))
    (setf (svref root 0) key (svref root 1) value)
    (pvec 2 0 root nil t)))

(defun map-entry-p (x)
  (and (pvec-p x) (pvec-entry-p x)))

(defun entry-item (x index)
  (unless (map-entry-p x) (error "expected a map entry"))
  (vec-nth x index))
