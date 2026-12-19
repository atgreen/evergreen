;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Build the corpus the timed part compresses. Miser's compression
;;;; workload reads the Canterbury corpus; this one generates English-like
;;;; text, source-like text and a binary table of similar total size, so
;;;; that it needs no download.
(asdf:load-system :salza2)
(asdf:load-system :chipz)

(in-package :bench-app)

(defparameter *words*
  #("the" "of" "and" "to" "a" "in" "that" "it" "was" "her" "she" "said" "you"
    "Alice" "little" "very" "queen" "rabbit" "hatter" "turtle" "garden" "door"
    "(defun" "(let" "(loop" "for" "collect" "nil)" "#include" "return" "int"
    "while" "struct" "{" "}" ";" "=" "+=" "0x1f" "<td>" "</td>" "<p>" "</p>"))

(defun octets (string)
  (map '(simple-array (unsigned-byte 8) (*)) #'char-code string))

(defun text-file (seed words lines)
  ;; A linear congruential generator keeps the corpus the same everywhere.
  (let ((state seed) (out (make-string-output-stream)))
    (flet ((next (n) (setf state (mod (+ (* state 1103515245) 12345) 2147483648))
             (mod (ash state -8) n)))
      (dotimes (i lines)
        (dotimes (j (+ 4 (next 9)))
          (when (plusp j) (write-char #\Space out))
          (write-string (aref *words* (next words)) out))
        (write-char #\Newline out)))
    (octets (get-output-stream-string out))))

(defun table-file (size)
  ;; Spreadsheet-like records: small integers and repeated headers.
  (let ((bytes (make-array size :element-type '(unsigned-byte 8))))
    (dotimes (i size bytes)
      (setf (aref bytes i)
            (if (zerop (mod i 512)) 9 (logand 255 (* (floor i 512) (mod i 7))))))))

(defparameter *corpus*
  (list (text-file 1 22 3600) (text-file 2 22 9000) (text-file 3 42 1200)
        (text-file 4 42 2000) (text-file 5 30 600) (table-file 1000000)
        (text-file 6 22 12000) (text-file 7 30 300)))
