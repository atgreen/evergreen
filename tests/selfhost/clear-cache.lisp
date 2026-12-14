;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun clear-cache ()
    (let ((cache (make-hash-table)))
      (setf (gethash :a cache) 1 (gethash :b cache) 2)
      (list (hash-table-count cache)
            (eq cache (clrhash cache))
            (hash-table-count cache)
            (gethash :a cache :missing)
            (gethash :b cache :missing)
            (> (hash-table-size cache) 0)
            (progn (setf (gethash :a cache) 3) (gethash :a cache))))))
(defmacro during-expansion () (list 'quote (clear-cache)))
(defun main () (values (during-expansion) (clear-cache)))
