;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (special *dynamic*))

(defun counter-pair (x)
  (values (lambda (&optional (step 1)) (setf x (+ x step)))
          #'(lambda () x)))

(defun factory (x)
  (lambda (y)
    (lambda (&key (z x))
      (setf x (+ x 1))
      (values x y z))))

(defun main ()
  (multiple-value-bind (increment read-back) (counter-pair 5)
    (let* ((other (counter-pair 20))
           (creator (factory 10)) (a (funcall creator 1)) (b (funcall creator 2))
           (x 7) (reader (lambda () x)) (writer (lambda (n) (setf x n))))
      (values (functionp increment) (funcall increment) (funcall read-back)
              (apply increment '(4)) (funcall other) (funcall read-back)
              (multiple-value-list (funcall a)) (multiple-value-list (funcall b :z 4))
              (multiple-value-list (funcall a))
              (+ x (funcall writer 30)) x (setf x 17) (funcall reader)
              (let ((x 90)) (funcall (lambda (x) (+ x (funcall reader))) x))
              ((lambda (n) (+ n 1)) 9)
              (funcall #'(lambda () 23))))))

(defun control ()
  (let ((trace 0) (i 0) (callback nil))
    (values
     (multiple-value-list
      (block done
        (let ((exit (lambda (x) (return-from done (values x 5)))))
          (unwind-protect (funcall exit 42) (setf trace (+ trace 1))))))
     trace
     (progn
       (tagbody
          (setf callback (lambda () (go finish)))
        again
          (setf i (+ i 1))
          (if (eq i 3) (funcall callback))
          (go again)
        finish)
       i)
     (let* ((*dynamic* 30) (get-it (lambda () *dynamic*)))
       (let ((*dynamic* 45)) (funcall get-it))))))

(defun expired ()
  (let ((exit (block here (lambda () (return-from here 4)))))
    (funcall exit)))

(defun lexical ()
  (let ((x 1) (y 5))
    (symbol-macrolet ((alias x))
      (macrolet ((total () '(+ alias y)))
        (let ((f (lambda () (total))))
          (setf x 12)
          (funcall f))))))

(defun callbacks ()
  (let ((sum 0))
    (values (map 'list (lambda (n) (setf sum (+ sum n))) '(1 2 3))
            sum (find-if (lambda (x) (eq x sum)) '(3 6 9)))))

(defun pressure ()
  (let* ((item nil) (reader (lambda () item))
         (writer (lambda (value) (setf item value))))
    (dotimes (i 6) (make-array 8192))
    (funcall writer (cons 11 19))
    (dotimes (i 6) (make-array 8192))
    (values (car (funcall reader)) (cdr item))))

(defun share (item)
  (values (lambda (new) (setf item new)) (lambda () item)))

(defun restore (f) (funcall f))

(defun iteration ()
  (let ((functions nil))
    (dotimes (i 4)
      (let ((saved i))
        (setf functions (cons (lambda () saved) functions))))
    (map 'list #'restore functions)))

(defun escape (leave)
  (let ((exit (lambda () (return-from escape (values 8 9)))))
    (if leave (funcall exit) (values 1 2))))

(defun implicit ()
  (values (multiple-value-list (escape nil)) (multiple-value-list (escape t))))
