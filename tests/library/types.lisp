;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun ty (x type) (typep x type))
(list (ty 5 'integer) (ty 5 'fixnum) (ty 1/2 'rational) (ty 1/2 'integer) (ty 5 'number) (ty 'a 'number))
(list (ty 3 '(integer 0 5)) (ty 6 '(integer 0 5)) (ty -1 '(integer 0 *)) (ty 5 '(integer (0) (6))) (ty 0 '(integer (0) 6)))
(list (ty 3 '(mod 4)) (ty 4 '(mod 4)) (ty 255 '(unsigned-byte 8)) (ty 256 '(unsigned-byte 8)) (ty -128 '(signed-byte 8)) (ty 128 '(signed-byte 8)))
(list (ty nil 'null) (ty nil 'list) (ty nil 'boolean) (ty :k 'keyword) (ty 'k 'keyword) (ty 'k 'symbol))
(list (ty 1 '(or string integer)) (ty "s" '(or string integer)) (ty 'a '(or string integer)) (ty 2 '(and integer (satisfies evenp))) (ty 3 '(not integer)))
(list (ty 2 '(member 1 2 3)) (ty 4 '(member 1 2 3)) (ty 'x '(eql x)) (ty #\a 'character) (ty #\a 'standard-char))
(list (ty '(1 . "a") '(cons integer string)) (ty '(1 . 2) '(cons integer string)) (ty '(1) '(cons * null)))
(list (ty "abc" 'string) (ty "abc" '(string 3)) (ty "abc" '(simple-string 4)) (ty (vector 1) 'simple-vector) (ty (vector 1) '(vector t 1)) (ty "ab" '(vector character)))
(list (ty (vector 1) 'sequence) (ty '(1) 'sequence) (ty 1 'sequence) (ty (make-hash-table) 'hash-table) (ty #'car 'function))
(list (ty 1/2 '(rational 0 1)) (ty 3/2 '(rational 0 1)) (ty 1 'real) (ty 1/2 '(real 0 1)))
(loop for x in '(a :b 42 #\Z nil 3/2 1.5d0 :other) collect (case x (a 1) (:b 2) (42 3) (#\Z 4) ((nil) 5) (3/2 6) (1.5d0 7) (otherwise 8)))
(let ((x :old)) (list (if (eq x (setq x :new)) 1 2) x))
