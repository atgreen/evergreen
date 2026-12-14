;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defvar *dynamic* :outer)

(defmacro compile-bindings ()
  (let ((k (make-symbol "TEMP")))
    (progv (list k 'missing) '(4)
      (setf (symbol-value k) (+ 1 (symbol-value k)))
      (list 'quote (list (symbol-value k) (boundp 'missing))))))

(defun look () *dynamic*)

(defun main ()
  (let ((k (make-symbol "LOCAL")) (seen nil) (order nil))
    (set k :global)
    (values
     (compile-bindings)
     (multiple-value-list
      (progv (progn (push 1 order) (list '*dynamic* k k))
             (progn (push 2 order) '(10 20 30 40))
        (setf (symbol-value k) 31)
        (values (look) (symbol-value k) order)))
     (list (look) (symbol-value k))
     (progv (list k '*dynamic*) '(nil)
       (list (boundp k) (symbol-value k) (boundp '*dynamic*)))
     (progv (list '*dynamic* k) (list (list 42) (list 37))
       (let ((result
               (catch :exit
                 (progv (list k '*dynamic*) '(8 9)
                   (unwind-protect
                        (progn
                          (dotimes (i 4) (make-array 8192))
                          (throw :exit (symbol-value k)))
                     (setf seen (look)))))))
         (list result seen (car (look)) (car (symbol-value k)))))
     (list (look) (symbol-value k))
     (progv (list k) '(5)
       (makunbound k)
       (boundp k))
     (symbol-value k)
     (multiple-value-list (progv nil nil (values))))))
