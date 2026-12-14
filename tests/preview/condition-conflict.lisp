;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(define-condition a () ())
(define-condition b () ())
(define-condition ab (a b) ())
(define-condition ba (b a) ())
(define-condition inconsistent (ab ba) ())
(defun main () 42)
