;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :bench-app)
(defparameter *search-package* (make-package "SEARCH-EXAMPLE" :use nil))
(defparameter *search-scanner* (cl-ppcre:create-scanner "^READ-"))
(dotimes (i 512)
  (dolist (prefix '("READ-" "WRITE-" "TEST-" "PRINT-"))
    (intern (concatenate 'string prefix (write-to-string i)) *search-package*)))
(defun run ()
  (dotimes (i 48)
    (let ((matches (cl-ppcre:regex-apropos-list *search-scanner* *search-package*)))
      (unless (= 512 (length matches))
        (error "Unexpected matches")))))
