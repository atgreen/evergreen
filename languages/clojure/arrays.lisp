;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Arrays have identity and mutable slots. Keep them distinct from both
;; persistent vectors and the host's vectors used for other runtime data.
(defstruct (native-array (:constructor native-array (kind data))) kind data)
(defstruct opaque-object)

(defun array-storage (x)
  (unless (native-array-p x) (error "expected an array"))
  (native-array-data x))

(defun array-index (x)
  (checked-integer x -2147483648 2147483647))

(defun narrow-integer (x bits)
  ;; Number.intValue and longValue wrap integers but clamp floating input.
  (let* ((bound (ash 1 (1- bits))) (n (require-number x)))
    (cond ((eq (float-special n) :nan) 0)
          ((floatp n) (truncate (max (- bound) (min (1- bound) n))))
          (t (- (mod (+ (truncate n) bound) (* 2 bound)) bound)))))

(defun array-element (x index)
  (let ((data (array-storage x)) (i (array-index index)))
    (unless (<= 0 i (1- (length data))) (error "array index ~A out of bounds" i))
    (svref data i)))

(defun array-get (x index &rest more)
  (setf x (array-element x index))
  (dolist (i more x) (setf x (array-element x i))))

(defun array-set (x index value &rest more)
  ;; Intermediate indices select the array to edit. The last argument
  ;; alone is a value, even when it happens to be another array.
  (dolist (next more)
    (setf x (array-element x index) index value value next))
  (let ((data (array-storage x)) (i (array-index index)))
    (unless (<= 0 i (1- (length data))) (error "array index ~A out of bounds" i))
    (setf (svref data i) value)))

(defun object-array-from (xs)
  (native-array :object (coerce (collect-items xs) 'simple-vector)))

(defun object-array (x)
  (if (numeric-value-p x)
      (let ((n (array-index x)))
        (when (minusp n) (error "negative array size"))
        (native-array :object (make-array n :initial-element nil)))
      (object-array-from x)))

(defun array-procedures (bind)
  (funcall bind "Object." #'make-opaque-object)
  (funcall bind "object-array" #'object-array)
  (funcall bind "to-array" (lambda (x)
                             (if (and (native-array-p x) (eq (native-array-kind x) :object))
                                 x (object-array-from x))))
  (funcall bind "alength" (lambda (x) (length (array-storage x))))
  (funcall bind "aget" #'array-get)
  (funcall bind "aset" #'array-set)
  (funcall bind "aclone" (lambda (x)
                           (let ((data (array-storage x)))
                             (native-array (native-array-kind x) (copy-seq data))))))
