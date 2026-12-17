;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Arrays of rank other than one under *PRINT-LEVEL*, *PRINT-LENGTH*,
;;; *PRINT-CIRCLE* and *PRINT-ARRAY*.
(prin1-to-string (make-array '(2 3) :initial-contents '((1 2 3) (4 5 6))))
(prin1-to-string (make-array '(2 2 2) :initial-element 0))
(prin1-to-string (make-array nil :initial-element 7))
(prin1-to-string (make-array '(0 3)))
;; At :LEVEL 2 the ANSI suite (PRINT.ARRAY.LEVEL.8) expects #2A((#)), which
;; EGCL prints; SBCL prints #2A((#2A#)), so that case is not compared here.
(with-standard-io-syntax (write-to-string #2A((#2A((a)))) :level 3 :readably nil :pretty nil))
(with-standard-io-syntax (write-to-string #2A((#2A((a)))) :level 1 :readably nil :pretty nil))
(with-standard-io-syntax (write-to-string #2A((1 2 3 4) (5 6 7 8)) :length 2 :readably nil :pretty nil))
(let ((array (make-array (list 2 2) :initial-contents '((5 6) (7 8)))))
  (setf (aref array 1 1) array)
  (with-standard-io-syntax (write-to-string array :circle t :readably nil :pretty nil)))
(let ((*print-array* nil)) (subseq (prin1-to-string (make-array '(2 2))) 0 2))
;; PPRINT-FILL and friends print through the ordinary printer, so cycles,
;; *PRINT-LENGTH* and missing parentheses behave.
(let ((*print-circle* t) (*print-pretty* nil))
  (list (with-output-to-string (s) (pprint-fill s (let ((x (list 'a))) (list x x))))
        (with-output-to-string (s) (pprint-fill s (let ((x (list 'a))) (setf (cdr x) x) x)))
        (with-output-to-string (s) (pprint-linear s '(1 2 3) nil))
        (with-output-to-string (s) (pprint-tabular s 5))))
