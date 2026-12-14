;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Regenerate with sbcl --script abi/case-table.lisp UnicodeData.txt
;;; Use Unicode 18.0.0. Do not inherit the bootstrap Lisp's case rules.
(let ((upper (make-hash-table)) (lower (make-hash-table)))
  (with-open-file (in (second sb-ext:*posix-argv*) :external-format :utf-8)
    (loop for line = (read-line in nil) while line do
      (let ((fields (loop for start = 0 then (1+ end)
                          for end = (position #\; line :start start)
                          collect (subseq line start end) while end)))
        (flet ((code (i) (parse-integer (nth i fields) :radix 16 :junk-allowed t)))
          (when (code 12) (setf (gethash (code 0) upper) (code 12)))
          (when (code 13) (setf (gethash (code 0) lower) (code 13)))))))
  ;; CL both-case characters must round trip through the inverse map.
  (let ((keys (sort (loop for x being the hash-keys of upper using (hash-value y)
                          when (eql x (gethash y lower)) collect x) #'<)))
    (with-open-file (out "lisp/case-table.lisp" :direction :output
                         :if-exists :supersede :external-format :utf-8)
      (format out ";;; Unicode 18.0.0, see UNICODE-LICENSE.txt and abi/case-table.lisp.~%")
      (format out "(defun %case-steps () '~S)~%"
              (loop for k downfrom (integer-length (length keys)) to 1 collect (ash 1 k)))
      (flet ((emit (name codes mapping)
               (format out "(defun %~A-pairs ()~%  \"" name)
               (dolist (x codes)
                 (write-char (code-char x) out)
                 (write-char (code-char (gethash x mapping)) out))
               (format out "\")~%")))
        (emit "uppercase" keys upper)
        (emit "lowercase" (sort (mapcar (lambda (x) (gethash x upper)) keys) #'<) lower)))))
