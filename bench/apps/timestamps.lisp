;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defun time-stamps (n)
  (let ((sum 0))
    (dotimes (i n)
      (let ((s (format nil "~2,'0D:~2,'0D:~2,'0D" (mod (floor i 3600) 24)
                       (mod (floor i 60) 60) (mod i 60))))
        (incf sum (char-code (char s 7)))
        (when (and (= i 3661) (not (equal s "01:01:01"))) (error "timestamp"))))
    (unless (= sum (* (floor n 10) 525)) (error "checksum"))
    sum))
(time-stamps 5000)
(time (time-stamps 200000))
