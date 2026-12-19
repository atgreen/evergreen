;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; LOOP AND groups step every variable before any exhaustion test, and
;;; REPEAT is a termination test that may follow main clauses.
(loop for x on (list 1 2 3) and y = 0 then (1+ y) finally (return (list x y)))
(loop for x in (list 1 2 3) and y = 0 then (1+ y) finally (return (list x y)))
(loop for x across #(1 2 3) and y = 0 then (1+ y) finally (return (list x y)))
(loop for y = 0 then (1+ y) and x on (list 1 2 3) finally (return (list x y)))
(loop for (a b) on (list 1 2 3 4) by #'cddr and n from 0 collect (list a b n))
(loop for x in (list 1 2) finally (return x))
(loop for x on (list 1 2) finally (return x))
(loop for x in '(a b c) and y in '(1 2) collect (cons x y))
(loop for x in '(a b c) and y = x then (list x) collect y)
(loop collect 1 repeat 2)
(loop thereis nil repeat 3)
(loop collect (error "No iteration") repeat 0)
(loop count t into a repeat 3 count t into b finally (return (list a b)))
(loop with trace = nil do (push :body trace) repeat (progn (push :count trace) 2) finally (return (nreverse trace)))
(loop for x in '(1 2 3 4) thereis nil repeat 2 finally (return x))
(loop repeat 3 collect 1 repeat 2)
(loop with count = 0 while (progn (incf count) t) repeat 2 finally (return count))
(let ((n 0)) (loop do (incf n) repeat 3) n)
