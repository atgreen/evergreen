;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun replacements ()
    (let ((source (list 1 2 3 4)))
      (list (substitute-if nil (lambda (n) (> n 2)) source)
            source
            (substitute-if-not :ok (lambda (n) (= n 2)) '((1) (2) (3)) :key #'car)
            (substitute-if #\_ (lambda (ch) (find ch "/:")) "a/b:c")
            (let ((v (substitute-if 0 (lambda (x) (> x 0)) #(1 2 3 4)
                                    :start 1 :end 3 :from-end t :count 1)))
              (list (simple-vector-p v) (coerce v 'list)))))))
(defmacro during-expansion () (list 'quote (replacements)))
(defun main () (values (during-expansion) (replacements)))
