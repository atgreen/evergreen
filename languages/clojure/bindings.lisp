;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun keyword-name (text)
  (intern text :evergreen.clojure.keywords))

(defun bind-vector-pattern (pattern slot)
  (let ((items (bindings pattern)) (index 0))
    (loop while items for item = (pop items) for value = (form-value item) do
      (cond ((eq value (keyword-name "as"))
             (unless (= 1 (length items)) (fail item "expected final :as name"))
             (bind-pattern (pop items) slot))
            ((eq value (clojure-name "&"))
             (unless items (fail item "expected rest binding"))
             (bind-pattern (pop items)
                           (result :invoke (literal #'remaining-items) slot (literal index)))
             (when (and items (not (eq (form-value (car items)) (keyword-name "as"))))
               (fail (car items) "only :as may follow rest binding")))
            (t (bind-pattern item
                             (result :invoke (literal #'item-at) slot (literal index) (literal nil)))
               (incf index))))))

(defun remaining-items (xs n)
  (loop with s = (as-seq xs) repeat n while s do (setf s (seq-next s))
        finally (return s)))

(defun binding-map (x)
  ;; Keyword arguments arrive in a variadic parameter as a sequence.
  (if (seq-p x)
      (let ((items (collect-items x)))
        (cond ((evenp (length items)) (build-map items nil))
              ((null (cdr items)) (car items))
              (t (conj-one (build-map (butlast items) nil) (car (last items))))))
      x))

(defun shorthand-binding (mode item)
  ;; :person/keys [age] and :keys [person/age] both introduce age.
  (let* ((id (form-value item))
         (prefix (name-namespace mode))
         (kind (unqualified-name mode))
         (keys-p (string= kind "keys"))
         (strings-p (string= kind "strs")))
    (unless (and (or (name-p id) (and keys-p (not prefix) (keyword-value-p id)))
                 (not (and (or prefix strings-p) (name-namespace id))))
      (fail item "invalid name in :~A binding" (symbol-name mode)))
    (let ((local (unqualified-name id)))
      (values (form (clojure-name local) (form-location item))
              (cond (strings-p local)
                    (prefix (make-name keys-p prefix local))
                    (t (make-name keys-p id)))))))

(defun bind-map-pattern (pattern slot)
  (let* ((items (map-form-items (form-value pattern)))
         (defaults (loop for (k v) on items by #'cddr
                         when (eq (form-value k) (keyword-name "or")) return v))
         (alias (loop for (k v) on items by #'cddr
                      when (eq (form-value k) (keyword-name "as")) return v))
         (map (result :invoke (literal #'binding-map) slot)))
    (when (and defaults (not (map-form-p (form-value defaults))))
      (fail defaults "expected map of defaults"))
    (when alias (bind-pattern alias map))
    (labels ((bind-one (local key)
               (let ((default (and defaults
                                   (loop for (name value) on (map-form-items (form-value defaults))
                                           by #'cddr
                                         when (eq (form-value name) (form-value local)) return value))))
                 (bind-pattern local (result :invoke (literal #'lookup) map key
                                             (if default (expression default) (literal nil)))))))
      (loop for (field key) on items by #'cddr for mode = (form-value field) do
        (cond ((member mode (list (keyword-name "as") (keyword-name "or"))))
              ((and (keyword-value-p mode)
                    (or (eq mode (keyword-name "strs"))
                        (member (unqualified-name mode) '("keys" "syms") :test #'string=)))
               (dolist (item (bindings key))
                 (multiple-value-bind (local lookup-key) (shorthand-binding mode item)
                   (bind-one local (literal lookup-key)))))
              (t (bind-one field (expression key))))))))

(defun bind-pattern (pattern slot)
  (let ((value (form-value pattern)))
    (cond ((name-p value) (push (cons value slot) (builder-locals *body*)))
          ((vector-form-p value) (bind-vector-pattern pattern slot))
          ((and (map-form-p value) (not (map-form-set-p value))) (bind-map-pattern pattern slot))
          (t (fail pattern "expected a binding name, vector or map")))))
