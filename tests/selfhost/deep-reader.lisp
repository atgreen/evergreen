;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The reader must accommodate the nesting needed for the largest legal
;; array rank on an ordinary Linux stack, even in the development image.
(let* ((rank (1- array-rank-limit))
       (input (concatenate 'string (format nil "#~DA" rank)
                           (make-string rank :initial-element #\()
                           "42" (make-string rank :initial-element #\))))
       (array (read-from-string input)))
  (assert (= rank (array-rank array)))
  (assert (= 42 (row-major-aref array 0)))
  (write-line "DEEP-READER-OK"))
