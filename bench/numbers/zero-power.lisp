;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Check the result and precision for 100,000 calls per timed sample.
(in-package :cl-user)

(defun check-powers (bases powers ones n)
  (dotimes (i n)
    (let ((j (logand i 3)))
      (unless (eql (expt (svref bases j) (svref powers j)) (svref ones j))
        (error "Wrong power or precision at ~D" i)))))

(let ((bases #(10 3 2d0 5/2))
      (powers #(0.0 -0d0 0.0 0d0))
      (ones #(1.0 1d0 1d0 1d0)))
  (check-powers bases powers ones 1000)
  (dotimes (i 3) (time (check-powers bases powers ones 100000)))
  (write-line "POWERS-PASSED"))
