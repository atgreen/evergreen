;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defmacro fr-many-calls (f n) `(+ ,@(loop for i below n collect `(funcall ,f ,i)))) t)
(progn (defun fr-sum (f) (fr-many-calls f 300)) t)
(list (fr-sum '1+) (fr-sum #'identity))
(let ((n 0)) (multiple-value-list (progv (progn (incf n) nil) (progn (incf n) '(42)) (values n :empty))))
(progv '(fr-dynamic) '(17) (list (progv nil nil (symbol-value 'fr-dynamic)) (catch 'fr-exit (progv nil '(unused) (throw 'fr-exit 23))) (symbol-value 'fr-dynamic)))
(let ((names nil)) (list (multiple-value-list (progv names nil (setq names (list (quote fr-dynamic))) (values 1 2))) (progv names (list 9) (setq names nil) (symbol-value (quote fr-dynamic))) (boundp (quote fr-dynamic))))

;; Mix single bindings, PROGV groups and nonlocal exits. The cleanup
;; runs before the inner bindings disappear. The catch sees the outer ones.
(progn (defparameter *fr-state* :global) t)
(progn (defun fr-observe () (list *fr-state* *print-base*)) t)
(progn (defun fr-bind (x) (let ((*fr-state* x) (*print-base* 8)) (setq *fr-state* (list *fr-state*)) (values (fr-observe) :done))) t)
(list (multiple-value-list (fr-bind :local)) (fr-observe))
(let ((*fr-state* :outer) (seen nil)) (list (catch 'fr-exit (let* ((*fr-state* :inner) (*fr-state* (list *fr-state*))) (progv '(*print-base*) '(9) (unwind-protect (throw 'fr-exit :exit) (setq seen (fr-observe)))))) seen (fr-observe)))
(progv '(*fr-state*) '(:dynamic) (list (fr-bind :nested) (fr-observe)))
(fr-observe)

;; A callee with no keyword arguments must leave any caller packet
;; intact. Supplied NIL, duplicate keys and rest lists still participate.
(progn (defun fr-key (x &optional (y (+ x 1) yp) &rest args &key (z (+ y 2) zp)) (values x y yp z zp args)) t)
(multiple-value-list (fr-key 7))
(multiple-value-list (fr-key 7 9))
(multiple-value-list (fr-key 7 9 :z nil :z 2))
(multiple-value-list (fr-key 7 9 :other 0 :allow-other-keys t))
(multiple-value-list (multiple-value-prog1 (values 1 2 3 4 5) (fr-key 10)))
(progn (defun fr-key-zero (&key (x 5) (y (+ x 2))) (values x y)) t)
(list (multiple-value-list (fr-key-zero)) (multiple-value-list (fr-key-zero :x 3)))

;; Missing values unbind, supplied NIL binds, and later duplicates shadow.
(let ((x (make-symbol "X")) (y (make-symbol "Y"))) (set x 8) (list (progv (list x y) '(nil) (list (boundp x) (symbol-value x) (boundp y))) (progv (list x x) '(1 2 3) (symbol-value x)) (progv (list x) nil (boundp x)) (symbol-value x)))

;; The two sides of the direct-list limit must install and undo identically.
(loop for n in '(1 2 31 32 33 64) collect (let ((names (loop repeat n collect (make-symbol "LOCAL")))) (list (progv names (loop for i below n collect i) (mapcar #'symbol-value names)) (some #'boundp names))))
(let ((x (make-symbol "X"))) (set x 3) (list (catch 'out (progv (list x x) '(4 5) (throw 'out (symbol-value x)))) (symbol-value x)))
(let ((x (make-symbol "X")) (y (make-symbol "Y"))) (set y 3) (list (progv (list x y) '(nil) (list (boundp x) (symbol-value x) (boundp y))) (boundp x) (symbol-value y)))
(let ((x (make-symbol "X")) (n 0)) (list (progv (progn (incf n) (list x)) (list (incf n) 100) (symbol-value x)) n))

;; Primary-only local exits may bypass the packet join. An escaping
;; closure and an unwind cleanup still need the full transfer protocol.
(progn (defun fr-two (x) (values x :unused)) t)
(progn (defun fr-join (k) (let ((n 0)) (list (block b (case k (0 (return-from b (values))) (1 (return-from b (values 7 (incf n)))) (2 (return-from b (fr-two 9))) (3 (unwind-protect (return-from b (fr-two 11)) (incf n))) (t 13))) n))) t)
(mapcar #'fr-join '(0 1 2 3 4))
(list (block b (funcall (lambda () (return-from b (values 7 8))))))

;; Capture both list expressions exactly once. Repeated names see their
;; original values even if a later store escapes by a nonlocal exit.
(progn (defun fr-rebind (names inputs) (let ((n 0)) (progv (progn (incf n) names) (mapcar #'symbol-value (progn (incf n) inputs)) (values (mapcar #'symbol-value names) n)))) t)
(let* ((a (make-symbol "A")) (b (make-symbol "B")) (names (list a b a))) (set a 1) (set b 2) (list (multiple-value-list (fr-rebind names names)) (multiple-value-list (fr-rebind names (list b a b))) (catch 'out (progv names (mapcar #'symbol-value names) (set a 42) (throw 'out (symbol-value a)))) (symbol-value a)))
(let* ((a (make-symbol "A")) (names (make-list 33 :initial-element a))) (set a 7) (reduce #'+ (fr-rebind names names)))
(let* ((x (make-symbol "X")) (bad (list x))) (list (handler-case (fr-rebind nil bad) (unbound-variable () :unbound)) (handler-case (fr-rebind bad bad) (unbound-variable () :unbound)) (boundp x)))
(let ((names (list '*print-base*))) (list (progv names (mapcar #'symbol-value names) (setq *print-base* 16) (princ-to-string 255)) *print-base*))

;; A normal return and a throw leave the same bindings by different paths.
(progn (defun fr-exit (x) (block b (let ((*fr-state* :outer)) (catch x (let ((*fr-state* :inner)) (when x (return-from b (values (fr-observe) :two))) (throw x (values (fr-observe) :throw))))))) t)
(list (multiple-value-list (fr-exit t)) (fr-observe) (multiple-value-list (fr-exit nil)) (fr-observe))
(let ((a nil)) (tagbody (let ((*fr-state* :inner)) (setq a (fr-observe)) (go end)) end) (list a (fr-observe)))
(let ((a nil)) (list (block b (let ((*fr-state* :inner)) (unwind-protect (return-from b :done) (setq a (fr-observe))))) a (fr-observe)))
(let ((x nil)) (list (block b (let ((*fr-state* :inner)) (progv x nil (return-from b (fr-observe))))) (fr-observe)))

;; DOLIST's normal result crosses the same label as an early return.
;; An empty result supplies NIL. Secondary values still have effects.
(progn (defun fr-done (k) (if k (values 10 20 30 40) (values))) t)
(progn (defun fr-end (xs k) (list (dolist (x xs (fr-done k)) (when x (return (values x 2)))))) t)
(list (fr-end nil t) (fr-end nil nil) (fr-end '(nil 7) t))
(let ((n 0)) (list (dolist (x nil (values 5 (incf n))) x) n))
(list (dolist (x nil (values)) x))
(multiple-value-list (dolist (x nil (fr-done t)) x))
(progn (defun fr-escape (flag) (list (block b (when flag (funcall (lambda () (return-from b (values :escaped 2))))) (fr-done t)))) t)
(list (fr-escape t) (fr-escape nil))
