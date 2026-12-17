;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Whitespace characters given macro syntax (GitHub #806), and package
;;; designators that name no package (GitHub #375).
(flet ((str (&rest chars) (coerce chars 'string)))
  (list (let ((*readtable* (copy-readtable nil)))
          (set-syntax-from-char #\Newline #\;)
          (list (multiple-value-list (read-from-string (str #\Newline #\2 #\Newline #\0)))
                (read-from-string (str #\( #\1 #\Newline #\2 #\Newline #\3 #\)))))
        (let ((*readtable* (copy-readtable nil)))
          (set-macro-character #\Tab (lambda (s c) (declare (ignore s c)) :tab))
          (read-from-string (str #\Tab #\x)))
        (let ((*readtable* (copy-readtable nil)))
          (read-from-string (str #\Newline #\Space #\Tab #\7)))))
(flet ((try (thunk) (handler-case (list :ok (funcall thunk)) (package-error () :package-error) (error (e) (list :error (type-of e))))))
  (list (try (lambda () (intern "Z" "RP-NOSUCH1"))) (find-package "RP-NOSUCH1")
        (try (lambda () (export (intern "RP-ZZ") "RP-NOSUCH3"))) (find-package "RP-NOSUCH3")
        (try (lambda () (use-package "RP-NOSUCH4"))) (find-package "RP-NOSUCH4")
        (try (lambda () (find-symbol "Z" "RP-NOSUCH2")))
        (try (lambda () (intern "Z" nil)))
        (handler-case (intern "Z" "RP-NOSUCH5") (package-error (e) (package-error-package e)))))
