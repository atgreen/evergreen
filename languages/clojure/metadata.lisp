;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Symbols used by the compiler have stable identities. A tagged copy
;; points back to the original, including for macro-generated names.
(defun original-name (x)
  (or (get x 'original-name) x))

(defun tagged-name (x m)
  (let ((name (original-name x)))
    (if m
        (let ((copy (make-symbol (symbol-name name))))
          (setf (get copy 'original-name) name (get copy 'metadata) m)
          copy)
        name)))

;; The compiled function remains directly callable. A weak key lets
;; its extra metadata go when the forwarding closure becomes garbage.
(defvar *function-tags* (make-hash-table :test 'eq :weakness :key))
(defvar *variadic-branches* (make-hash-table :test 'eq :weakness :key))
(defvar *tag-lock* (egcl-thread:make-mutex :name "egclj function metadata"))

;; Keep the compiled rest body available to apply without retaining the
;; dispatch closure. Named bodies receive that closure as a hidden argument.
(defun register-variadic (fn minimum named body)
  (egcl-thread:with-mutex (*tag-lock*)
    (setf (gethash fn *variadic-branches*) (list minimum named body)))
  fn)

(defun variadic-branch (fn)
  (egcl-thread:with-mutex (*tag-lock*)
    (gethash (or (car (gethash fn *function-tags*)) fn) *variadic-branches*)))

(defun tagged-function (fn m)
  (egcl-thread:with-mutex (*tag-lock*)
    (let* ((previous (gethash fn *function-tags*))
           (original (if previous (car previous) fn))
           (copy (lambda (&rest args) (apply original args))))
      (setf (gethash copy *function-tags*) (cons original m))
      copy)))

(defun metadata (x)
  (cond ((consp x)
         ;; Var cells retain the qualified name even through aliases.
         (let* ((full (second x)) (slash (position #\/ full))
                (name (if slash (subseq full (1+ slash)) full)))
           (put (put (third x) (keyword-name "name") (clojure-name name))
                (keyword-name "ns") (find-namespace (clojure-name (subseq full 0 slash))))))
        ((name-p x) (get x 'metadata))
        ((functionp x)
         (egcl-thread:with-mutex (*tag-lock*) (cdr (gethash x *function-tags*))))
        ((or (atomic-ref-p x) (tx-ref-p x) (agent-p x))
         (ref-options-metadata (reference-options x)))
        ((pvec-p x) (pvec-metadata x))
        ((reified-p x) (reified-metadata x))
        ((pmap-p x) (pmap-metadata x))
        ((list-node-p x) (list-node-metadata x))
        ((view-p x) (view-metadata x))
        ((bounded-range-p x) (bounded-range-metadata x))
        ((repetition-p x) (repetition-metadata x))
        ((seq-pair-p x) (seq-pair-metadata x))
        ((deferred-p x) (deferred-metadata x))))

(defun with-meta (x m)
  ;; Only the collection header changes. All nodes that participate in
  ;; equality, hashing and lookup remain shared with the original value.
  (unless (or (null m) (and (pmap-p m) (not (pmap-set-p m))))
    (error "expected a metadata map or nil"))
  (cond ((name-p x) (tagged-name x m))
        ((functionp x) (tagged-function x m))
        ((reified-p x) (reified (reified-class x) (reified-functions x) m))
        ((map-entry-p x) (error "map entries do not support metadata"))
        ((pvec-p x)
         (if (eq m (pvec-metadata x)) x (pvec (pvec-size x) (pvec-shift x) (pvec-root x) m)))
        ((pmap-p x) (pmap (pmap-size x) (pmap-root x) (pmap-set-p x) m (pmap-record x)))
        ((eq x :empty) (if m (list-node nil nil 0 m) :empty))
        ((list-node-p x) (list-node (list-node-first x) (list-node-rest x) (list-size x) m))
        ((view-p x) (view (view-source x) (view-index x) m))
        ((bounded-range-p x)
         (bounded-range (bounded-range-start x) (bounded-range-end x) (bounded-range-step x) m))
        ((repetition-p x) (repetition (repetition-value x) (repetition-remaining x) m))
        ((seq-pair-p x)
         (seq-pair (seq-pair-first x) (seq-pair-rest x) m (seq-pair-chunk-size x)))
        ((deferred-p x)
         ;; Clojure realizes the head before attaching metadata. Sharing
         ;; the resulting sequence prevents a second run of the thunk.
         (if (eq m (deferred-metadata x)) x
             (let ((copy (deferred nil)))
               (setf (deferred-result copy) (as-seq x) (deferred-metadata copy) m)
               copy)))
        (t (error "value does not support metadata"))))
