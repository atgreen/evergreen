;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-EXT:DELETE-DIRECTORY with :RECURSIVE, as SB-EXT:DELETE-DIRECTORY
;;; offers it. cl-fad's DELETE-DIRECTORY-AND-FILES relies on it not
;;; following symlinks. tests/ports/run.sh expects DELETE-DIRECTORY-PASS.

(defpackage :delete-directory-test (:use :cl))
(in-package :delete-directory-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defvar *root* (uiop:run-program "mktemp -d" :output '(:string :stripped t)))
(defun at (name) (concatenate 'string *root* "/" name))
(defun exists (name) (zerop (nth-value 2 (uiop:run-program (list "test" "-e" (at name)) :ignore-error-status t))))
(defun link-exists (name) (zerop (nth-value 2 (uiop:run-program (list "test" "-L" (at name)) :ignore-error-status t))))

(uiop:run-program
 (format nil "cd '~A' && mkdir -p tree/sub/deeper outside && touch tree/f tree/sub/g tree/sub/deeper/h outside/keep && ln -s ../outside tree/out && ln -s ../../outside/keep tree/sub/kl && ln -s missing tree/dangle && ln -s outside top-link && mkdir full && touch full/x"
         *root*))

(check "not recursive" (egcl-ext:delete-directory (at "full")) '(:error file-error))
(check "symlink refused" (egcl-ext:delete-directory (at "top-link/") :recursive t) '(:error file-error))
(check "symlink kept" (list (link-exists "top-link") (exists "outside/keep")) '(t t))
(check "recursive" (egcl-ext:delete-directory (at "tree/") :recursive t) t)
(check "tree gone" (exists "tree") nil)
(check "outside kept" (list (exists "outside") (exists "outside/keep")) '(t t))
(check "relative" (let ((*default-pathname-defaults* (pathname (concatenate 'string *root* "/"))))
                    (egcl-ext:chdir *root*)
                    (egcl-ext:delete-directory "full" :recursive t))
       t)
(check "full gone" (exists "full") nil)
(uiop:run-program (format nil "cd '~A' && mkdir -p by-path/sub && touch by-path/sub/x" *root*))
(check "pathname" (egcl-ext:delete-directory (pathname (at "by-path/")) :recursive t) t)
(check "by-path gone" (exists "by-path") nil)
(check "bad type" (egcl-ext:delete-directory 42 :recursive t) '(:error type-error))
(check "missing" (egcl-ext:delete-directory (at "nothing") :recursive t) '(:error file-error))

(uiop:run-program (list "rm" "-rf" *root*))
(if (zerop *failures*)
    (format t "DELETE-DIRECTORY-PASS~%")
    (format t "DELETE-DIRECTORY-FAIL ~D~%" *failures*))
