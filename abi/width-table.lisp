;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Regenerate with
;;;   sbcl --script abi/width-table.lisp UnicodeData.txt EastAsianWidth.txt
;;; Use Unicode 18.0.0. Writes lisp/width-table.lisp, loaded after lisp/terminal.lisp, the terminal cell
;;; widths EGCL-TERMINAL:DISPLAY-WIDTH uses. Each table is a string of
;;; sorted, disjoint inclusive ranges, two characters (low, high) a range.
;;;
;;; Zero width: nonspacing and enclosing marks (Mn, Me), format controls
;;; (Cf) except SOFT HYPHEN, Hangul medial vowels and final consonants
;;; (U+1160..U+11FF) and ZERO WIDTH SPACE. Wide: East Asian Wide (W) and
;;; Fullwidth (F), including the unassigned code points the file's
;;; @missing lines default to W, less the zero-width characters.
(defun fields (line)
  (loop for start = 0 then (1+ end)
        for end = (position #\; line :start start)
        collect (string-trim " " (subseq line start end)) while end))

(defun code-range (text)
  "LOW and HIGH of \"XXXX\" or \"XXXX..YYYY\"."
  (let ((dots (search ".." text)))
    (values (parse-integer text :end dots :radix 16)
            (parse-integer text :start (if dots (+ dots 2) 0) :radix 16))))

(let ((zero (make-array #x110000 :element-type 'bit :initial-element 0))
      (wide (make-array #x110000 :element-type 'bit :initial-element 0)))
  ;; General categories; <..., First> and <..., Last> bracket a range.
  (with-open-file (in (second sb-ext:*posix-argv*) :external-format :utf-8)
    (let ((first nil))
      (loop for line = (read-line in nil) while line do
        (destructuring-bind (code name category &rest rest) (fields line)
          (declare (ignore rest))
          (let ((code (parse-integer code :radix 16)))
            (cond ((search ", First>" name) (setf first code))
                  (t (when (member category '("Mn" "Me" "Cf") :test #'string=)
                       (loop for c from (or first code) to code
                             unless (= c #xAD) do (setf (bit zero c) 1)))
                     (setf first nil))))))))
  (loop for c from #x1160 to #x11FF do (setf (bit zero c) 1))
  (setf (bit zero #x200B) 1)
  ;; East Asian Width: @missing defaults first, explicit entries override.
  (let ((missing '()) (explicit '()))
    (with-open-file (in (third sb-ext:*posix-argv*) :external-format :utf-8)
      (loop for line = (read-line in nil) while line do
        (let* ((at (search "# @missing: " line))
               (body (cond (at (subseq line (+ at 12)))
                           ((or (zerop (length line)) (char= (char line 0) #\#)) nil)
                           (t (subseq line 0 (position #\# line))))))
          (when body
            (destructuring-bind (range value) (fields body)
              (multiple-value-bind (low high) (code-range range)
                (let ((entry (list low high (member value '("W" "F") :test #'string=))))
                  (if at (push entry missing) (push entry explicit)))))))))
    (dolist (entry (append (reverse missing) (reverse explicit)))
      (destructuring-bind (low high widep) entry
        (loop for c from low to high do (setf (bit wide c) (if widep 1 0))))))
  (loop for c below #x110000
        when (= 1 (bit zero c)) do (setf (bit wide c) 0))
  (flet ((ranges (bits)
           (loop with c = 0 while (< c #x110000)
                 if (= 1 (bit bits c))
                   collect (let ((low c))
                             (loop while (and (< c #x110000) (= 1 (bit bits c))) do (incf c))
                             (list low (1- c)))
                 else do (incf c))))
    (with-open-file (out "lisp/width-table.lisp" :direction :output
                         :if-exists :supersede :external-format :utf-8)
      (format out ";;; Unicode 18.0.0, see UNICODE-LICENSE.txt and abi/width-table.lisp.~%")
      (format out "(in-package #:egcl-terminal)~%")
      (dolist (table (list (list "zero-width" zero) (list "wide" wide)))
        (format out "(defun %~A-ranges ()~%  \"" (first table))
        (loop for (low high) in (ranges (second table))
              do (dolist (c (list low high))
                   ;; A string cannot hold a surrogate, nor, unescaped, \" or \\.
                   (assert (not (<= #xD800 c #xDFFF)))
                   (when (member c '(34 92)) (write-char #\\ out))
                   (write-char (code-char c) out)))
        (format out "\")~%"))
      (format out "(in-package :cl-user)~%"))))
