;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-TERMINAL on a pseudo-terminal. terminal.py drives it: each SAY
;;; line is a marker it waits for before it types, resizes or checks the
;;; terminal's settings.
(defpackage :terminal-test (:use :cl :egcl-terminal))
(in-package :terminal-test)

(defun say (&rest items)
  (format t "~{~S~^ ~}~%" items)
  (finish-output))

(say :before (terminal-p) (terminal-p 99) (multiple-value-list (terminal-size)) (raw-mode-depth))
(say :widths (display-width #\a) (display-width (code-char #x4E00)) (display-width (code-char #x301))
     (display-width (code-char #x1F600)) (display-width (code-char 7))
     (string-display-width (coerce (list #\e (code-char #x301) (code-char #xFF21) #\x) 'string)))
(with-raw-mode ()
  (say :raw (raw-mode-depth))
  (with-raw-mode () (say :nested (raw-mode-depth)))
  (say :keys (loop repeat 12 collect (multiple-value-list (read-key :timeout 10))))
  (say :timeout (multiple-value-list (read-key :timeout 0.1)))
  (say :resize-wait)
  (say :resize (read-key :timeout 10) (multiple-value-list (terminal-size)))
  ;; INTERRUPT-THREAD wakes a thread waiting for a key.
  (let ((thread (egcl-thread:make-thread (lambda () (catch 'stop (read-key) :finished)))))
    (sleep 0.3)
    (egcl-thread:interrupt-thread thread (lambda () (throw 'stop :interrupted)))
    (say :interrupt (egcl-thread:join-thread thread)))
  (say :key-wait)
  (say :key (read-key :timeout 10)))
(say :after (raw-mode-depth))
(handler-case (with-raw-mode () (error "boom"))
  (error () (say :unwound (raw-mode-depth))))
(say :done)
