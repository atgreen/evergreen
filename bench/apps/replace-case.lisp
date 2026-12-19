;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Load after the CL-PPCRE workload. Replace a product name in release
;;; notes while preserving the capitalization of each occurrence.
(in-package :bench-app)
(defparameter *product-scanner* (cl-ppcre:create-scanner "(?i)evergreen"))
(defparameter *notes* (with-output-to-string (out)
  (dotimes (i 100) (write-line "Evergreen release. Install evergreen and set EVERGREEN." out))))
(defparameter *updated* (with-output-to-string (out)
  (dotimes (i 100) (write-line "Cedar release. Install cedar and set CEDAR." out))))
(defun check-redaction ()
  (dotimes (i 300)
    (unless (string= *updated* (cl-ppcre:regex-replace-all *product-scanner* *notes* "cedar" :preserve-case t))
      (error "Incorrect capitalization"))))
