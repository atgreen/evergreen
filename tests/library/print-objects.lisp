;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Structures print as #S(...), standard objects and classes as #<...>,
;;; and a user's PRINT-OBJECT method is honoured, also when nested.
(progn (defstruct print-test-s a (b "two") (c '(1 2)))
       (defclass print-test-plain () ((v :initarg :v)))
       (defclass print-test-custom () ((v :initarg :v)))
       (defmethod print-object ((o print-test-custom) s) (format s "#<CUSTOM ~A>" (slot-value o 'v)))
       t)
(prin1-to-string (make-print-test-s :a 1))
(princ-to-string (make-print-test-s :a 1))
(prin1-to-string (list (make-print-test-s :a (make-print-test-s)) (make-instance 'print-test-custom :v 8)))
(format nil "~A ~S" (make-instance 'print-test-custom :v 9) (make-instance 'print-test-custom :v 10))
(let ((text (prin1-to-string (make-instance 'print-test-plain)))) (subseq text 0 (position #\Space text)))
(subseq (prin1-to-string (find-class 'print-test-plain)) 0 16)
(handler-case (let ((*print-readably* t)) (prin1-to-string (make-instance 'print-test-plain)))
  (print-not-readable () :not-readable))
