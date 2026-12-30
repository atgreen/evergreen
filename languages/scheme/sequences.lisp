;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Each callback goes through the same dispatcher as a direct Scheme
;; application. A continuation can retain the input cursors and partial
;; answer at any iteration, so neither may be destructively advanced.
(defun sequence-operation (kind collect)
  (lambda (fn first &rest rest)
    (let ((inputs (cons first rest)))
      (labels ((advance (cursors reversed)
                 (cond ((some #'null cursors)
                        (if collect (coerce (reverse reversed) kind) +unspecified+))
                       (t
                        (push-next
                         (lambda (value)
                           (advance (mapcar #'cdr cursors)
                                    (when collect (cons value reversed)))))
                        (transfer fn (mapcar #'car cursors))))))
        (advance (if (eq kind 'list) inputs
                     (mapcar (lambda (seq)
                               (unless (typep seq kind) (error "unexpected sequence type"))
                               (coerce seq 'list))
                             inputs))
                 nil)))))

(defun sequence-procedures (bind)
  (dolist (entry '(("map" "for-each" list)
                   ("vector-map" "vector-for-each" simple-vector)
                   ("string-map" "string-for-each" string)))
    (funcall bind (first entry) (sequence-operation (third entry) t))
    (funcall bind (second entry) (sequence-operation (third entry) nil)))
  (funcall bind "length" #'length)
  (funcall bind "reverse" #'reverse)
  (funcall bind "cadr" #'cadr)
  (funcall bind "cddr" #'cddr)
  (funcall bind "null?" (lambda (x) (boolean-value (null x))))
  (funcall bind "pair?" (lambda (x) (boolean-value (consp x))))
  (funcall bind "set-cdr!" (lambda (x v) (rplacd x v) +unspecified+))
  (funcall bind "set-car!" (lambda (x v) (rplaca x v) +unspecified+))
  (funcall bind "make-list" (lambda (n &optional (x +unspecified+))
                              (make-list n :initial-element x)))
  (funcall bind "list-set!" (lambda (xs i v)
                              (setf (nth i xs) v) +unspecified+))
  (funcall bind "make-vector" (lambda (n &optional (x +unspecified+))
                                (make-array n :initial-element x)))
  (funcall bind "vector" #'vector)
  (funcall bind "vector-ref" #'svref)
  (funcall bind "vector-set!" (lambda (xs i v)
                                (setf (svref xs i) v) +unspecified+)))
