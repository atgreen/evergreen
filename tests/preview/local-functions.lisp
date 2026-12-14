;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun next-step (x) (+ x 10))

(define-compiler-macro next-step (x) (list '+ x 10))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun writers ()
    (flet (((setf access) (v x) (+ v x)))
      (list (setf (access 1) 2) (funcall #'(setf access) 4 5)
            (eq (car (car (cdr '(function (setf access))))) 'setf)))))
(defmacro host-writers () (list 'quote (writers)))

(defun make-counter (n)
  (labels ((step-a (i)
             (if (eq i 0) (return-from step-a (values n :done)))
             (setf n (+ n 1))
             (step-b (- i 1)))
           (step-b (i) (funcall #'step-a i)))
    #'step-a))

(defun make-reader (text)
  (flet ((read-it () text)) #'read-it))

(defun captured-string (n)
  (let ((reader (make-reader (if (eq n 0) nil (make-string 5 :initial-element #\k)))))
    (dotimes (i 6) (make-array 8192))
    (funcall reader)))

(defun main ()
  (let ((fn (make-counter 2)) (x 0) (reader (make-reader (format nil "keep~D" 7))))
    (make-array 8192)
    (make-array 8192)
    (values
     (host-writers) (writers) (funcall reader)
     (multiple-value-list (funcall fn 3))
     (multiple-value-list (apply fn '(2)))
     (flet ((next-step (x) (+ 1 (next-step x))))
       (list (next-step 1) (apply #'next-step '(2)) (funcall 'next-step 3)))
     (labels ((next-step (x) (+ x 1)))
       (macrolet ((next-step (x) (list '+ x 2))) (next-step 4)))
     (macrolet ((next-step (x) (list '+ x 2)))
       (flet ((next-step (x) (+ x 1))) (next-step 4)))
     (let ((order 0))
       (flet (((setf access) (value obj)
                (return-from access (list value obj order))))
         (list (setf (access (setf order 1)) (setf order (+ 1 order)))
               (funcall #'(setf access) 9 8))))
     (ecase (progn (setf x (+ x 1)) nil) (nil :empty) ((nil t) :hit))
     x
     (ecase :empty (:empty))
     (handler-case (ecase :other (nil 1) ((nil :ok) 2) (t 3))
       (type-error (c) (list (type-error-datum c) (type-error-expected-type c)))))))
