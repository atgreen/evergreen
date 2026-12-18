;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let* ((n 3)
         (v (make-array n :fill-pointer (setf n 0) :initial-element n
                          :adjustable (setf n 1)))
         (alias v)
         (full (make-array 1 :fill-pointer t :initial-element :old))
         (fixed (make-array 4 :adjustable t)))
    (values (length v) (array-total-size v) (aref v 2) n
            (simple-vector-p v) (array-has-fill-pointer-p v) (adjustable-array-p v)
            (array-has-fill-pointer-p fixed) (length fixed)
            (vector-push :a v) (setf (aref v 2) :c)
            (setf (fill-pointer v) 3) (vector-push :full v)
            (vector-push-extend :d v 5) (array-total-size alias)
            (eq v alias) (aref alias 0) (aref alias 2) (vector-pop alias)
            (funcall #'fill-pointer v) (adjustable-array-p full)
            (vector-pop full) (vector-push-extend :new full) (aref full 0))))

(defun install-child (v)
  (setf (aref v 1) (vector :live))
  nil)

(defun pressure ()
  (let ((v (make-array 0 :adjustable t :fill-pointer 0))
        (b (make-array 1 :element-type '(unsigned-byte 8) :initial-element 254
                         :adjustable t :fill-pointer t)))
    (vector-push-extend v v)
    ;; Cross the allocation budget during copying, then store a young
    ;; object into promoted backing and grow again after collection.
    (vector-push-extend nil v 8192)
    (make-array 8192)
    (make-array 8192)
    (install-child v)
    (make-array 8192)
    (make-array 8192)
    (setf (fill-pointer v) (array-total-size v))
    (vector-push-extend b v)
    (vector-push-extend 255 b 65536)
    (make-array 8192)
    (make-array 8192)
    (values (eq v (aref v 0)) (svref (aref v 1) 0)
            (eq b (aref v 8193)) (length v)
            (typep b '(vector (unsigned-byte 8))) (aref b 0) (aref b 1)
            (length b) (array-total-size b))))

(defun bad-fill () (make-array 1 :fill-pointer 2))
(defun bad-set () (setf (fill-pointer (make-array 1 :fill-pointer 0)) -1))
(defun missing () (fill-pointer (make-array 2 :adjustable t)))
(defun full () (vector-push-extend 1 (make-array 0 :fill-pointer t)))
(defun bad-svref () (svref (make-array 1 :fill-pointer t) 0))
(defun bad-byte ()
  (vector-push-extend 256 (make-array 0 :adjustable t :fill-pointer 0
                                       :element-type '(unsigned-byte 8))))

(defun hide-child (v)
  ;; Return before collecting so only the slot on the second card keeps
  ;; the fresh string and its enclosing vector reachable. Allocate just
  ;; that string so formatter initialization cannot affect move counts.
  (let ((child (make-string 5)))
    (setf (char child 0) #\l (char child 1) #\i (char child 2) #\v
          (char child 3) #\e (char child 4) #\7)
    (setf (aref v 63) (vector child)))
  nil)

(defun hidden-child ()
  (let ((v (make-array 64 :adjustable t :fill-pointer 0)))
    (make-array 8192)
    (make-array 8192)
    (hide-child v)
    (make-array 8192)
    (make-array 8192)
    (make-array 8192)
    (values (length v) (setf (fill-pointer v) 64)
            (svref (vector-pop v) 0) (length v))))

;; Match the collections with only the image and path strings live.
(defun string-control ()
  (make-array 8192)
  (make-array 8192)
  (make-array 8192)
  (make-array 8192)
  (make-array 8192)
  nil)
