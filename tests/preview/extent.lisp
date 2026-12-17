;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun prefix (x &rest xs)
  (declare (dynamic-extent xs))
  (values x (car xs) (car (cdr xs))))

(defun pair (x y)
  (let ((p (cons x y)))
    (declare (dynamic-extent p))
    (setq x 99 y 88)
    (values (car p) (cdr p))))

(defun local (x y)
  (flet ((add (a) (return-from add (+ x a))))
    (declare (dynamic-extent (function add)))
    (add y)))

(defun closed (x y)
  (let ((f #'(lambda (a) (setq x (+ x a)) (values x a))))
    (declare (dynamic-extent f))
    (funcall f y)))

(defun observe (p q) (values (eq p q) (car q)))
(defun opaque (x)
  (let ((p (cons x nil)))
    (declare (dynamic-extent p))
    (observe p p)))

(defun heat-opaque (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (multiple-value-bind (same value) (opaque i)
        (incf sum (if same value -1))))))

(defun replace-rest (&rest xs)
  (declare (dynamic-extent xs))
  (setq xs (cons 17 nil))
  (car xs))

(defun protected-pair (x)
  (let ((p (cons (cons x nil) (cons 2 nil))))
    (declare (dynamic-extent p))
    (catch 'done
      (unwind-protect (throw 'done (car (car p)))
        (cons (cdr p) nil)))))

(defun captured (&rest xs)
  (declare (dynamic-extent xs))
  (let ((f #'(lambda () (car xs))))
    (funcall f)))

(defun wide ()
  (let ((args nil))
    (dotimes (i 257) (setq args (cons i args)))
    (apply #'prefix args)))

(defun inferred (n &rest xs)
  (let* ((args (if n xs xs))
         (p (if n (cons (car args) n) (cons 0 0)))
         (q p)
         (sum 0))
    (dotimes (i n (values sum (cdr p)))
      (setq sum (+ sum (car q))))))

(defun join (flag x y)
  (let* ((p (if flag (cons x y) (cons y x)))
         (alias p))
    (values (car alias) (cdr p))))

(defun rotate (n)
  (let ((p (cons 0 1)))
    (dotimes (i n (values (car p) (cdr p)))
      (setq p (cons (cdr p) (+ (car p) (cdr p)))))))

(defun main ()
  (multiple-value-call #'list
    (prefix 1) (prefix 1 2) (prefix 1 2 3 4 5 6 7 8)
    (pair 4 5) (local 4 5) (closed 4 5) (opaque 4) (replace-rest 1 2)
    (protected-pair 11) (captured 12 13) (wide)
    (join t 4 5) (join nil 4 5) (rotate 10)))

(defun partial (n step expose)
  (let* ((p (cons step n)) (alias p) (sum 0))
    (dotimes (i n) (setq sum (+ sum (car p))))
    (if (eq expose 1) (values p alias sum) (+ sum (cdr alias)))))

(defun partial-call (x expose)
  (let ((p (cons x nil)))
    (if (eq expose 1) (observe p p) (car p))))

(defun partial-identity (n step)
  (multiple-value-bind (a b total) (partial n step 1)
    (values (eq a b) (car a) (cdr b) total)))
