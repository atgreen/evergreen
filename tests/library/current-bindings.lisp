;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; LET* self-bindings must see outer values and restore them on both exits.
(defparameter *current-a* 10)
(defparameter *current-b* 20)
(defparameter *current-c* 30)
(defun current-scope (exit) (let* ((*current-a* *current-a*) (*current-b* *current-b*) (*current-c* *current-c*)) (incf *current-a*) (incf *current-b*) (incf *current-c*) (when exit (throw 'away (values *current-a* *current-c*))) (+ *current-a* *current-b* *current-c*)))
(loop repeat 5000 sum (current-scope nil))
(let ((*current-a* 100)) (list (current-scope nil) (multiple-value-list (catch 'away (current-scope t))) *current-a* *current-b* *current-c*))
(list (current-scope nil) *current-a* *current-b* *current-c*)
(progn (setf *current-b* 200) (list (current-scope nil) *current-b*))
;;; An unbound later name must run its handler inside the earlier binding.
(defvar *current-missing*)
(defun current-failure () (let* ((*current-a* *current-a*) (*current-missing* *current-missing*)) *current-a*))
(list (catch 'escaped (handler-bind ((unbound-variable (lambda (c) (declare (ignore c)) (setf *current-a* 999) (throw 'escaped *current-a*)))) (current-failure))) *current-a* (boundp '*current-missing*))
;;; A lexical initializer and a local SPECIAL declaration need the usual LET* rules.
(let ((outer 77)) (let* ((outer outer) (*current-a* *current-a*)) (declare (special outer)) (list outer *current-a*)))
;;; Dependent initializers must see earlier bindings, including repeated names.
(defun current-chain (a b) (let* ((*current-a* a) (*current-b* b) (*current-c* (+ *current-a* *current-b*)) (*current-a* b)) (list *current-a* *current-b* *current-c*)))
(list (current-chain 1 2) *current-a* *current-b* *current-c*)
;;; The same captured block has a direct exit and one through the closure.
(defun current-exit (a b path) (block done (let* ((*current-a* a) (*current-b* b)) (flet ((escape () (return-from done (values *current-b* *current-a*)))) (case path (0 (return-from done (values))) (1 (return-from done (values *current-a* *current-b* a))) (2 (return-from done (values a b *current-a* *current-b*))) (3 (funcall #'escape)) (4 (unwind-protect (return-from done *current-a*) (setf *current-c* *current-b*))) (5 (multiple-value-prog1 :ignored (return-from done *current-b*))))))))
(loop for path below 6 collect (list (multiple-value-list (current-exit 7 8 path)) *current-a* *current-b* *current-c*))
;;; Cross the 16-pair group boundary, then restore the entire scope.
(let ((a 9) (b 8) (c 7)) (declare (special a b c)) (list (let ((a 1) (b 2) (c 3) (d 4) (e 5) (f 6) (g 7) (h 8) (i 9) (j 10) (k 11) (l 12) (m 13) (n 14) (o 15) (p 16) (q 17)) (declare (special a b c d e f g h i j k l m n o p q)) (+ a b c d e f g h i j k l m n o p q)) a b c))
(defparameter *test-branch-special* :outer)
(defun check-bound-predicate (x) (if (let ((*test-branch-special* :inner)) (values (and (eq *test-branch-special* :inner) x) :extra)) (list :yes *test-branch-special*) (list :no *test-branch-special*)))
(list (check-bound-predicate nil) (check-bound-predicate 0))
(defun test-lexical-predicate (x) (let ((seen nil)) (list (if (let* ((v (progn (push 1 seen) x)) (n (progn (push 2 seen) v))) (push 3 seen) (values (= n 5) :extra)) :yes :no) seen)))
(list (test-lexical-predicate 5) (test-lexical-predicate 5.0) (test-lexical-predicate 3/2) (test-lexical-predicate (ash 1 90)))
