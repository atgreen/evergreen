;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Shared by the cross-compiler and the native image. Each bit denotes
;;; one disjoint region: standard, remaining Latin-1, extended, other.
(defun %character-type-mask (name)
  (cond ((null name) 0)
        ((eq name 'standard-char) 1)
        ((eq name 'base-char) 3)
        ((eq name 'extended-char) 4)
        ((eq name 'character) 7)
        ((eq name t) 15)))

(defun %type-class (type)
  (cond ((%meta-p type) type)
        #+egcl ((symbolp type) (find-class type nil))))

(defun %subtypep (left right &optional environment)
  (%require (null environment))
  #+egcl (setf left (%expand-type left) right (%expand-type right))
  (let ((a (%character-type-mask left)) (b (%character-type-mask right)))
    (if (and a b)
        (values (eq (logand a b) a) t)
        (let ((child (%type-class left)) (parent (%type-class right)))
          (if (and child parent)
              (values (%subclass-p child parent) t)
              (values nil nil))))))
