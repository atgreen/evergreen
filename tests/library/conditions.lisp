;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(handler-bind ((error (lambda (c) (continue c)))) (list (cerror "go on ~a" "bad ~a" 1) :after))
(handler-case (cerror "c" "boom ~a" 2) (error (c) (princ-to-string c)))
(handler-case (error 'type-error :datum 1 :expected-type 'string) (error (c) (let ((r (princ-to-string c))) (list (search "The value" r) (not (null (search "STRING" r)))))))
(handler-case (error "plain ~a" 3) (error (c) (princ-to-string c)))
(handler-case (warn "w ~a" 4) (warning (c) (princ-to-string c)))
(let ((out (make-string-output-stream))) (list (with-input-from-string (in (format nil "maybe~%y~%")) (let ((*query-io* (make-two-way-stream in out))) (y-or-n-p "go?"))) (not (null (search "go?" (get-output-stream-string out))))))
(with-input-from-string (in (format nil "no~%")) (let ((*query-io* (make-two-way-stream in (make-string-output-stream)))) (yes-or-no-p)))
(with-input-from-string (in (format nil "Yes~%")) (let ((*query-io* (make-two-way-stream in (make-string-output-stream)))) (yes-or-no-p "really?")))
(handler-case (invalid-method-error 'm "bad ~A" 1) (error () :signalled))
(handler-case (method-combination-error "bad ~A" 2) (error () :signalled))
(handler-case (error 'package-error :package "CL") (package-error (c) (package-error-package c)))
(handler-case (error "x ~A" 1) (simple-error (c) (simple-condition-format-arguments c)))
