;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun bad-predicate (op value) (handler-case (funcall op value '(a b)) (type-error (c) (list (eql value (type-error-datum c)) (typep value (type-error-expected-type c))))))
(loop for fn in (list #'every #'some #'notany #'notevery) collect (bad-predicate fn 42))
(defun bad-sequence (op fn items) (handler-case (funcall op fn items) (type-error (c) (not (typep (type-error-datum c) (type-error-expected-type c))))))
(list (bad-sequence #'every #'identity '(a b . 42)) (bad-sequence #'some #'null '(1 2 . 3)))
