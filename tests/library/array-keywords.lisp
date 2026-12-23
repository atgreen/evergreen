;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The first occurrence wins but each argument is evaluated in order.
(let ((i 0))
  (list (make-array (incf i) :initial-element (incf i) :initial-element (incf i)) i))
(let ((i 0))
  (list (make-array 2 :ignored (incf i) :allow-other-keys t
                    :allow-other-keys nil :initial-element (incf i)) i))
(defun construct-with-key (key value) (make-array 3 key value))
(construct-with-key :initial-element 42)
(handler-case (construct-with-key :bad nil) (program-error () :bad-key))
(handler-case (make-array 1 :allow-other-keys nil :bad 3 :allow-other-keys t)
  (program-error () :bad-key))
(handler-case (make-array 1 :initial-element) (program-error () :missing-value))

(let ((i 0))
  (list (make-string (incf i) :initial-element (progn (incf i) #\a)
                     :initial-element (progn (incf i) #\b)) i))
(make-string 3 :other t :allow-other-keys t :allow-other-keys nil :initial-element #\a)
(defun string-with-key (key value) (make-string 2 key value))
(string-with-key :initial-element #\b)
(handler-case (string-with-key :bad nil) (program-error () :bad-key))
(handler-case (make-string 2 :initial-element) (program-error () :missing-value))
(handler-case (make-string 2 :bad nil :allow-other-keys nil) (program-error () :bad-key))
(let ((s (make-string 0 :element-type nil))) (list (length s) (stringp s) (equal s "")))
