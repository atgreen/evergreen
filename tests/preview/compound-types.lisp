;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun yes (x) (values x :extra))
  (defun forbidden (x) (error "Unexpected predicate call: ~A" x))
  (defun cases ()
    (list (typep :k '(or keyword (satisfies forbidden)))
          (typep :k '(and string (satisfies forbidden)))
          (typep 4 '(and (member 3 4 5) (not (eql 5)) (satisfies evenp)))
          (typep "a" '(satisfies symbolp))
          (typep :ok '(satisfies yes))
          (typep nil '(eql (error "data")))
          (typep (vector 1 2) '(simple-vector 2))
          (typep (vector 1 2) '(simple-vector 3))
          (typep (vector) '(simple-vector *))
          (typep "xx" '(simple-vector 2))
          (typep :x '(and)) (typep :x '(or)))))

(defmacro host-cases () (list 'quote (cases)))
(defun main ()
  (let ((calls 0))
    (values (host-cases) (cases)
            (typep (progn (setf calls (+ calls 1)) (vector 1 2))
                   '(or string (simple-vector 2)))
            (typep (progn (setf calls (+ calls 1)) nil) '(or))
            calls
            (multiple-value-list (typep 1 '(satisfies yes))))))
