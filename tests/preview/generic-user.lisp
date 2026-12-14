;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defmethod describe-side ((x left-side)) 100)
(defun consumer ()
  (values (describe-side (make-condition 'both)) (describe-side (make-condition 'other))))
