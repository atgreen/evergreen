;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter +keep+ 4)
  (defparameter +done+ 2))
(defun main ()
  (values #.(logior +keep+ +done+)
          #.(logior)
          #.(logior 1 2 4)
          #.(lognot 2)
          #.(ldb (byte 2 1) 14)
          #.(logbitp 2 4)
          (logior +keep+ +done+)))
