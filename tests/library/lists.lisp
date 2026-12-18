;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(mapcar #'list '(1 2) '(3 4))
(copy-list '(1 2 3))
(mapcan (lambda (x) (list x x)) '(1 2 3))
(mapcan (lambda (x y) (if (> x 1) (list x y))) '(1 2 3) '(a b c))
(maplist #'identity '(1 2 3))
(maplist (lambda (a b) (list (length a) (length b))) '(1 2 3) '(4 5))
(let ((n 0)) (values (mapl (lambda (x) (incf n (length x))) '(1 2 3)) n))
(mapcon (lambda (x) (list (car x) (length x))) '(a b c))
(mapcar #'mapcan (list #'list) '((7 8)))
(let* ((xs (list 1 2 3)) (fn (lambda (x) (values (+ x 1) x))) (ys (mapcar fn xs))) (list ys (eq xs ys) (mapcar fn nil) (mapcar fn '(5))))
(let* ((seen nil) (fn (lambda (x) (push x seen))) (xs '(a b c))) (list (eq xs (mapc fn xs)) (nreverse seen) (mapc fn nil)))
(let ((fn (lambda (a b) (list a b)))) (mapcar fn '(1 2 3) '(4 5)))
(let* ((n 0) (xs (list 2 3)) (ys (mapcar #'identity (progn (incf n) xs)))) (setf (car ys) 9) (list n xs ys (mapcar #'1+ nil) (mapcar #'1+ '(7))))
(list (mapcar #'floor '(1.5 3.25)) (handler-case (mapcar #'identity (cons 1 2)) (type-error () :dotted)))
(let ((n 0)) (list (if (not (progn (incf n) (values nil 1))) :yes :no) (if (null (values n nil)) :empty :full) n))
(let ((xs (list 1))) (list (if (not (not xs)) :yes :no) (if (null (pop xs)) 1 2) (if (null xs) 3 4)))
