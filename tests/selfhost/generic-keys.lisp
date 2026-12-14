;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Adapted from Evergreen's generic_accepts_union_of_method_keywords.
(defgeneric gk (x &key))
(defmethod gk :around (x &key verbose)
  (list verbose (call-next-method)))
(defmethod gk (x &rest args &key mode)
  (list mode args))
(defmethod gk ((x integer) &key (amount 1))
  (if (eql amount 0)
      (call-next-method x :mode :changed)
      (call-next-method)))
(defmethod gk ((x string) &key &allow-other-keys)
  (call-next-method))

(defgeneric maybe (x &optional y))
(defmethod maybe (x &optional (y 7 supplied)) (list y supplied))
(defgeneric extras (x &rest args))
(defmethod extras (x &rest args) args)
(defgeneric resource (x &key name))
(defmethod resource ((x stream) &key ((:name label) 3)) (list :stream label))
(defmethod resource ((x pathname) &rest arguments) (cons :path arguments))

;; A nonmatching row after the applicable method must not discard
;; the remaining keyword arguments before validation.
(defgeneric routed (x y &key))
(defmethod routed ((x string) y &key other) other)
(defmethod routed ((x integer) y &key mode) mode)
(defgeneric no-required (&key))
(defmethod no-required (&key (mode :default)) mode)

(defun unknown-key (fn)
  (handler-case (funcall fn :other 1) (error () :invalid)))

(defun main ()
  (values (gk 1 :verbose t :mode :fast :mode :slow)
          (gk 1 :amount 0)
          (handler-case (gk nil :amount 1) (error () :invalid))
          (gk "" :anything t)
          (gk nil :extra 2 :allow-other-keys t)
          (handler-case (gk nil :extra 2 :allow-other-keys nil :allow-other-keys t)
            (error () :invalid))
          (maybe nil) (maybe nil nil)
          (extras nil 1 2 3)
          (routed 1 nil :mode :ok)
          (handler-case (routed 1 nil :other 1) (error () :invalid))
          (no-required) (no-required :mode :ok)
          (unknown-key #'no-required)
          (resource (make-string-input-stream "") :name 42)
          (resource (pathname "foo") :name 43)))
