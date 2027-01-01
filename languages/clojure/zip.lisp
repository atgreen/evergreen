;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; A location is ordinary Clojure data. Keep the callbacks in metadata
;; so equality of locations depends only on the node and its path.
(defun zipper (branch children make-node root)
  (with-meta (make-vec root nil)
    (map-literal (keyword-name "zip/branch?") branch
                 (keyword-name "zip/children") children
                 (keyword-name "zip/make-node") make-node)))

(defun vector-zip (root)
  (zipper (lambda (x) (if (pvec-p x) :true :false)) #'as-seq
          (lambda (node xs) (with-meta (seq-into (make-vec) xs) (metadata node))) root))

(defun seq-zip (root)
  (zipper (lambda (x) (if (seq-p x) :true :false)) #'identity
          (lambda (node xs) (with-meta xs (metadata node))) root))

(defun xml-zip (root)
  (let ((content (keyword-name "content")))
    (zipper (lambda (x) (if (stringp x) :false :true))
            (lambda (x) (as-seq (lookup x content)))
            (lambda (node xs) (put node content (when xs (seq-into (make-vec) xs)))) root)))

(defun zip-node (loc) (lookup loc 0))
(defun zip-context (loc) (lookup loc 1))
(defun zip-field (loc key) (lookup (zip-context loc) (keyword-name key)))
(defun zip-path (loc) (zip-field loc "pnodes"))
(defun zip-lefts (loc) (as-seq (zip-field loc "l")))
(defun zip-rights (loc) (zip-field loc "r"))
(defun zip-end-p (loc) (eq (zip-context loc) (keyword-name "end")))

(defun zip-callback (loc key)
  (call-target (lookup (metadata loc) (keyword-name key))))

(defun zip-branch (loc)
  (funcall (zip-callback loc "zip/branch?") (zip-node loc)))

(defun zip-children (loc)
  (when (member (zip-branch loc) '(nil :false)) (error "called children on a leaf node"))
  (funcall (zip-callback loc "zip/children") (zip-node loc)))

(defun zip-make-node (loc node children)
  (funcall (zip-callback loc "zip/make-node") node children))

(defun zip-location (loc node path)
  (with-meta (make-vec node path) (metadata loc)))

(defun zip-down (loc)
  (unless (member (zip-branch loc) '(nil :false))
    (let ((children (zip-children loc)))
      (unless (member children '(nil :false))
        (let ((xs (as-seq children)))
          (zip-location loc (seq-head xs)
                        (map-literal (keyword-name "l") (make-vec)
                                     (keyword-name "r") (seq-next xs)
                                     (keyword-name "pnodes")
                                     (extend-vector (or (zip-path loc) (make-vec)) (zip-node loc))
                                     (keyword-name "ppath") (zip-context loc))))))))

(defun zip-up (loc)
  (let ((parents (zip-path loc)))
    (when parents
      (zip-location loc (stack-peek parents) (zip-field loc "ppath")))))

(defun zip-sibling (loc node left right)
  (zip-location loc node (assoc-items (zip-context loc) (keyword-name "l") left
                                      (keyword-name "r") right)))

(defun zip-right (loc)
  (let ((xs (as-seq (zip-rights loc))))
    (when xs
      (zip-sibling loc (seq-head xs) (extend-vector (zip-field loc "l") (zip-node loc))
                   (seq-next xs)))))

(defun zip-left (loc)
  (let ((left (zip-field loc "l")))
    (when (as-seq left)
      (zip-sibling loc (stack-peek left) (vec-pop left) (seq-cons (zip-node loc) (zip-rights loc))))))

(defun zip-extreme (loc step)
  (loop for cursor = loc then neighbor
        for neighbor = (funcall step cursor)
        unless neighbor return cursor))

(defun zip-rightmost (loc) (zip-extreme loc #'zip-right))
(defun zip-leftmost (loc) (zip-extreme loc #'zip-left))
(defun zip-root (loc) (zip-node (zip-extreme loc #'zip-up)))

(defun zip-next (loc)
  (cond ((zip-end-p loc) loc)
        ((zip-down loc))
        (t (loop with parent for cursor = loc then parent
                 for sibling = (zip-right cursor)
                 when sibling return sibling
                 do (setf parent (zip-up cursor))
                 unless parent return (make-vec (zip-node cursor) (keyword-name "end"))))))

(defun zip-deepest (loc)
  (loop for cursor = loc then (zip-rightmost child)
        for child = (zip-down cursor) unless child return cursor))

(defun zip-prev (loc)
  (let ((left (zip-left loc)))
    (if left (zip-deepest left) (zip-up loc))))

(defun zip-procedures (bind)
  (funcall bind "zipper" #'zipper)
  (funcall bind "vector-zip" #'vector-zip)
  (funcall bind "seq-zip" #'seq-zip)
  (funcall bind "xml-zip" #'xml-zip)
  (funcall bind "node" #'zip-node)
  (funcall bind "path" #'zip-path)
  (funcall bind "branch?" #'zip-branch)
  (funcall bind "children" #'zip-children)
  (funcall bind "make-node" #'zip-make-node)
  (funcall bind "down" #'zip-down)
  (funcall bind "up" #'zip-up)
  (funcall bind "left" #'zip-left)
  (funcall bind "right" #'zip-right)
  (funcall bind "lefts" #'zip-lefts)
  (funcall bind "rights" #'zip-rights)
  (funcall bind "leftmost" #'zip-leftmost)
  (funcall bind "rightmost" #'zip-rightmost)
  (funcall bind "root" #'zip-root)
  (funcall bind "next" #'zip-next)
  (funcall bind "prev" #'zip-prev)
  (funcall bind "end?" (lambda (loc) (if (zip-end-p loc) :true :false))))
