;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(loop for x in (list #'list (find-package :cl) (make-string-output-stream) (make-condition 'simple-error)) collect (handler-case (progn (write-to-string (list x) :readably t) nil) (print-not-readable (c) (eq (print-not-readable-object c) x))))
(loop for pretty in '(nil t) collect (handler-case (progn (write-to-string #'car :escape nil :readably t :pretty pretty) nil) (print-not-readable () t)))
(let ((*print-readably* t)) (subseq (princ-to-string #'list) 0 2))
(let ((h (make-hash-table))) (handler-case (hash-table-p (read-from-string (write-to-string h :readably t))) (print-not-readable (c) (eq h (print-not-readable-object c)))))
