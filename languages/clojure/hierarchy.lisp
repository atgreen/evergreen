;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; The three indexes are ordinary persistent Clojure maps. Only the
;; global operations replace a shared root.
(defun make-hierarchy ()
  (map-literal (keyword-name "parents") (map-literal)
               (keyword-name "ancestors") (map-literal)
               (keyword-name "descendants") (map-literal)))

(defvar *global-hierarchy* (make-hierarchy))
(defvar *hierarchy-lock* (egcl-thread:make-mutex :name "egclj hierarchy"))

(defun hierarchy-index (h key)
  (lookup h (keyword-name key)))

(defun check-hierarchy (h)
  (dolist (key '("parents" "ancestors" "descendants"))
    (let ((index (hierarchy-index h key)))
      (unless (and (pmap-p index) (not (pmap-set-p index)))
        (error "expected a hierarchy")))))

(defun hierarchy-relations (h key tag)
  (let* ((index (hierarchy-index h key)) (result (lookup index tag)))
    (when (native-class-p tag)
      (cond ((equal key "descendants") (error "cannot enumerate descendants of a class"))
            ((equal key "parents")
             (let ((parent (native-class-parent tag)))
               (when parent (setf result (conj-one (or result (set-literal)) parent)))))
            (t
             ;; Tags attached to a superclass also apply to its subclasses.
             (loop for parent = (native-class-parent tag) then (native-class-parent parent)
                   while parent do
                     (setf result (conj-one (or result (set-literal)) parent))
                     (when (lookup index parent)
                       (setf result (union-sets result (lookup index parent))))))))
    result))

(defun derives-p (h child parent)
  (or (value-equal child parent)
      (has-entry (hierarchy-relations h "ancestors" child) parent)
      (and (pvec-p child) (pvec-p parent) (= (pvec-size child) (pvec-size parent))
           (loop for i below (pvec-size child)
                 always (derives-p h (vec-nth child i) (vec-nth parent i))))))

(defun hierarchy-link (index from to)
  (let ((old (lookup index from)))
    (map-put index from (if old (union-sets old to) to))))

(defun extend-hierarchy (h child parent)
  (let* ((parents (hierarchy-index h "parents"))
         (up (hierarchy-index h "ancestors"))
         (down (hierarchy-index h "descendants"))
         (lower (conj-one (or (lookup down child) (set-literal)) child))
         (upper (conj-one (or (lookup up parent) (set-literal)) parent)))
    ;; Every tag below the child can now reach every tag above the parent.
    (each-entry lower (lambda (tag ignored)
                        (declare (ignore ignored))
                        (setf up (hierarchy-link up tag upper))))
    (each-entry upper (lambda (tag ignored)
                        (declare (ignore ignored))
                        (setf down (hierarchy-link down tag lower))))
    (map-literal (keyword-name "parents") (hierarchy-link parents child (set-literal parent))
                 (keyword-name "ancestors") up (keyword-name "descendants") down)))

(defun derive-tag (h child parent)
  (check-hierarchy h)
  (unless (and (or (ident-p child) (native-class-p child)) (ident-p parent))
    (error "expected an identifier or class and a parent identifier"))
  (cond ((has-entry (lookup (hierarchy-index h "parents") child) parent) h)
        ((derives-p h parent child) (error "cyclic derivation"))
        ((has-entry (lookup (hierarchy-index h "ancestors") child) parent)
         (error "parent is already an ancestor"))
        (t (extend-hierarchy h child parent))))

(defun underive-tag (h child parent)
  (check-hierarchy h)
  (let ((parents (hierarchy-index h "parents")) (out (make-hierarchy)))
    (unless (has-entry (lookup parents child) parent) (return-from underive-tag h))
    ;; Rebuild from the remaining direct edges. A different path through
    ;; a diamond can keep an ancestor reachable after removing this edge.
    (each-entry parents
      (lambda (from targets)
        (each-entry targets
          (lambda (to ignored)
            (declare (ignore ignored))
            (unless (and (value-equal from child) (value-equal to parent))
              (setf out (extend-hierarchy out from to)))))))
    out))

(defun change-hierarchy (fn h-or-child child-or-parent parent supplied)
  (if supplied
      (funcall fn h-or-child child-or-parent parent)
      (progn
        (egcl-thread:with-mutex (*hierarchy-lock*)
          (setf *global-hierarchy* (funcall fn *global-hierarchy* h-or-child child-or-parent)))
        nil)))

(defun derive (h-or-child child-or-parent &optional (parent nil supplied))
  (unless (or supplied
              (and (or (native-class-p h-or-child) (name-namespace h-or-child))
                   (name-namespace child-or-parent)))
    (error "global derivation requires namespace-qualified tags"))
  (change-hierarchy #'derive-tag h-or-child child-or-parent parent supplied))

(defun underive (h-or-child child-or-parent &optional (parent nil supplied))
  (change-hierarchy #'underive-tag h-or-child child-or-parent parent supplied))

(defun isa (h-or-child child-or-parent &optional (parent nil supplied))
  (if (if supplied (derives-p h-or-child child-or-parent parent)
          (derives-p *global-hierarchy* h-or-child child-or-parent))
      :true :false))

(defun hierarchy-query (key)
  (lambda (h-or-tag &optional (tag nil supplied))
    (if supplied (hierarchy-relations h-or-tag key tag)
        (hierarchy-relations *global-hierarchy* key h-or-tag))))

(defun hierarchy-procedures (bind)
  (funcall bind "make-hierarchy" #'make-hierarchy)
  (funcall bind "derive" #'derive)
  (funcall bind "underive" #'underive)
  (funcall bind "isa?" #'isa)
  (dolist (key '("parents" "ancestors" "descendants"))
    (funcall bind key (hierarchy-query key))))
