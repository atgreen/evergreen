;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Stage zero embeds the target sources for on-demand cold linking.
(defun library-text (files)
  (with-output-to-string (out)
    (dolist (file files)
      (with-open-file (in (format nil "lisp/~A.lisp" file) :external-format :utf-8)
        (loop for line = (read-line in nil) while line do (write-line line out))))))

(format t "(in-package #:egcl.xc)~%")
(dolist (group '((reader "reader") (syntax "../compiler/bootstrap/reader") (package "packages" "fibers" "pathnames" "system") (repl "repl") (mop "classes" "characters" "types" "mop" "mop-api") (input "input") (number "numbers" "integers" "floats")
                 (sequence "case-table" "case" "sequences" "lists" "strings")
                 (condition "conditions") (stream "streams" "format" "directives" "pprint") (hash "hash-tables") (vector "vectors" "arrays")))
  ;; Select the decoder by the target even when the host is different.
  (if (eq (first group) 'package)
      (format t "(defun cold-package-source () (concatenate 'string (if (eq egcl.abi::*target-feature* :arm64) ~S \"\") ~S))~%"
              (library-text '("disasm-arm64")) (library-text (rest group)))
      (format t "(defun cold-~A-source () ~S)~%" (first group) (library-text (rest group)))))

;; The resident compiler shares the native helper installer. Exclude the
;; standalone linker so the source bundle never includes itself.
;; SBCL passes the file after the script name; another host such as an
;; earlier EGCL (legacy-host.lisp) passes it in *COMMAND-LINE-ARGS*.
(let ((resident #+sbcl (second sb-ext:*posix-argv*)
                #+egcl-host (first cl-user::*command-line-args*)))
  (when resident
    (format t "(defun cold-resident-source () ~S)~%"
            (with-open-file (in resident :external-format :utf-8)
              (with-output-to-string (out)
                (loop for line = (read-line in nil) while line do (write-line line out)))))))
