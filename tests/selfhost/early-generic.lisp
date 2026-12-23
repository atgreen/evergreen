;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defgeneric lookup-item (base path &key registered))
  (defmethod lookup-item ((base symbol) path &key registered)
    (if path (lookup-item path nil :registered registered) :absent))
  (defmethod lookup-item ((base string) path &key registered)
    (if registered (length base) :missing)))
(defmacro preloaded () (lookup-item nil "asdf" :registered t))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass box () ((item :accessor box-item :initarg :item)))
  (defgeneric measure (x))
  (defmethod measure (x) 10)
  (defmethod measure ((x box)) (+ (box-item x) (call-next-method))))
(eval-when (:compile-toplevel)
  (defparameter *saved-measure* #'measure)
  (defmethod measure ((x string)) 19)
  (defmethod measure ((x string)) 20))
(eval-when (:load-toplevel) (defmethod measure ((x symbol)) 30))
(defmacro snapshot ()
  (let ((b (make-instance 'box :item 2)))
    (setf (box-item b) 4)
    (list 'quote (list (funcall *saved-measure* "abc") (measure :x) (measure b)))))

;;; Standalone cold files have no resident compiler. A load form can
;;; already inspect methods, including a subclass declared in this file.
(defclass tagged-method (standard-method) ((tag :initform :ready :reader method-tag)))
(defgeneric tagged (x) (:method-class tagged-method) (:method ((x integer)) x))
(defparameter *saved-method* (find-method #'tagged nil (list (find-class 'integer))))

(defun main ()
  (values (preloaded) (lookup-item nil "uiop" :registered t) (snapshot)
          (list (typep #'measure 'generic-function)
                (eq *saved-method* (find-method #'tagged nil (list (find-class 'integer))))
                (method-tag *saved-method*))
          (list (measure "abc") (measure :x) (measure (make-instance 'box :item 7)))))
