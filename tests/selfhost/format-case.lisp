;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (values (format nil "~@<Error in ~S: ~S is not a subclass of ~S~@:>" "probe" 'x 'y)
          (format nil "~@<~A~:>~^, ~A" 1 2)
          (format nil "~@<outer ~@<inner~:>~@:>")
          (apply #'format nil "~@<~A~^ extra~:>!" '(42))
          (format nil "~(~a~@{~@[-~a~]~}~)" :egcl "1.0" nil :linux :x86-64)
          (format nil "A~(B~(C~)D~)E")
          (format nil "a~@{!~a~}b")
          (format nil "~@{~{~a~^,~}~^;~}" '(a b) '(c d))
          (format nil "~{~@{~a~^,~}~}!" '(1 2 3))
          (apply #'format nil "~(~@{~a~^/~}~)" '(a b c))
          (format nil "~(~a~^:~a~)" 'hello)))
