;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A standard atomic type name may follow a LOOP variable without OF-TYPE,
;;; as SBCL and other implementations allow beyond ANSI's FIXNUM/FLOAT/T/NIL.
(loop for x single-float = 1.5 then (* x 2) repeat 3 collect x)
(loop for x double-float in '(1d0 2d0 3d0) sum x)
(loop for i integer from 1 to 4 collect i)
(loop with total integer = 10 for i from 1 to 3 do (incf total i) finally (return total))
(loop with zero single-float repeat 1 finally (return (list zero (typep zero 'single-float))))
(loop for x in '(1 2 3) sum x into n integer finally (return n))
(loop for s string in '("a" "b") collect s)
(loop for x symbol in '(a b) for y = (symbol-name x) collect y)
;;; The type name and the next clause keyword are told apart.
(loop for x single-float across #(1.0 2.0) for y = (* x 3) collect y)
(loop for x = 1 then (1+ x) while (< x 4) collect x)
