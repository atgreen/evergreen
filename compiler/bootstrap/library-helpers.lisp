;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Write the resident compiler's helpers for *LIBRARY-FUNCTIONS* into
;;; compiler/bootstrap/helpers.lisp. The resident image needs literal
;;; #'NAME forms; the SBCL host registers the same names dynamically.
;;; Usage: sbcl --script compiler/bootstrap/library-helpers.lisp [--check]
(defpackage #:library-helpers (:use #:cl))
(in-package #:library-helpers)

(defun read-table ()
  (with-open-file (in "compiler/bootstrap/world.lisp")
    (let ((*package* (find-package '#:library-helpers)))
      (loop for form = (read in nil in)
            until (eq form in)
            when (and (consp form) (eq (first form) 'defparameter)
                      (string= (second form) "*LIBRARY-FUNCTIONS*"))
              return (second (third form))))))

(defun helper-lines (table)
  (loop for row in table
        for designators = (eq (second row) :designators)
        append (loop for entry in (rest row)
                     unless (symbolp entry)
                       collect (let ((name (if (consp entry) (first entry) entry)))
                                 (format nil "      (helper ~S ~:[#'~(~A~)~;(designated-helper s ~S #'~(~A~))~])"
                                         name designators name name)))))

(let* ((path "compiler/bootstrap/helpers.lisp")
       (text (with-open-file (in path :external-format :utf-8)
               (let ((s (make-string (file-length in))))
                 (subseq s 0 (read-sequence s in)))))
       (begin-marker ";; BEGIN library table helpers")
       (end-marker "      ;; END library table helpers")
       (start (position #\Newline text :start (search begin-marker text)))
       (end (search end-marker text))
       (block (format nil "~{~A~%~}" (helper-lines (read-table))))
       (new (concatenate 'string (subseq text 0 (1+ start)) block (subseq text end))))
  (cond ((string= new text) (sb-ext:exit :code 0))
        ((equal (second sb-ext:*posix-argv*) "--check")
         (format *error-output* "~A is stale; run ~A~%" path "sbcl --script compiler/bootstrap/library-helpers.lisp")
         (sb-ext:exit :code 1))
        (t (with-open-file (out path :direction :output :if-exists :supersede :external-format :utf-8)
             (write-string new out)))))
