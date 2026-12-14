;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct (point (:constructor) (:constructor point (y x)))
  (x 1 :type fixnum) y (scale 3 :read-only t))
(defun point-type (p) (typep p 'point))
(defstruct (pixel (:include point (x 2 :type (integer 0 5)))) color)
(defstruct empty)

(defun main ()
  (let* ((p (make-pixel :color :red :y 42))
         (copy (copy-point p))
         (other (point 8 9)))
    (values (point-p p) (point-type copy) (pixel-p other) (point-p nil) (pixel-p copy)
            (point-x p) (setf (point-x p) 4) (pixel-x p)
            (pixel-x copy) (pixel-color copy) (point-y copy)
            (point-x other) (point-y other) (point-scale (make-point))
            (empty-p (copy-empty (make-empty))))))

(defun order-test ()
  (let* ((a (make-point)) (b (point 2 3)) (current a))
    (values (setf (point-x current) (progn (setf current b) 9))
            (point-x a) (point-x b))))

(defun invalid () (point-x (make-empty)))
(defun invalid-write () (setf (point-x (make-pixel)) 6))
(defun invalid-init () (make-point :x nil))

(defstruct (token (:predicate nil) (:copier nil)) value)
(defun explicit-writer ()
  (let ((obj (make-token :value 7)))
    (values (typep obj 'token)
            (funcall #'(setf token-value) 0 obj)
            (token-value obj))))
