;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(eval-when (:compile-toplevel)
  (pushnew :reader-only *features*))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun character-probe ()
    (list (uiop/utility:character-type-index #\A)
          (uiop/utility:character-type-index #\ÿ)
          (uiop/utility:character-type-index #\Ā)
          (uiop/utility:character-type-index 'standard-char)
          (uiop/utility:character-type-index 'character)
          (uiop/utility:character-type-index 'extended-char)
          (typep #\Newline 'standard-char)
          (eql #\lINefeed #\Newline)
          (typep #\Tab 'standard-char)
          (typep #\Ā 'extended-char)
          (typep nil 'base-char)
          (multiple-value-list (subtypep 'base-char 'character))
          (multiple-value-list (subtypep 'character 'base-char))
          (length uiop/utility:+character-types+)
          (aref uiop/utility:+character-types+ 0)
          uiop/utility:+max-character-type-index+
          uiop/utility:+non-base-chars-exist-p+
          #+non-base-chars-exist-p :read-feature
          #+reader-only :reader
          (if (member :reader-only *features*) :compile :load)
          (if (member :non-base-chars-exist-p *features*) :present))))
(defmacro host-characters () (list 'quote (character-probe)))
(defun main ()
  (let* ((log nil) (old (list (list :a 1))) (box (list old))
         (result (pushnew (progn (push :item log) (list :a 2))
                          (car (progn (push :place log) box))
                          :key (progn (push :key log) #'car))))
    (values (host-characters) (character-probe)
            (list log (eq old result) (eq old (car box)))
            (adjoin 2 '(1 3) :test-not #'eql))))
