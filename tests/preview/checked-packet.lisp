;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun produce (n)
  (if (< n 1) (values)
      (if (< n 2) (values :bad n) (values n :b n :d n))))

(defun main (n)
  (the fixnum (produce n)))

(defun saved (n)
  (multiple-value-bind (a b c d e) (the fixnum (produce n))
    (values e d c b a)))
