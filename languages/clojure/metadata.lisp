;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun metadata (x)
  (cond ((consp x) (third x))
        ((pvec-p x) (pvec-metadata x))
        ((pmap-p x) (pmap-metadata x))
        ((list-node-p x) (list-node-metadata x))
        ((view-p x) (view-metadata x))
        ((seq-pair-p x) (seq-pair-metadata x))
        ((deferred-p x) (deferred-metadata x))))

(defun with-meta (x m)
  ;; Only the collection header changes. All nodes that participate in
  ;; equality, hashing and lookup remain shared with the original value.
  (unless (or (null m) (and (pmap-p m) (not (pmap-set-p m))))
    (error "expected a metadata map or nil"))
  (cond ((pvec-p x)
         (if (eq m (pvec-metadata x)) x (pvec (pvec-size x) (pvec-shift x) (pvec-root x) m)))
        ((pmap-p x) (pmap (pmap-size x) (pmap-root x) (pmap-set-p x) m))
        ((eq x :empty) (if m (list-node nil nil 0 m) :empty))
        ((list-node-p x) (list-node (list-node-first x) (list-node-rest x) (list-size x) m))
        ((view-p x) (view (view-source x) (view-index x) m))
        ((seq-pair-p x) (seq-pair (seq-pair-first x) (seq-pair-rest x) m))
        ((deferred-p x)
         ;; Clojure realizes the head before attaching metadata. Sharing
         ;; the resulting sequence prevents a second run of the thunk.
         (if (eq m (deferred-metadata x)) x
             (let ((copy (deferred nil)))
               (setf (deferred-result copy) (as-seq x) (deferred-metadata copy) m)
               copy)))
        (t (error "value does not support metadata"))))
