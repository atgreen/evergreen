;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; PPRINT-LOGICAL-BLOCK, PPRINT-POP and the layout of conditional newlines,
;;; indentation, per-line prefixes and *PRINT-LINES* (GitHub #794, #795).
(defun pp-with (margin thunk &key lines (circle nil) length)
  (with-standard-io-syntax
    (let ((*print-pretty* t) (*print-right-margin* margin) (*print-lines* lines)
          (*print-circle* circle) (*print-length* length) (*print-readably* nil))
      (with-output-to-string (s) (funcall thunk s)))))
;; A block takes :PREFIX or :PER-LINE-PREFIX, never both: one body, two blocks.
(defmacro pp-block-body (s kind indent)
  `(progn (when ,indent (pprint-indent :block ,indent ,s))
          (pprint-exit-if-list-exhausted)
          (loop (write (pprint-pop) :stream ,s)
                (pprint-exit-if-list-exhausted)
                (write-char #\Space ,s)
                (pprint-newline ,kind ,s))))
(defun pp-list (s x kind &key (prefix "(") (suffix ")") per-line (indent nil))
  (if per-line
      (pprint-logical-block (s x :per-line-prefix per-line :suffix suffix)
        (pp-block-body s kind indent))
      (pprint-logical-block (s x :prefix prefix :suffix suffix)
        (pp-block-body s kind indent))))
(let ((x '(1 2 3 4 5 6 7 8 9 10)))
  (list (pp-with 10 (lambda (s) (pprint-fill s x)))
        (pp-with 10 (lambda (s) (pprint-linear s x)))
        (pp-with 80 (lambda (s) (pprint-linear s x)))
        (pp-with 30 (lambda (s) (pprint-tabular s '(a bb ccc dddd eeeee) t nil 6)))
        (pp-with 10 (lambda (s) (pp-list s x :fill :per-line ";; ")))
        (pp-with 12 (lambda (s) (pp-list s x :linear :prefix "[" :suffix "]" :indent 3)))
        (pp-with 8 (lambda (s) (pp-list s x :mandatory)) :lines 3)
        (pp-with 20 (lambda (s) (pp-list s '((a b c d e f) (g h i j k l)) :fill)))))
(list (pp-with 80 (lambda (s) (pprint-fill s (let ((l (list 1 2))) (list l l)))) :circle t)
      (pp-with 80 (lambda (s) (pprint-fill s '(1 2 3 4 5))) :length 3)
      (pp-with 80 (lambda (s) (pprint-fill s '(1 2 . 3))))
      (pp-with 80 (lambda (s) (pprint-fill s 42)))
      (pp-with 80 (lambda (s) (pprint-fill s '(1 2 3) nil)))
      (with-output-to-string (s) (pprint-newline :mandatory s) (write-string "x" s))
      (pp-with 80 (lambda (s) (pprint-logical-block (s 7) (write-string "unused" s)))))
