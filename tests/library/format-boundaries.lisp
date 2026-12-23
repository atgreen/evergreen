;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((*read-default-float-format* 'long-float)) (format nil "~e ~,2e" 0.5d0 0.5d0))
(format nil "~:{~v^~A~}" '((nil) (nil 1) (1 2)))
(format nil "~:@{~v^~A~}" '(nil) '(nil 1) '(1 2))
(let ((*print-pretty* t)) (format nil "~<[~;~0,3:T~;]~:>" '(x)))
(let ((*print-pretty* t)) (with-output-to-string (s) (pprint-logical-block (s nil :per-line-prefix "p") (write-line "a" s) (write-char #\b s))))
(let ((*print-readably* nil)) (with-output-to-string (*standard-output*) (print-unreadable-object (42 nil))))
(handler-case (pprint-logical-block (nil nil :suffix nil)) (type-error (c) (type-error-datum c)))
(handler-case (set-pprint-dispatch 'integer nil :bad (copy-pprint-dispatch)) (type-error () :bad))
