;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((a 1) (b 2)) (psetq a b b a) (list a b))
(let ((a 1) (b 2) (c 3)) (list (psetq a (+ b c) b (+ a c) c (+ a b)) a b c))
(let ((a 1) (b 2)) (psetf a b b a) (list a b))
(let ((v (vector 1 2 3)) (i 0)) (psetf (aref v (incf i)) 10 (aref v (incf i)) i) (list (coerce v 'list) i))
(let ((l (list 1 2 3))) (psetf (car l) (cadr l) (cadr l) (car l)) l)
(let ((a 1) (b 2) (c 3)) (list (shiftf a b c 4) a b c))
(let ((v (vector 1 2 3))) (list (shiftf (aref v 0) (aref v 1) (aref v 2) 9) (coerce v 'list)))
(let ((l (list 1 2 3)) (n 0)) (list (shiftf (car (cdr l)) (car l) (incf n)) l n))
(let ((a 1)) (list (shiftf a 2) a))
(let ((trace nil)) (let ((a 1) (b 2)) (psetf a (progn (push :x trace) b) b (progn (push :y trace) a)) (list a b (reverse trace))))
