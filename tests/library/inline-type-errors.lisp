;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Type and argument-list errors that used to end the process signal
;;; conditions a handler can catch, with the offending datum.
(defun inline-type-datum (thunk)
  (handler-case (funcall thunk) (type-error (e) (list :type-error (type-error-datum e)))))
(inline-type-datum (lambda () (rplaca (funcall (lambda () 5)) 1)))
(inline-type-datum (lambda () (rplacd (funcall (lambda () 'a)) 1)))
(inline-type-datum (lambda () (setf (car (funcall (lambda () 5))) 1)))
(inline-type-datum (lambda () (setf (cdr (funcall (lambda () nil))) 1)))
(inline-type-datum (lambda () (length (funcall (lambda () 5)))))
(inline-type-datum (lambda () (make-array (funcall (lambda () -1)))))
(inline-type-datum (lambda () (make-string (funcall (lambda () -1)))))
(list (length "abc") (length #(1 2)) (length (make-array 3 :adjustable t)) (length #*101)
      (length '(1 2)) (length (make-array 4 :element-type '(unsigned-byte 8)))
      (length (make-array 5 :fill-pointer 2)))
(let ((x (list 1 2 3))) (list (setf (car x) 'a) (setf (cdr (cdr x)) '(z)) (setf (nth 1 x) 'b) x))
(handler-case (sublis nil 'a :test) (program-error () :program-error))
(handler-case (funcall (lambda (&key a) a) :b 1) (program-error () :program-error))
(handler-case (funcall (lambda (&key a) a) :a) (program-error () :program-error))
(handler-case (eval '(car)) (program-error () :program-error))
(handler-case (destructuring-bind (a b) (list 1) (list a b)) (program-error () :program-error))
;; A collection inside the handler must update the suspended frame's homes:
;; the handler's transfer resumes this same frame.
(let ((keep (list 1 2 3)) (v (vector 'a 'b)))
  (handler-bind ((type-error (lambda (c) (declare (ignore c))
                               (let ((l nil)) (dotimes (i 200000) (push (make-list 3) l)) (length l)))))
    (handler-case (length (funcall (lambda () 5)))
      (type-error () (list (reverse keep) (svref v 1))))))
(loop repeat 300 count (handler-case (length (funcall (lambda () 'x))) (type-error () t)))
