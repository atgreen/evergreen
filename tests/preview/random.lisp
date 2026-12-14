;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun samples ()
    (list (random 1) (random 3) (random 256) (random 1234567)
          (random most-positive-fixnum) (random most-positive-fixnum))))
(defmacro first-samples () (list 'quote (samples)))
(defun main () (values (first-samples) (samples)))
