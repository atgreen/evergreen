;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct (prefixed-record (:conc-name #\X)) field)
(defun runtime-class-p (object spec) (typep object spec))
(let ((class (find-class 'prefixed-record)) (record (make-prefixed-record :field 9)))
  (list (xfield record) (setf (xfield record) 42) (xfield record)
        (typep class 'structure-class) (typep record 'structure-class)
        (runtime-class-p 'symbol 'structure-class)
        (runtime-class-p class 'structure-class)))
(defstruct frozen-record (key 17 :read-only :yes))
(list (frozen-record-key (make-frozen-record)) (fboundp '(setf frozen-record-key)))
