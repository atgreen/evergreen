;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let* ((symbol (make-symbol "S")) (key (make-symbol "K"))
         (other (make-symbol "K")) (order nil)
         (plist (list key 1 other 2 key 3))
         (installed (setf (symbol-plist symbol) plist))
         (result (setf (get (progn (push 1 order) symbol)
                            (progn (push 2 order) other)
                            (push 3 order))
                       (progn (push 4 order) nil))))
    (setf (get 'anchor :root) (list symbol))
    (setf (get nil :anchor) (list 12))
    (dotimes (i 5000) (setf (get symbol :churn) (list i)))
    (values (eq installed plist) order result
            (get symbol other :missing) (get symbol key)
            (car (cdr (cdr (cdr plist))))
            (if (remprop symbol key) t nil) (get symbol key)
            (remprop symbol :absent) (get symbol :absent 42)
            (if (remprop symbol :churn) t nil)
            (eq (car (get 'anchor :root)) symbol)
            (get nil :anchor))))
