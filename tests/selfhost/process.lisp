;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defmacro captured ()
  (list 'quote (multiple-value-list
                (egcl-ext:run-program "printf compile; printf warning >&2; exit 4"))))
(defun main ()
  (values (captured)
          (multiple-value-list (egcl-ext:run-program "printf hé; printf err >&2; exit 7"))
          (multiple-value-list (egcl-ext:run-program '("/usr/bin/printf" "[%s]" "a b" "$HOME" "")))
          (handler-case (egcl-ext:run-program '("/nonexistent/egcl-no-program"))
            (file-error () :missing))
          (handler-case (egcl-ext:run-program '("/bin/echo" 2))
            (type-error () :invalid))
          (handler-case (egcl-ext:run-program nil)
            (error () :empty))))
