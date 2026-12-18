;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

;; Include allocation and check the contents of every copy.
(defun slice-sample (source expected count)
  (dotimes (i count)
    (unless (string= expected (subseq source 1 (1- (length source))))
      (error "Wrong substring"))))
(dotimes (i 6)
  (time (slice-sample "/name/" "name" 100000))
  (time (slice-sample "/longer-key-λ/" "longer-key-λ" 100000)))
(write-line "SLICES-PASSED")

(defun list-sample (source count)
  (dotimes (i count)
    (let ((result (subseq source 10 26)))
      (unless (and (= (length result) 16) (= (car result) 10)
                   (= (car (last result)) 25))
        (error "Wrong list slice")))))
(let ((source (loop for i below 32 collect i)))
  (dotimes (i 6) (time (list-sample source 10000))))
(write-line "LIST-SLICES-PASSED")
