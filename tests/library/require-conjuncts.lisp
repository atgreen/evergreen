;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A library precondition of several conjuncts names the failing argument
;;; and its expected type in the TYPE-ERROR, as SBCL does.
(handler-case (ash 1.5 2) (type-error (e) (list (type-error-datum e) (subtypep 'integer (type-error-expected-type e)))))
(handler-case (ash (expt 2 70) 1.5) (type-error (e) (list (type-error-datum e) (typep (type-error-datum e) (type-error-expected-type e)))))
(handler-case (ash "x" (expt 2 70)) (type-error (e) (list (type-error-datum e) (typep (type-error-datum e) (type-error-expected-type e)))))
(handler-case (funcall 'ash 3 'a) (type-error (e) (list (type-error-datum e) (typep (type-error-datum e) (type-error-expected-type e)))))
(list (ash (expt 2 70) -69) (ash -7 -100) (ash 5 (- (expt 2 70))))
