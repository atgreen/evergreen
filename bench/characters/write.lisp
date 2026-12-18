;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

;; Include growth and draining. Check every length and the final contents.
(defun write-batches (ch width count)
  (let ((stream (make-string-output-stream)) (last nil))
    (dotimes (batch count)
      (dotimes (i width) (write-char ch stream))
      (setq last (get-output-stream-string stream))
      (unless (= width (length last)) (error "Wrong output length")))
    (unless (string= last (make-string width :initial-element ch))
      (error "Wrong output characters"))
    (unless (zerop (length (get-output-stream-string stream)))
      (error "Stream did not drain"))
    (* width count)))

(write-batches #\x 256 16384)
(dotimes (trial 5)
  (time (write-batches #\x 256 4096))
  (time (write-batches #\λ 256 4096))
  (time (write-batches #\x 8 131072)))
(write-line "WRITE-PASSED")
