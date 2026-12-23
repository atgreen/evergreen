;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(restart-case (abort) (abort () :aborted))
(define-condition report-probe (error) () (:report "user report"))
(let ((*print-escape* nil)) (with-output-to-string (s) (print-object (make-condition (find-class 'report-probe)) s)))
(typep (make-condition (find-class 'type-error) :datum 3 :expected-type 'string) 'type-error)
(restart-case (princ-to-string (find-restart 'try-it)) (try-it () :report "retry"))
(restart-bind ((try-it (lambda () 1) :report-function (lambda (s) (write-string "restart report" s)))) (format nil "~A" (find-restart 'try-it)))
(defun select-outer (c) (invoke-restart (find-restart 'retry-report c)))
(handler-bind ((error #'select-outer)) (handler-bind ((warning (lambda (c) (declare (ignore c)) (error "nested")))) (restart-case (restart-case (warn "outer") (retry-report () :wrong)) (retry-report () :outer))))
(handler-bind ((error #'select-outer)) (handler-bind ((error (lambda (c) (declare (ignore c)) (error "nested")))) (restart-case (restart-case (cerror "proceed" "outer") (retry-report () :wrong)) (retry-report () :outer))))
(let ((log nil)) (handler-bind ((error (lambda (c) (push (princ-to-string (find-restart 'continue c)) log) (continue c)))) (restart-case (cerror (progn (push 1 log) "proceed") (progn (push 2 log) "error ~A") (progn (push 3 log) 42)) (retry-report () :wrong))) (reverse log))
