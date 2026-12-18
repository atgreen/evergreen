;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defun prorate (n)
  (let ((net 0) (fee 0))
    (dotimes (i n)
      (let* ((price (/ (1+ (mod i 100)) 100))
             (charge (* price 7/200)))
        (incf net (- price charge))
        (incf fee charge)))
    (unless (and (= (+ net fee) (* n 101/200)) (= fee (* n 707/40000)))
      (error "Wrong proration result"))
    (values net fee)))
(prorate 1000)
(time (prorate 200000))
