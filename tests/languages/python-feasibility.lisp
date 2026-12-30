;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Hand-lowered fixture only. No Python parser or runtime is loaded.
(load "languages/core.lisp")
(defpackage :python-probe (:use :cl :evergreen.core))
(in-package :python-probe)

;; Model just one mutable special-method slot on a type shared by
;; instances. Never bake its current contents into the compiled function.
(defstruct probe-type truth)
(defstruct probe-instance type)

(defun test-truth (x)
  (let ((answer (funcall (probe-type-truth (probe-instance-type x)) x)))
    (unless (member answer '(:true :false)) (error "non-boolean truth result"))
    answer))

(defun emit-choice ()
  ;; lambda fallback: lambda x: x or fallback
  (push (cons 'fallback 0) (builder-locals *body*))
  (closure 1
    (lambda ()
      (let ((dst (home)) (done (gensym))
            (truth (result :invoke (literal #'test-truth) 0)))
        (emit :copy dst 0)
        (emit :branch-eq truth (literal :true) done)
        (emit :copy dst (lexical-home 'fallback))
        (emit :label done)
        dst))))

(defun probe (*tier*)
  (let* ((*core-name* 'python-choice)
         (calls 0)
         (type (make-probe-type))
         (x (make-probe-instance :type type))
         (fallback (list :fallback))
         (choose (funcall (compile-body 1 #'emit-choice) fallback)))
    (dolist (value '(:false :true :invalid :false))
      (setf (probe-type-truth type)
            (lambda (self)
              (assert (eq x self))
              (incf calls)
              value))
      (egcl-ext:gc :full t)
      (let ((result (handler-case (funcall choose x)
                      (error (condition)
                        (unless (search "non-boolean truth result" (princ-to-string condition))
                          (error condition))
                        :invalid))))
        (format t "~A ~A ~D~%" *tier*
                (cond ((eq result x) "input") ((eq result fallback) "fallback")
                      ((eq result :invalid) "invalid") (t (error "identity lost")))
                calls)))))

(probe :t1)
(probe :t2)
