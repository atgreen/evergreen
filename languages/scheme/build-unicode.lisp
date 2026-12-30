;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Build-time only. See lisp/UNICODE-LICENSE.txt for Unicode data terms.

;; Compress consecutive characters with the same properties into ranges.
;; In each pair, the first number starts a range. In the second number
;; the low four bits are predicates. The high bits hold decimal value + 1.
(defun flags (ch)
  (+ (if (sb-unicode:alphabetic-p ch) 1 0)
     (if (sb-unicode:uppercase-p ch) 2 0)
     (if (sb-unicode:lowercase-p ch) 4 0)
     (if (sb-unicode:whitespace-p ch) 8 0)
     (ash (1+ (or (sb-unicode:decimal-value ch) -1)) 4)))

(with-open-file (out (second sb-ext:*posix-argv*) :direction :output
                     :if-exists :supersede :external-format :utf-8)
  (write-string "#(" out)
  (loop with previous = nil
        for code below char-code-limit
        for current = (flags (code-char code))
        unless (eql previous current) do
          (format out "~D ~D~%" code current)
          (setf previous current))
  (write-line ")" out)
  ;; Store only non-identity mappings. A full case mapping may expand
  ;; one character into several, such as sharp s into two letters.
  (dolist (convert (list #'sb-unicode:uppercase #'sb-unicode:lowercase #'sb-unicode:casefold))
    (write-string "#(" out)
    (loop for code below char-code-limit
          for ch = (code-char code)
          when (sb-unicode:cased-p ch) do
            (let* ((original (string ch)) (result (funcall convert original)))
              (unless (string= result original)
                (format out "~D ~S~%" code result))))
    (write-line ")" out)))
